# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Transport.HTTP.NDJSON do
  @moduledoc false

  alias Arcadic.{Error, Result}

  defstruct [
    :max_bytes,
    :request_id,
    :status,
    :limit,
    :end_of_body,
    :terminal,
    :failure,
    mode: :headers,
    chunks: [],
    buffer: "",
    fragments: [],
    unread: 0,
    rows: 0
  ]

  def new(max_bytes, request_id, limit \\ nil) do
    limit = if is_integer(limit) and limit <= 0, do: -1, else: limit
    %__MODULE__{max_bytes: max_bytes, request_id: request_id, limit: limit}
  end

  def headers(%{mode: :headers} = state, status, headers) do
    state = %{state | status: status}

    cond do
      status in 300..399 ->
        fail(state, :http_redirect)

      not echo?(state.request_id, headers) ->
        fail(state, :unexpected_response)

      status not in 200..299 ->
        %{state | mode: :http_error}

      header_values(headers, "content-encoding") not in [[], ["identity"]] ->
        fail(state, :unexpected_response)

      true ->
        negotiate(state, header_values(headers, "content-type"))
    end
  end

  defp negotiate(state, [content_type]) do
    [type | _] = :binary.split(content_type, ";")

    case type |> String.trim() |> String.downcase(:ascii) do
      "application/x-ndjson" -> %{state | mode: :ndjson}
      "application/json" -> fail(state, :not_supported)
      _ -> fail(state, :unexpected_response)
    end
  end

  defp negotiate(state, _), do: fail(state, :unexpected_response)

  defp echo?(nil, _headers), do: true
  defp echo?(id, headers), do: header_values(headers, "x-request-id") == [id]
  defp header_values(headers, key), do: for({^key, value} <- headers, do: value)

  def data(%{failure: failure} = state, _bytes) when not is_nil(failure), do: state
  def data(state, ""), do: state

  def data(state, bytes) do
    unread = state.unread + byte_size(bytes)

    if unread <= state.max_bytes do
      %{state | chunks: [bytes | state.chunks], unread: unread}
    else
      fail(state, :resource_exhausted)
    end
  end

  def end_of_body(state, result), do: %{state | end_of_body: result}

  def next(%{failure: failure} = state) when not is_nil(failure),
    do: {{:error, failure}, state}

  def next(%{mode: :http_error, end_of_body: :done} = state) do
    body = state.chunks |> Enum.reverse() |> IO.iodata_to_binary()
    {{:error, Error.from_stream_response(state.status, decode_object(body))}, state}
  end

  def next(%{mode: :ndjson, chunks: [chunk], buffer: ""} = state),
    do: next(%{state | chunks: [], buffer: chunk})

  def next(%{mode: :ndjson, chunks: [_ | _]} = state) do
    buffer = IO.iodata_to_binary([state.buffer | Enum.reverse(state.chunks)])
    next(%{state | chunks: [], buffer: buffer})
  end

  def next(%{mode: :ndjson, buffer: <<_byte, _rest::binary>>} = state) do
    case :binary.match(state.buffer, "\n") do
      {size, 1} ->
        <<line::binary-size(^size), "\n", rest::binary>> = state.buffer
        line = complete_line(line, state.fragments)

        state = %{
          state
          | buffer: rest,
            fragments: [],
            unread: state.unread - byte_size(line) - 1
        }

        event(state, trim_cr(line))

      :nomatch ->
        # Copy a tail so a short split line cannot retain an entire receive batch.
        fragments = [:binary.copy(state.buffer) | state.fragments]
        next(%{state | buffer: "", fragments: fragments})
    end
  end

  def next(%{end_of_body: nil} = state), do: {:more, state}

  def next(%{end_of_body: :done, fragments: [], terminal: terminal} = state)
      when not is_nil(terminal),
      do: {terminal, state}

  def next(%{end_of_body: :closed, fragments: [], terminal: {:error, _} = terminal} = state),
    do: {terminal, state}

  def next(%{end_of_body: body_end} = state) when body_end in [:done, :closed],
    do: next(fail(state, :stream_incomplete))

  def next(state), do: next(fail(state, :unexpected_response))

  defp complete_line(line, []), do: line

  defp complete_line(line, fragments),
    do: fragments |> Enum.reverse([line]) |> IO.iodata_to_binary()

  defp trim_cr(""), do: ""

  defp trim_cr(line) do
    size = byte_size(line) - 1

    case line do
      <<text::binary-size(^size), "\r">> -> text
      _ -> line
    end
  end

  defp event(state, ""), do: next(state)

  defp event(%{terminal: nil} = state, line),
    do: envelope(state, decode_object(line))

  defp event(state, _line), do: next(fail(state, :unexpected_response))

  defp envelope(%{rows: rows, limit: limit} = state, %{"record" => row} = object)
       when is_map(row) and map_size(object) == 1 and (limit in [nil, -1] or rows < limit),
       do: {{:row, Result.strip_row(row)}, %{state | rows: state.rows + 1}}

  defp envelope(state, %{"stats" => stats} = object) when map_size(object) == 1,
    do: finish_stats(state, stats)

  defp envelope(state, %{"error" => %{"status" => status} = body} = object)
       when is_integer(status) and status in 400..599 and map_size(object) == 1 do
    next(%{state | terminal: {:error, Error.from_stream_response(status, body)}})
  end

  defp envelope(state, _object), do: next(fail(state, :unexpected_response))

  defp finish_stats(
         %{rows: returned, limit: expected} = state,
         %{"returned" => returned, "limit" => limit, "truncated" => truncated} = stats
       )
       when is_integer(limit) and is_boolean(truncated) and map_size(stats) == 3 and
              expected in [nil, limit] do
    if consistent_stats?(limit, returned, truncated) do
      next(%{
        state
        | terminal: {:done, %{limit: limit, returned: returned, truncated: truncated}}
      })
    else
      next(fail(state, :unexpected_response))
    end
  end

  defp finish_stats(state, _stats), do: next(fail(state, :unexpected_response))

  # An unlimited read never truncates. A limited read returns at most the limit
  # and reports truncation only when it returned exactly the limit.
  defp consistent_stats?(-1, _returned, truncated), do: not truncated

  defp consistent_stats?(limit, returned, truncated) when limit > 0,
    do: returned <= limit and (not truncated or returned == limit)

  defp consistent_stats?(_limit, _returned, _truncated), do: false

  defp decode_object(bytes) do
    case Jason.decode(bytes, strings: :copy) do
      {:ok, object} when is_map(object) -> object
      _ -> %{}
    end
  end

  defp fail(state, reason),
    do: %{
      state
      | failure: %Error{reason: reason, http_status: state.status},
        chunks: [],
        buffer: "",
        fragments: []
    }
end
