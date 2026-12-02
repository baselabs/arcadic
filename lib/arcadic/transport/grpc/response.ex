# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(Protobuf) do
  defmodule Arcadic.Transport.Grpc.Response do
    @moduledoc false

    alias Arcadic.{Error, TransportError}
    alias Com.Arcadedb.Grpc.GraphBatchResult

    @max_message_bytes 16 * 1024 * 1024
    @max_progress_bytes 4096
    @unknown %TransportError{reason: :outcome_unknown}

    defstruct [
      :decoder,
      :http_status,
      :encoding,
      :terminal,
      :arity,
      frame: {:header, <<>>},
      replies: [],
      buffered_bytes: 0
    ]

    def new(decoder, arity), do: %__MODULE__{decoder: decoder, arity: arity}

    def frame(%module{} = request) do
      data = module.encode(request)

      if byte_size(data) <= @max_message_bytes do
        {:ok, <<0, byte_size(data)::32, data::binary>>}
      else
        {:error, %Error{reason: :invalid_params}}
      end
    rescue
      _ -> {:error, %Error{reason: :invalid_params}}
    end

    def consume(%__MODULE__{http_status: nil} = response, {:status, status}),
      do: %{response | http_status: status}

    def consume(%__MODULE__{terminal: nil} = response, {:headers, headers}),
      do: headers(response, headers)

    def consume(%__MODULE__{terminal: nil, encoding: encoding} = response, {:data, data})
        when encoding in [:identity, :gzip],
        do: decode_frames(response, data)

    def consume(%__MODULE__{terminal: :ok, frame: {:header, <<>>}} = response, :done),
      do: {:done, response}

    def consume(%__MODULE__{terminal: {:error, error}, frame: {:header, <<>>}}, :done),
      do: {:error, error}

    def consume(%__MODULE__{}, _event), do: {:error, @unknown}

    defp headers(%{http_status: 200, encoding: nil} = response, headers) do
      with true <- grpc_content_type?(header_values(headers, "content-type")),
           {:ok, encoding} <- encoding(header_values(headers, "grpc-encoding")) do
        terminal(%{response | encoding: encoding}, headers, :initial)
      else
        _ -> {:error, @unknown}
      end
    end

    defp headers(%{http_status: 200, encoding: encoding} = response, headers)
         when encoding in [:identity, :gzip],
         do: terminal(response, headers, :trailing)

    defp headers(_response, _headers), do: {:error, @unknown}

    defp terminal(response, headers, phase) do
      case header_values(headers, "grpc-status") do
        [] when phase == :initial ->
          response

        ["0"] ->
          %{response | terminal: :ok}

        [value] ->
          case Integer.parse(value) do
            {status, ""} when status in 1..16 ->
              error = Error.from_grpc_status(status, headers, progress(response.decoder, headers))
              %{response | terminal: {:error, error}}

            _ ->
              {:error, @unknown}
          end

        _ ->
          {:error, @unknown}
      end
    end

    defp header_values(headers, key), do: for({^key, value} <- headers, do: value)

    defp grpc_content_type?(["application/grpc"]), do: true
    defp grpc_content_type?([<<"application/grpc+", _::binary>>]), do: true
    defp grpc_content_type?([<<"application/grpc;", _::binary>>]), do: true
    defp grpc_content_type?(_), do: false

    defp encoding([]), do: {:ok, :identity}
    defp encoding(["identity"]), do: {:ok, :identity}
    defp encoding(["gzip"]), do: {:ok, :gzip}
    defp encoding(_), do: :error

    defp progress(GraphBatchResult, headers) do
      with [data] when byte_size(data) <= @max_progress_bytes <-
             header_values(headers, "arcadedb-graph-batch-result-bin"),
           {:ok, binary} <- decode_base64(data),
           %GraphBatchResult{
             partial_commit: partial,
             vertices_created: vertices,
             edges_created: edges
           }
           when vertices >= 0 and edges >= 0 <- GraphBatchResult.decode(binary) do
        %{partial_commit: partial, vertices_created: vertices, edges_created: edges}
      else
        _ -> nil
      end
    rescue
      _ -> nil
    end

    defp progress(_decoder, _headers), do: nil

    defp decode_base64(data) do
      case Base.decode64(data, padding: false) do
        :error -> Base.decode64(data)
        result -> result
      end
    end

    defp decode_frames(%{arity: arity, replies: [_]}, data)
         when arity in [:one, :raw] and data != <<>>,
         do: {:error, @unknown}

    defp decode_frames(%{frame: {:header, header}} = response, data) do
      need = 5 - byte_size(header)

      if byte_size(data) < need do
        %{response | frame: {:header, header <> data}}
      else
        <<prefix::binary-size(need), rest::binary>> = data

        case header <> prefix do
          <<flag, size::32>> when flag in 0..1 and size <= @max_message_bytes ->
            decode_frames(%{response | frame: {:body, flag, size, []}}, rest)

          _ ->
            {:error, @unknown}
        end
      end
    end

    defp decode_frames(%{frame: {:body, flag, need, acc}} = response, data)
         when byte_size(data) < need,
         do: %{
           response
           | frame: {:body, flag, need - byte_size(data), [:binary.copy(data) | acc]}
         }

    defp decode_frames(%{frame: {:body, flag, need, acc}} = response, data) do
      <<part::binary-size(need), rest::binary>> = data

      frame = {flag, response.encoding, Enum.reverse(acc, [part])}

      case save_reply(response, frame) do
        %__MODULE__{} = response ->
          decode_frames(%{response | frame: {:header, <<>>}}, rest)

        {:error, _} = error ->
          error
      end
    end

    def decode_reply(decoder, {flag, encoding, data}) do
      with {:ok, payload} <- unpack(flag, encoding, data),
           {:ok, reply} <- decode(decoder, payload) do
        {:ok, reply}
      else
        :error -> {:error, @unknown}
      end
    end

    defp save_reply(%{arity: :raw} = response, frame), do: %{response | replies: [frame]}

    defp save_reply(%{arity: {:cursor, limit}} = response, frame) do
      with {:ok, reply} <- decode_reply(response.decoder, frame) do
        bytes = :erlang.external_size(reply) + 64

        if response.buffered_bytes + bytes <= limit do
          %{
            response
            | replies: [{reply, bytes} | response.replies],
              buffered_bytes: response.buffered_bytes + bytes
          }
        else
          {:error, %Error{reason: :cursor_buffer_exceeded}}
        end
      end
    end

    defp save_reply(response, frame) do
      with {:ok, reply} <- decode_reply(response.decoder, frame),
           do: %{response | replies: [reply | response.replies]}
    end

    defp decode(module, data) do
      {:ok, module.decode(data)}
    rescue
      _ -> :error
    end

    defp unpack(0, _encoding, data), do: {:ok, IO.iodata_to_binary(data)}

    defp unpack(1, :gzip, data) do
      z = :zlib.open()

      try do
        :ok = :zlib.inflateInit(z, 31, :error)

        with {:ok, result} <- inflate(z, data, 0, []),
             :ok <- :zlib.inflateEnd(z) do
          {:ok, result}
        end
      rescue
        _ -> :error
      after
        :zlib.close(z)
      end
    end

    defp unpack(1, _encoding, _data), do: :error

    defp inflate(z, data, size, parts) do
      case :zlib.safeInflate(z, data) do
        {status, output} when status in [:finished, :continue] ->
          total = size + IO.iodata_length(output)

          cond do
            total > @max_message_bytes -> :error
            status == :finished -> {:ok, IO.iodata_to_binary(Enum.reverse(parts, [output]))}
            true -> inflate(z, [], total, [output | parts])
          end

        _ ->
          :error
      end
    end
  end
end
