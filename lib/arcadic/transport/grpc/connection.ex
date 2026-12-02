# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(Protobuf) do
  defmodule Arcadic.Transport.Grpc.Connection do
    @moduledoc false
    use GenServer

    alias Arcadic.Transport.Grpc.{Client, Response}
    alias Arcadic.TransportError
    alias Mint.HTTP2

    @unknown %TransportError{reason: :outcome_unknown}
    @timer_limit 4_294_967_295
    @send_chunk_bytes 16_384

    def start(endpoint, deadline, owner),
      do: GenServer.start(__MODULE__, {endpoint, deadline, owner})

    def close(pid) do
      GenServer.stop(pid, :normal, 1000)
    catch
      :exit, _ -> :ok
    end

    def adopt(pid, owner) do
      GenServer.call(pid, {:adopt, owner}, 1000)
    catch
      :exit, _ -> {:error, %TransportError{reason: :unavailable}}
    end

    def request(pid, rpc, metadata, frame, deadline) do
      case Client.remaining(deadline) do
        0 ->
          {:error, %TransportError{reason: :timeout}}

        timeout ->
          timeout = if timeout > @timer_limit, do: :infinity, else: timeout
          GenServer.call(pid, {:request, rpc, metadata, frame, deadline}, timeout)
      end
    catch
      :exit, _ -> {:error, @unknown}
    end

    @impl true
    def init({endpoint, deadline, owner}) do
      owner_ref = Process.monitor(owner)

      case Client.connect(endpoint, :active, deadline) do
        {:ok, socket} -> {:ok, %{socket: socket, owner: owner_ref, requests: %{}}}
        {:error, error} -> {:stop, error}
      end
    end

    @impl true
    def handle_call({:adopt, owner}, _from, state) do
      Process.demonitor(state.owner, [:flush])
      {:reply, :ok, %{state | owner: Process.monitor(owner)}}
    end

    def handle_call({:request, {path, decoder}, metadata, frame, deadline}, from, state) do
      case Client.open(state.socket, path, metadata, deadline) do
        {:ok, socket, ref} ->
          {pid, _tag} = from

          request = %{
            from: from,
            monitor: Process.monitor(pid),
            frame: frame,
            timer: start_timer(deadline, ref),
            deadline: deadline,
            response: Response.new(decoder, :one)
          }

          state = %{state | socket: socket}
          state = put_in(state.requests[ref], request)
          state |> pump(ref, request) |> continue()

        {:error, socket, error} ->
          state = %{state | socket: socket}

          if HTTP2.open?(socket, :read) do
            {:reply, {:error, error}, state}
          else
            {:stop, :normal, {:error, error}, reject_pending(state)}
          end
      end
    end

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

          state.requests
          |> Enum.reduce(state, fn {ref, request}, state -> pump(state, ref, request) end)
          |> continue()

        {:error, socket, _error, events} ->
          state = Enum.reduce(events, %{state | socket: socket}, &consume/2)
          {:stop, :normal, reject_pending(state)}

        :unknown ->
          {:noreply, state}
      end
    end

    @impl true
    def terminate(_reason, state) do
      _ = HTTP2.close(state.socket)
      :ok
    end

    @impl true
    def format_status(status) do
      Enum.reduce([:state, :message, :reason, :log], status, &Map.replace(&2, &1, :redacted))
    end

    defp continue(state) do
      if HTTP2.open?(state.socket, :read) and
           (HTTP2.open?(state.socket, :write) or map_size(state.requests) > 0) do
        {:noreply, state}
      else
        {:stop, :normal, reject_pending(state)}
      end
    end

    defp start_timer(:infinity, _ref), do: nil

    defp start_timer(deadline, ref) do
      Process.send_after(self(), {:expire, ref}, min(Client.remaining(deadline), @timer_limit))
    end

    defp pump(state, _ref, %{frame: :sent}), do: state

    defp pump(state, ref, request) do
      if Client.remaining(request.deadline) == 0 or not HTTP2.open?(state.socket, :write) do
        cancel_request(state, ref, {:error, @unknown})
      else
        do_pump(state, ref, request)
      end
    end

    defp do_pump(state, ref, %{frame: <<>>} = request) do
      case Client.send_chunk(state.socket, ref, :eof) do
        {:ok, socket} ->
          state = %{state | socket: socket}
          put_in(state.requests[ref].frame, :sent)

        {:error, socket, error} ->
          cancel_request(%{state | socket: socket}, ref, {:error, error})
      end
    end

    defp do_pump(state, ref, request) do
      size =
        min(byte_size(request.frame), min(@send_chunk_bytes, Client.send_size(state.socket, ref)))

      if size == 0 do
        state
      else
        <<chunk::binary-size(size), tail::binary>> = request.frame

        case Client.send_chunk(state.socket, ref, chunk) do
          {:ok, socket} ->
            request = %{request | frame: tail}
            state = %{state | socket: socket}
            state = put_in(state.requests[ref], request)
            pump(state, ref, request)

          {:error, socket, error} ->
            cancel_request(%{state | socket: socket}, ref, {:error, error})
        end
      end
    end

    defp consume({:status, ref, status}, state), do: consume(state, ref, {:status, status})
    defp consume({:headers, ref, headers}, state), do: consume(state, ref, {:headers, headers})
    defp consume({:data, ref, chunk}, state), do: consume(state, ref, {:data, chunk})
    defp consume({:done, ref}, state), do: consume(state, ref, :done)
    defp consume({:error, ref, _}, state), do: finish(state, ref, {:error, @unknown})
    defp consume(_event, state), do: state

    defp consume(state, ref, event) do
      case Map.fetch(state.requests, ref) do
        :error ->
          state

        {:ok, request} ->
          if Client.remaining(request.deadline) == 0 do
            cancel_request(state, ref, {:error, @unknown})
          else
            consume_response(state, ref, request, event)
          end
      end
    end

    defp consume_response(state, ref, request, event) do
      case Response.consume(request.response, event) do
        %Response{replies: replies} = response when length(replies) <= 1 ->
          put_in(state.requests[ref].response, response)

        {:done, %Response{replies: [reply]}} ->
          finish(state, ref, {:ok, reply})

        {:error, error} ->
          cancel_request(state, ref, {:error, error})

        _ ->
          cancel_request(state, ref, {:error, @unknown})
      end
    end

    defp cancel_request(state, ref, result) do
      finish(%{state | socket: Client.cancel(state.socket, ref)}, ref, result)
    end

    defp finish(state, ref, result) do
      case Map.pop(state.requests, ref) do
        {nil, _} ->
          state

        {request, requests} ->
          Process.demonitor(request.monitor, [:flush])
          if request.timer, do: Process.cancel_timer(request.timer)
          GenServer.reply(request.from, result)
          %{state | requests: requests}
      end
    end

    defp reject_pending(state) do
      Enum.reduce(Map.keys(state.requests), state, &finish(&2, &1, {:error, @unknown}))
    end
  end
end
