# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(Protobuf) do
  defmodule Arcadic.Transport.Grpc.Connection do
    @moduledoc false
    @behaviour :gen_server

    alias Arcadic.{Error, Transaction, TransportError}
    alias Arcadic.Transport.Grpc.{Client, Response}
    alias Mint.HTTP2

    @unknown %TransportError{reason: :outcome_unknown}
    @not_sent %TransportError{reason: :not_sent}
    @timer_limit 4_294_967_295
    @send_chunk_bytes 16_384

    def start(endpoint, deadline, owner, kind \\ :unary),
      do: GenServer.start(__MODULE__, {endpoint, deadline, owner, kind})

    def close(pid) do
      GenServer.stop(pid, :normal, 1000)
    catch
      :exit, _ -> :ok
    end

    def adopt(pid, owner) do
      GenServer.call(pid, {:adopt, owner}, 1000)
    catch
      :exit, _ -> {:error, @not_sent}
    end

    def writable?(pid) do
      GenServer.call(pid, :writable?, 100)
    catch
      :exit, _ -> false
    end

    def request(pid, {_path, decoder} = rpc, opts, frame, deadline, more \\ []) do
      with {:ok, payload} <-
             call(pid, {:open, rpc, opts, frame, deadline, more, :raw}, deadline),
           do: Response.decode_reply(decoder, payload)
    end

    def cursor(pid, rpc, opts, frame, deadline) do
      arity = {:cursor, Keyword.fetch!(opts, :max_buffer_bytes)}
      call(pid, {:open, rpc, opts, frame, deadline, [], arity}, deadline)
    end

    def pull(pid) do
      GenServer.call(pid, :pull, :infinity)
    catch
      :exit, _ -> {:error, @unknown}
    end

    defp call(pid, message, deadline) do
      case Client.remaining(deadline) do
        0 ->
          {:error, %TransportError{reason: :timeout}}

        timeout ->
          GenServer.call(pid, message, if(timeout > @timer_limit, do: :infinity, else: timeout))
      end
    catch
      :exit, {:noproc, _} -> {:error, @not_sent}
      :exit, _ -> {:error, @unknown}
    end

    @impl true
    def init({endpoint, deadline, owner, kind}) do
      owner_ref = Process.monitor(owner)

      case Client.connect(endpoint, kind, deadline) do
        {:ok, socket} ->
          {:ok, %{socket: socket, owner: owner_ref, requests: %{}, cursor: nil, waiter: nil}}

        {:error, error} ->
          {:stop, error}
      end
    end

    @impl true
    def handle_call({:adopt, owner}, _from, state) do
      Process.demonitor(state.owner, [:flush])
      {:reply, :ok, %{state | owner: Process.monitor(owner)}}
    end

    def handle_call(:writable?, _from, state),
      do: {:reply, HTTP2.open?(state.socket, :write), state}

    def handle_call(:pull, from, state), do: {:noreply, deliver_cursor(%{state | waiter: from})}

    def handle_call({:open, {path, decoder}, opts, frame, deadline, more, arity}, from, state) do
      case Client.open(state.socket, path, opts[:metadata], deadline) do
        {:ok, socket, ref} ->
          request = new_request(from, frame, more, deadline, ref, decoder, arity)
          request = Map.put(request, :transaction_progress, opts[:transaction_progress])
          state = put_in(state.requests[ref], request)
          state = arm_pump(%{state | socket: socket}, ref)

          if arity == :raw do
            {:noreply, state}
          else
            cursor = %{ref: ref, queue: :queue.new(), result: nil}
            {:reply, :ok, %{state | cursor: cursor}}
          end

        {:error, socket, error} ->
          state = %{state | socket: socket}

          if HTTP2.open?(socket, :read) do
            {:reply, {:error, error}, state}
          else
            {:stop, :normal, {:error, error}, reject_pending(state)}
          end
      end
    end

    defp new_request(from, frame, more, deadline, ref, decoder, arity) do
      {pid, _tag} = from
      from = if arity == :raw, do: from

      %{
        from: from,
        monitor: if(from, do: Process.monitor(pid)),
        frame: frame,
        more: more,
        scheduled?: false,
        timer: start_timer(deadline, ref),
        deadline: deadline,
        response: Response.new(decoder, arity)
      }
    end

    @impl true
    def handle_cast(_message, state), do: {:noreply, state}

    @impl true
    def handle_info({:expire, ref}, state) do
      case Map.fetch(state.requests, ref) do
        {:ok, request} ->
          if Client.remaining(request.deadline) == 0 do
            continue(cancel_request(state, ref, {:error, @unknown}))
          else
            {:noreply, put_in(state.requests[ref].timer, start_timer(request.deadline, ref))}
          end

        :error ->
          {:noreply, state}
      end
    end

    def handle_info({:pump, ref}, state) do
      case Map.fetch(state.requests, ref) do
        {:ok, request} ->
          request = %{request | scheduled?: false}
          state = put_in(state.requests[ref], request)
          continue(pump(state, ref, request))

        :error ->
          {:noreply, state}
      end
    end

    def handle_info({:DOWN, owner, :process, _pid, _}, %{owner: owner} = state),
      do: {:stop, :normal, state}

    def handle_info({:DOWN, monitor, :process, _pid, _}, state) do
      case Enum.find(state.requests, fn {_ref, request} -> request.monitor == monitor end) do
        {ref, _} -> continue(cancel_request(state, ref, {:error, @unknown}))
        nil -> {:noreply, state}
      end
    end

    def handle_info(message, state) do
      case HTTP2.stream(state.socket, message) do
        {:ok, socket, events} ->
          state = Enum.reduce(events, %{state | socket: socket}, &consume/2)
          state.requests |> Map.keys() |> Enum.reduce(state, &arm_pump(&2, &1)) |> continue()

        {:error, socket, %Mint.HTTPError{reason: {:server_closed_connection, _, _}}, events} ->
          continue(Enum.reduce(events, %{state | socket: socket}, &consume/2))

        {:error, socket, _error, events} ->
          state = Enum.reduce(events, %{state | socket: socket}, &consume/2)
          continue_after_loss(state)

        :unknown ->
          {:noreply, state}
      end
    end

    @impl true
    def terminate(_reason, state) do
      socket = Enum.reduce(Map.keys(state.requests), state.socket, &Client.cancel(&2, &1))
      _ = HTTP2.close(socket)
      :ok
    end

    @impl true
    def format_status(status) do
      Enum.reduce([:state, :message, :reason, :log], status, &Map.replace(&2, &1, :redacted))
    end

    defp continue(%{cursor: %{result: result}} = state) when not is_nil(result),
      do: {:noreply, deliver_cursor(state)}

    defp continue(state) do
      if HTTP2.open?(state.socket, :read) and
           (HTTP2.open?(state.socket, :write) or map_size(state.requests) > 0) do
        {:noreply, deliver_cursor(state)}
      else
        continue_after_loss(state)
      end
    end

    defp continue_after_loss(%{cursor: nil} = state),
      do: {:stop, :normal, reject_pending(state)}

    defp continue_after_loss(state), do: {:noreply, state |> reject_pending() |> deliver_cursor()}

    defp start_timer(:infinity, _ref), do: nil

    defp start_timer(deadline, ref),
      do:
        Process.send_after(self(), {:expire, ref}, min(Client.remaining(deadline), @timer_limit))

    defp arm_pump(state, ref) do
      case Map.fetch(state.requests, ref) do
        {:ok, %{scheduled?: false, frame: frame}} when frame != :sent ->
          send(self(), {:pump, ref})
          put_in(state.requests[ref].scheduled?, true)

        _ ->
          state
      end
    end

    defp pump(state, ref, request) do
      if Client.remaining(request.deadline) == 0 or not HTTP2.open?(state.socket, :write) do
        cancel_request(state, ref, {:error, @unknown})
      else
        do_pump(state, ref, request)
      end
    end

    defp do_pump(state, ref, %{frame: <<>>, more: [next | rest]} = request) do
      case Response.frame(next) do
        {:ok, frame} -> do_pump(state, ref, %{request | frame: frame, more: rest})
        {:error, _} -> cancel_request(state, ref, {:error, @unknown})
      end
    end

    defp do_pump(state, ref, %{frame: <<>>} = request),
      do: write_chunk(state, ref, :eof, %{request | frame: :sent})

    defp do_pump(state, ref, request) do
      size =
        min(byte_size(request.frame), min(@send_chunk_bytes, Client.send_size(state.socket, ref)))

      if size == 0 do
        put_in(state.requests[ref], request)
      else
        {chunk, tail} = :erlang.split_binary(request.frame, size)
        write_chunk(state, ref, chunk, %{request | frame: tail})
      end
    end

    defp write_chunk(state, ref, chunk, request) do
      case Client.send_chunk(state.socket, ref, chunk) do
        {:ok, socket} ->
          state = put_in(state.requests[ref], request)
          arm_pump(%{state | socket: socket}, ref)

        {:error, socket, error} ->
          cancel_request(%{state | socket: socket}, ref, {:error, error})
      end
    end

    defp consume({:status, ref, status}, state), do: consume(state, ref, {:status, status})

    defp consume({:headers, ref, headers}, state), do: consume(state, ref, {:headers, headers})
    defp consume({:data, ref, chunk}, state), do: consume(state, ref, {:data, chunk})
    defp consume({:done, ref}, state), do: consume(state, ref, :done)

    defp consume({:error, ref, %Mint.HTTPError{reason: :unprocessed}}, state),
      do: finish(state, ref, {:error, @not_sent})

    defp consume({:error, ref, _}, state), do: finish(state, ref, {:error, @unknown})
    defp consume(_event, state), do: state

    defp consume(state, ref, event) do
      case Map.fetch(state.requests, ref) do
        :error ->
          state

        {:ok, request} ->
          observe_progress(request.transaction_progress, event)

          if Client.remaining(request.deadline) == 0,
            do: cancel_request(state, ref, {:error, @unknown}),
            else: consume_response(state, ref, request.response, event)
      end
    end

    defp observe_progress(progress, {:headers, headers}),
      do: Transaction.observe_partial_commit(progress, headers)

    defp observe_progress(_progress, _event), do: :ok

    defp consume_response(state, ref, response, event) do
      case Response.consume(response, event) do
        %Response{arity: {:cursor, _}} = response -> enqueue_cursor(state, ref, response)
        %Response{} = response -> put_in(state.requests[ref].response, response)
        {:done, %Response{arity: {:cursor, _}}} -> finish(state, ref, :done)
        {:done, %Response{replies: [reply]}} -> finish(state, ref, {:ok, reply})
        {:error, error} -> cancel_request(state, ref, {:error, error})
        _ -> cancel_request(state, ref, {:error, @unknown})
      end
    end

    defp enqueue_cursor(state, ref, response) do
      queue = Enum.reduce(Enum.reverse(response.replies), state.cursor.queue, &:queue.in/2)
      state = put_in(state.cursor.queue, queue)
      state = put_in(state.requests[ref].response, %{response | replies: []})
      deliver_cursor(state)
    end

    defp deliver_cursor(%{waiter: nil} = state), do: state

    defp deliver_cursor(state) do
      case :queue.out(state.cursor.queue) do
        {{:value, {reply, bytes}}, queue} ->
          %{cursor: %{ref: ref}} = state
          state = %{state | requests: release_bytes(state.requests, ref, bytes)}
          state = put_in(state.cursor.queue, queue)
          GenServer.reply(state.waiter, {:ok, reply})
          %{state | waiter: nil}

        {:empty, _} when not is_nil(state.cursor.result) ->
          GenServer.reply(state.waiter, state.cursor.result)
          %{state | waiter: nil}

        {:empty, _} ->
          state
      end
    end

    defp release_bytes(requests, ref, bytes) when is_map_key(requests, ref),
      do: update_in(requests[ref].response.buffered_bytes, &(&1 - bytes))

    defp release_bytes(requests, _ref, _bytes), do: requests

    defp cancel_request(state, ref, result) do
      finish(%{state | socket: Client.cancel(state.socket, ref)}, ref, result)
    end

    defp finish(state, ref, result) do
      case Map.pop(state.requests, ref) do
        {nil, _} ->
          state

        {request, requests} ->
          if request.monitor, do: Process.demonitor(request.monitor, [:flush])
          if request.timer, do: Process.cancel_timer(request.timer)
          complete(%{state | requests: requests}, request.from, result)
      end
    end

    defp complete(state, nil, result) do
      {:ok, socket} = HTTP2.close(state.socket)
      cursor = %{state.cursor | result: result}

      cursor =
        case result do
          {:error, %Error{reason: :cursor_buffer_exceeded}} -> %{cursor | queue: :queue.new()}
          _ -> cursor
        end

      deliver_cursor(%{state | socket: socket, cursor: cursor})
    end

    defp complete(state, from, result) do
      GenServer.reply(from, result)
      state
    end

    defp reject_pending(state),
      do: Enum.reduce(Map.keys(state.requests), state, &finish(&2, &1, {:error, @unknown}))
  end
end
