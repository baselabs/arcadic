# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Test.GrpcRelay do
  @moduledoc false

  import Bitwise

  @options [:binary, active: false, nodelay: true]
  @preface_size 24
  @data 0
  @headers 1
  @reset 3
  @settings 4
  @ping 6
  @goaway 7
  @probe_ping "arcadict"
  @end_stream 1

  # Forward each HTTP/2 frame to the live server. Faults apply to one indexed
  # connection and start only after the server sends its terminal headers.
  def start(url, fault \\ :observe) do
    %URI{host: host, port: upstream_port} = URI.parse(url)
    observer = self()
    tag = make_ref()

    {:ok, relay} =
      Task.start_link(fn ->
        {:ok, listener} = :gen_tcp.listen(0, @options ++ [ip: {127, 0, 0, 1}])
        {:ok, port} = :inet.port(listener)
        send(observer, {tag, :ready, port})
        upstream = {String.to_charlist(host), upstream_port}
        accept(listener, upstream, observer, tag, fault, 1)
      end)

    receive do
      {^tag, :ready, port} -> {relay, tag, "grpc://127.0.0.1:#{port}"}
    after
      5_000 -> raise "gRPC relay failed to listen"
    end
  end

  def close(relay) do
    Process.unlink(relay)
    Process.exit(relay, :shutdown)
    :ok
  end

  defp accept(listener, upstream, observer, tag, fault, number) do
    {:ok, socket} = :gen_tcp.accept(listener)

    {:ok, worker} =
      Task.start_link(fn ->
        receive do
          {:socket, client} ->
            bridge(client, upstream, observer, tag, fault_for(fault, number), number)
        end
      end)

    :ok = :gen_tcp.controlling_process(socket, worker)
    send(worker, {:socket, socket})
    accept(listener, upstream, observer, tag, fault, number + 1)
  end

  defp fault_for({fault, target}, target), do: fault
  defp fault_for(_fault, _number), do: :observe

  defp bridge(client, {host, port}, observer, tag, fault, number) do
    {:ok, server} = :gen_tcp.connect(host, port, @options, 5_000)
    :ok = :inet.setopts(client, active: :once)
    :ok = :inet.setopts(server, active: :once)

    state = %{
      client: client,
      server: server,
      observer: observer,
      tag: tag,
      fault: fault,
      number: number,
      client_buffer: <<>>,
      server_buffer: <<>>,
      preface?: true,
      sent: 0,
      received: 0,
      held: nil,
      server_settings?: false
    }

    loop(state)
  after
    :gen_tcp.close(client)
  end

  defp loop(state) do
    %{client: client, server: server} = state

    receive do
      {:tcp, ^client, data} ->
        state = %{state | client_buffer: state.client_buffer <> data}
        continue(forward_client(state), client)

      {:tcp, ^server, data} ->
        state = %{state | server_buffer: state.server_buffer <> data}
        continue(forward_frames(state, :server), server)

      :ping_client ->
        case :gen_tcp.send(client, <<8::24, @ping, 0, 0::32, @probe_ping>>) do
          :ok -> loop(state)
          {:error, _} -> finish(state)
        end

      :release_trailers ->
        case forward(%{state | held: nil}, client, state.held) do
          {:ok, state} -> loop(state)
          {:stop, state} -> finish(state)
        end

      {:tcp_closed, _} ->
        finish(state)

      {:tcp_error, _, _} ->
        finish(state)
    end
  end

  defp continue({:ok, state}, socket) do
    case :inet.setopts(socket, active: :once) do
      :ok -> loop(state)
      {:error, _} -> finish(state)
    end
  end

  defp continue({:stop, state}, _socket), do: finish(state)

  defp finish(state) do
    send(state.observer, {state.tag, :traffic, state.number, state.sent, state.received})
    :gen_tcp.close(state.server)
  end

  defp forward_client(%{preface?: true, client_buffer: buffer} = state)
       when byte_size(buffer) < @preface_size,
       do: {:ok, state}

  defp forward_client(%{preface?: true, client_buffer: buffer} = state) do
    <<preface::binary-size(@preface_size), rest::binary>> = buffer
    state = %{state | preface?: false, client_buffer: rest}

    case :gen_tcp.send(state.server, preface) do
      :ok -> forward_frames(state, :client)
      {:error, _} -> {:stop, state}
    end
  end

  defp forward_client(state), do: forward_frames(state, :client)

  defp forward_frames(state, direction) do
    key = if direction == :client, do: :client_buffer, else: :server_buffer

    case Map.fetch!(state, key) do
      <<length::24, type, flags, _reserved::1, id::31, _::binary-size(length), tail::binary>> =
          buffer ->
        binary_size = 9 + length
        <<binary::binary-size(binary_size), _::binary>> = buffer
        state = Map.put(state, key, tail)

        case frame(state, direction, {type, flags, id, length}, binary) do
          {:ok, state} -> forward_frames(state, direction)
          {:stop, _} = stop -> stop
        end

      _ ->
        {:ok, state}
    end
  end

  defp frame(%{fault: :hold_trailers} = state, :server, {@headers, flags, _, _}, binary)
       when (flags &&& @end_stream) == @end_stream do
    send(state.observer, {state.tag, :holding_trailers, self()})
    {:ok, %{state | held: binary}}
  end

  defp frame(%{fault: :reject_unprocessed} = state, :client, {@headers, _, _, _}, _binary) do
    # The rejected stream was never forwarded to the live server.
    if state.server_settings?,
      do: send_goaway(state),
      else: {:ok, %{state | fault: :send_goaway}}
  end

  defp frame(state, :server, {@settings, 0, 0, _}, binary)
       when state.fault in [:reject_unprocessed, :send_goaway] do
    case forward(%{state | server_settings?: true}, state.client, binary) do
      {:ok, %{fault: :send_goaway} = state} -> send_goaway(state)
      other -> other
    end
  end

  defp frame(state, :client, {@ping, 1, 0, 8}, <<_::binary-size(9), @probe_ping>>) do
    send(state.observer, {state.tag, :ping_ack})
    {:ok, state}
  end

  defp frame(%{fault: fault} = state, :server, {@headers, flags, id, _}, _binary)
       when fault in [:lost_reply, :missing_trailers] and (flags &&& @end_stream) == @end_stream do
    if fault == :missing_trailers do
      # End the real HTTP/2 stream without its gRPC status trailers.
      _ = :gen_tcp.send(state.client, <<0::24, @data, @end_stream, 0::1, id::31>>)
    end

    send(state.observer, {state.tag, fault})
    {:stop, state}
  end

  defp frame(state, :server, {type, _, _, length}, binary) do
    state = if type == @data, do: %{state | received: state.received + length}, else: state
    forward(state, state.client, binary)
  end

  defp frame(%{fault: :send_goaway} = state, :client, _, _), do: {:ok, state}

  defp frame(state, :client, {type, _, id, length}, binary) do
    if type == @reset and id > 0, do: send(state.observer, {state.tag, :reset})
    state = if type == @data, do: %{state | sent: state.sent + length}, else: state
    forward(state, state.server, binary)
  end

  defp send_goaway(state) do
    _ = :gen_tcp.send(state.client, <<8::24, @goaway, 0, 0::32, 0::32, 0::32>>)
    {:stop, state}
  end

  defp forward(state, socket, binary) do
    case :gen_tcp.send(socket, binary) do
      :ok -> {:ok, state}
      {:error, _} -> {:stop, state}
    end
  end
end
