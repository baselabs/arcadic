# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(Protobuf) do
  defmodule Arcadic.Transport.Grpc.Stream do
    @moduledoc false

    alias Arcadic.Transport.Grpc.{Client, Response}
    alias Arcadic.TransportError
    alias Mint.HTTP2

    @unknown %TransportError{reason: :outcome_unknown}
    @send_chunk_bytes 16_384

    def cursor(conn, rpc, request, opts) do
      Elixir.Stream.resource(
        fn -> open_cursor(conn, rpc, request, opts) end,
        &next/1,
        &close/1
      )
    end

    def upload(conn, rpc, [first | rest], opts) do
      deadline = Client.deadline(opts[:timeout] || :infinity)

      with {:ok, frame} <- Response.frame(first),
           {:ok, stream} <- open(conn, rpc, opts[:metadata], deadline, :one) do
        try do
          stream
          |> send_frame(frame)
          |> send_requests(rest)
          |> send_eof()
          |> await_reply()
        after
          # Also closes the socket if an exception escaped any of the code above.
          _ = HTTP2.close(stream.socket)
        end
      end
    end

    defp open_cursor(conn, rpc, request, opts) do
      deadline = Client.deadline(opts[:timeout] || :infinity)

      with {:ok, frame} <- Response.frame(request),
           {:ok, stream} <- open(conn, rpc, opts[:metadata], deadline, :many) do
        stream
        |> send_frame(frame)
        |> send_eof()
      else
        {:error, error} -> raise error
      end
    end

    defp open(conn, {path, decoder}, metadata, deadline, arity) do
      with {:ok, endpoint} <- Client.endpoint(conn),
           {:ok, socket} <- Client.connect(endpoint, :passive, deadline) do
        case Client.open(socket, path, metadata, deadline) do
          {:ok, socket, ref} ->
            {:ok,
             %{
               socket: socket,
               ref: ref,
               deadline: deadline,
               response: Response.new(decoder, arity),
               result: nil
             }}

          {:error, socket, error} ->
            _ = HTTP2.close(socket)
            {:error, error}
        end
      end
    end

    defp next(%{response: %{replies: [_ | _] = replies}} = stream) do
      response = %{stream.response | replies: []}
      {Enum.map(Enum.reverse(replies), &{:ok, &1}), %{stream | response: response}}
    end

    defp next(%{result: :done} = stream), do: {:halt, stream}

    defp next(%{result: {:error, _} = result} = stream),
      do: {[result], %{stream | result: :done}}

    defp next(stream), do: stream |> receive_events(:wait) |> next()

    defp send_requests(%{result: result} = stream, _requests) when not is_nil(result), do: stream

    defp send_requests(stream, requests) do
      Enum.reduce_while(requests, stream, fn request, stream ->
        stream = send_request(stream, request)
        if stream.result, do: {:halt, stream}, else: {:cont, stream}
      end)
    end

    defp send_request(stream, request) do
      case Response.frame(request) do
        {:ok, frame} -> send_frame(stream, frame)
        {:error, _} -> failed(stream)
      end
    end

    defp send_frame(%{result: result} = stream, _frame) when not is_nil(result), do: stream
    defp send_frame(stream, <<>>), do: stream

    defp send_frame(stream, frame) do
      stream
      |> receive_events(:poll)
      |> send_available(frame)
    end

    defp send_available(%{result: result} = stream, _frame) when not is_nil(result), do: stream

    defp send_available(stream, frame) do
      size =
        min(byte_size(frame), min(@send_chunk_bytes, Client.send_size(stream.socket, stream.ref)))

      if size == 0 do
        stream |> receive_events(:wait) |> send_frame(frame)
      else
        <<chunk::binary-size(size), rest::binary>> = frame
        stream |> write_chunk(chunk) |> send_frame(rest)
      end
    end

    defp send_eof(%{result: result} = stream) when not is_nil(result), do: stream

    defp send_eof(stream) do
      case receive_events(stream, :poll) do
        %{result: nil} = stream -> write_chunk(stream, :eof)
        stream -> stream
      end
    end

    defp write_chunk(stream, chunk) do
      case Client.send_chunk(stream.socket, stream.ref, chunk) do
        {:ok, socket} -> %{stream | socket: socket}
        {:error, socket, error} -> cancel(%{stream | socket: socket}, error)
      end
    end

    defp await_reply(%{result: :done, response: %{replies: [reply]}}), do: {:ok, reply}
    defp await_reply(%{result: :done}), do: {:error, @unknown}
    defp await_reply(%{result: {:error, _} = error}), do: error
    defp await_reply(stream), do: stream |> receive_events(:wait) |> await_reply()

    defp receive_events(%{result: result} = stream, _mode) when not is_nil(result), do: stream

    defp receive_events(stream, mode) do
      case Client.remaining(stream.deadline) do
        0 -> failed(stream)
        timeout -> read(stream, mode, if(mode == :poll, do: 0, else: timeout))
      end
    end

    defp read(stream, mode, timeout) do
      case HTTP2.recv(stream.socket, 0, timeout) do
        {:ok, socket, events} ->
          Enum.reduce(events, %{stream | socket: socket}, &consume/2)

        {:error, socket, %Mint.TransportError{reason: :timeout}, []} when mode == :poll ->
          %{stream | socket: socket}

        {:error, socket, _error, events} ->
          case Enum.reduce(events, %{stream | socket: socket}, &consume/2) do
            %{result: nil} = stream -> failed(stream)
            stream -> stream
          end
      end
    end

    defp consume(_event, %{result: result} = stream) when not is_nil(result), do: stream

    defp consume({:status, ref, status}, %{ref: ref} = stream),
      do: consume_response(stream, {:status, status})

    defp consume({:headers, ref, headers}, %{ref: ref} = stream),
      do: consume_response(stream, {:headers, headers})

    defp consume({:data, ref, chunk}, %{ref: ref} = stream),
      do: consume_response(stream, {:data, chunk})

    defp consume({:done, ref}, %{ref: ref} = stream), do: consume_response(stream, :done)
    defp consume({:error, ref, _}, %{ref: ref} = stream), do: failed(stream)
    defp consume(_event, stream), do: stream

    defp consume_response(stream, event) do
      case Response.consume(stream.response, event) do
        %Response{} = response -> %{stream | response: response}
        {:done, response} -> %{stream | result: :done, response: response}
        {:error, error} -> cancel(stream, error)
      end
    end

    defp failed(stream), do: cancel(stream, @unknown)

    defp cancel(stream, error) do
      %{stream | result: {:error, error}, socket: Client.cancel(stream.socket, stream.ref)}
    end

    defp close(stream) do
      socket =
        if is_nil(stream.result),
          do: Client.cancel(stream.socket, stream.ref),
          else: stream.socket

      _ = HTTP2.close(socket)
      :ok
    end
  end
end
