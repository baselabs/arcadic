# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Transport.HTTP.QueryReader do
  @moduledoc false

  alias Arcadic.{Telemetry, Transaction, TransportError}
  alias Arcadic.Transport.HTTP.NDJSON
  alias Mint.HTTP

  @meta %{mode: :read, operation: :query_events}

  def start(config) do
    owner = self()
    started = System.monotonic_time()
    deadline = now() + config.request_timeout
    spawn_monitor(fn -> run(config, owner, started, deadline) end)
  end

  def pull({pid, monitor}) do
    send(pid, {:pull, self()})

    receive do
      {^pid, {:row, _} = row} ->
        row

      {^pid, terminal} ->
        await_down(pid, monitor)
        terminal

      {:DOWN, ^monitor, :process, ^pid, :deadline} ->
        timeout()

      {:DOWN, ^monitor, :process, ^pid, _} ->
        {:error, %TransportError{reason: :closed}}
    end
  end

  def stop({pid, monitor}, reason) do
    close_monitor = Process.monitor(pid)
    send(pid, {:stop, self(), reason})
    await_down(pid, close_monitor)
    Process.demonitor(monitor, [:flush])
    :ok
  end

  defp await_down(pid, monitor) do
    receive do
      {:DOWN, ^monitor, :process, ^pid, _} -> :ok
    end
  end

  defp run(config, owner, started, deadline) do
    state = %{
      owner: owner,
      owner_monitor: Process.monitor(owner),
      socket: nil,
      status: nil,
      ref: nil,
      parser: NDJSON.new(config.max_buffer_bytes, config.request_id, config.limit),
      progress: config.progress,
      started: started,
      deadline: deadline,
      silence: config.timeout,
      rows: 0
    }

    Telemetry.event(
      [:arcadic, :query_stream, :start],
      %{system_time: System.system_time()},
      @meta
    )

    wait(state, config)
  end

  defp wait(state, config) do
    %{owner: owner, owner_monitor: monitor} = state

    receive do
      {:pull, ^owner} when not is_nil(config) -> open_if_ready(state, config)
      {:pull, ^owner} -> read(state)
      {:stop, ^owner, reason} -> finish(state, reason)
      {:DOWN, ^monitor, :process, ^owner, _} -> finish(state, :halted)
    after
      remaining(state.deadline) ->
        finish(state, :timeout)
        exit(:deadline)
    end
  end

  defp open_if_ready(state, config) do
    if remaining(state.deadline) > 0, do: open(state, config), else: terminal(state, timeout())
  end

  # Connect and send can block inside Mint. The opener transfers its passive socket
  # so the reader can enforce the wall deadline and observe owner death during setup.
  defp open(state, config) do
    %{owner: owner, owner_monitor: owner_monitor, deadline: deadline} = state
    reader = self()

    {opener, monitor} =
      :erlang.spawn_opt(
        fn -> send(reader, {self(), connect(config, reader, deadline)}) end,
        [:link, :monitor]
      )

    receive do
      {^opener, {:ok, socket, ref}} ->
        await_down(opener, monitor)
        arm(%{state | socket: socket, ref: ref})

      {^opener, {:error, _} = error} ->
        await_down(opener, monitor)
        terminal(state, error)

      {:DOWN, ^owner_monitor, :process, ^owner, _} ->
        cancel_open(opener, monitor)
        finish(state, :halted)
    after
      remaining(deadline) ->
        cancel_open(opener, monitor)
        terminal(state, timeout())
    end
  end

  defp cancel_open(opener, monitor) do
    Process.unlink(opener)
    Process.exit(opener, :kill)
    await_down(opener, monitor)
  end

  defp connect(config, reader, deadline) do
    {scheme, host, port, path} = config.endpoint
    budget = remaining(deadline)

    options = [
      mode: :passive,
      protocols: [:http1],
      transport_opts: [timeout: budget, send_timeout: budget]
    ]

    case HTTP.connect(scheme, host, port, options) do
      {:ok, socket} -> send_request(socket, reader, path, config)
      {:error, %Mint.TransportError{reason: :timeout}} -> timeout()
      {:error, _} -> {:error, %TransportError{reason: :not_sent}}
    end
  rescue
    _ -> {:error, %TransportError{reason: :not_sent}}
  end

  defp send_request(socket, reader, path, config) do
    case HTTP.request(socket, "POST", path, config.headers, config.body) do
      {:ok, socket, ref} ->
        case HTTP.controlling_process(socket, reader) do
          {:ok, socket} -> {:ok, socket, ref}
          {:error, _} -> {:error, %TransportError{reason: :closed}}
        end

      {:error, _socket, %Mint.TransportError{reason: :timeout}} ->
        timeout()

      {:error, _socket, _error} ->
        {:error, %TransportError{reason: :closed}}
    end
  end

  defp arm(state) do
    case HTTP.set_mode(state.socket, :active) do
      {:ok, socket} -> read(%{state | socket: socket})
      {:error, _} -> terminal(state, {:error, %TransportError{reason: :closed}})
    end
  end

  defp read(state) do
    if remaining(state.deadline) == 0 do
      terminal(state, timeout())
    else
      case NDJSON.next(state.parser) do
        {:more, parser} ->
          receive_http(%{state | parser: parser})

        {{:row, _} = row, parser} ->
          send(state.owner, {self(), row})
          wait(%{state | parser: parser, rows: state.rows + 1}, nil)

        {event, _parser} ->
          terminal(state, event)
      end
    end
  end

  defp receive_http(state) do
    %{owner: owner, owner_monitor: monitor} = state

    receive do
      {:DOWN, ^monitor, :process, ^owner, _} ->
        finish(state, :halted)

      # Mint classifies its own socket messages. The connection guard would read
      # the opaque connection's fields, which Dialyzer refuses.
      message ->
        case HTTP.stream(state.socket, message) do
          {:ok, socket, responses} ->
            read(Enum.reduce(responses, %{state | socket: socket}, &http_event/2))

          {:error, socket, error, responses} ->
            state = Enum.reduce(responses, %{state | socket: socket}, &http_event/2)
            read(%{state | parser: NDJSON.end_of_body(state.parser, body_end(error))})

          :unknown ->
            receive_http(state)
        end
    after
      min(state.silence, remaining(state.deadline)) -> terminal(state, timeout())
    end
  end

  defp http_event({:status, ref, status}, %{ref: ref} = state), do: %{state | status: status}

  defp http_event({:headers, ref, headers}, %{ref: ref, status: status} = state) do
    Transaction.observe_partial_commit(state.progress, headers)

    if status in 200..599 and state.parser.mode == :headers,
      do: %{state | parser: NDJSON.headers(state.parser, status, headers)},
      else: state
  end

  defp http_event({:data, ref, bytes}, %{ref: ref} = state),
    do: %{state | parser: NDJSON.data(state.parser, bytes)}

  defp http_event({:done, ref}, %{ref: ref} = state),
    do: %{state | parser: NDJSON.end_of_body(state.parser, :done)}

  defp http_event(_other, state), do: state

  defp body_end(%Mint.TransportError{reason: reason}) when reason in [:closed, :econnreset],
    do: :closed

  defp body_end(_), do: :invalid

  defp terminal(state, event) do
    reason =
      case event do
        {:done, _} -> :ok
        {:error, error} -> error.reason
      end

    finish(state, reason)
    send(state.owner, {self(), event})
  end

  defp finish(state, reason) do
    if state.socket, do: HTTP.close(state.socket)

    Telemetry.event(
      [:arcadic, :query_stream, :stop],
      %{duration: System.monotonic_time() - state.started, row_count: state.rows},
      Map.put(@meta, :reason, reason)
    )
  end

  defp timeout, do: {:error, %TransportError{reason: :timeout}}
  defp now, do: System.monotonic_time(:millisecond)
  defp remaining(deadline), do: max(0, deadline - now())
end
