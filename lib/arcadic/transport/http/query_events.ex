# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Transport.HTTP.QueryEvents do
  @moduledoc false

  alias Arcadic.{Conn, Error, Transaction}
  alias Arcadic.Transport.HTTP
  alias Arcadic.Transport.HTTP.QueryReader

  @default_buffer 16 * 1024 * 1024
  @default_timeout 15_000
  @default_request_timeout 60_000
  @max_timeout 4_294_967_295

  @request_id ~r/\A[!#$%&'*+\-.^_\x60|~0-9A-Za-z]+\z/

  defstruct [:conn, :request]

  def new(conn, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def new(%Conn{transport_options: options} = conn, request, opts) when options in [[], nil] do
    request_id = validate_request_id!(opts[:request_id])
    validate_limit!(opts[:limit])

    timeout = Keyword.get(opts, :timeout, conn.timeout || @default_timeout)

    request_timeout =
      Keyword.get(opts, :request_timeout, conn.request_timeout || @default_request_timeout)

    max_buffer_bytes = Keyword.get(opts, :max_buffer_bytes, @default_buffer)

    if timeout != :infinity, do: validate_timeout!(timeout, :timeout)
    validate_timeout!(request_timeout, :request_timeout)

    unless is_integer(max_buffer_bytes) and max_buffer_bytes > 0 do
      raise ArgumentError, "max_buffer_bytes must be a positive integer"
    end

    with {:ok, endpoint} <- endpoint(conn), {:ok, body} <- encode(request, opts) do
      headers = [
        {"accept", "application/x-ndjson"},
        {"content-type", "application/json"}
        | HTTP.headers(conn)
      ]

      headers = if request_id, do: [{"x-request-id", request_id} | headers], else: headers

      config = %{
        endpoint: endpoint,
        headers: headers,
        body: body,
        request_id: request_id,
        limit: opts[:limit],
        progress: conn.transaction_progress,
        timeout: timeout,
        request_timeout: request_timeout,
        max_buffer_bytes: max_buffer_bytes
      }

      {:ok, %__MODULE__{conn: conn, request: config}}
    end
  end

  def new(_conn, _request, _opts) do
    {:error,
     %Error{reason: :not_supported, message: "query events require default HTTP adapter options"}}
  end

  defp endpoint(conn) do
    case URI.new(conn.base_url) do
      {:ok,
       %URI{scheme: scheme, host: host, port: port, userinfo: nil, query: nil, fragment: nil} =
           uri}
      when scheme in ["http", "https"] and is_binary(host) and byte_size(host) > 0 and
             port in 1..65_535 ->
        target = (uri.path || "") <> "/api/v1/query/" <> conn.database
        {:ok, {if(scheme == "https", do: :https, else: :http), host, port, target}}

      _ ->
        {:error,
         %Error{reason: :not_supported, message: "query events require an HTTP or HTTPS base URL"}}
    end
  end

  defp encode(request, opts) do
    {:ok, request |> HTTP.build_body(opts) |> Jason.encode!()}
  rescue
    _ in [Jason.EncodeError, Protocol.UndefinedError] -> {:error, %Error{reason: :invalid_params}}
  end

  defp validate_request_id!(nil), do: nil

  defp validate_request_id!(id) when is_binary(id) and byte_size(id) in 1..128 do
    if Regex.match?(@request_id, id), do: id, else: invalid_request_id!()
  end

  defp validate_request_id!(_), do: invalid_request_id!()

  defp invalid_request_id!,
    do: raise(ArgumentError, "request_id must be an ASCII token of 1 to 128 bytes")

  defp validate_limit!(nil), do: :ok
  defp validate_limit!(limit) when limit in -1..2_147_483_647, do: :ok

  defp validate_limit!(_),
    do: raise(ArgumentError, "limit must be an integer from -1 to 2147483647")

  defp validate_timeout!(timeout, _name) when timeout in 1..@max_timeout, do: :ok

  defp validate_timeout!(_timeout, name),
    do: raise(ArgumentError, "#{name} must be a positive integer of at most #{@max_timeout} ms")

  def reduce(_stream, {:halt, acc}, _reducer), do: {:halted, acc}

  def reduce(stream, {:suspend, acc}, reducer),
    do: {:suspended, acc, &reduce(stream, &1, reducer)}

  def reduce(stream, {:cont, acc}, reducer) do
    if Transaction.query_reader_available?(stream.conn) do
      reader = QueryReader.start(stream.request)
      owner = self()

      Transaction.register_query_reader(stream.conn, reader, fn ->
        QueryReader.stop(reader, :halted)
      end)

      drain(stream.conn, reader, owner, {:cont, acc}, reducer)
    else
      finish(session_error(), acc, reducer)
    end
  end

  defp drain(conn, reader, owner, {:suspend, acc}, reducer),
    do: {:suspended, acc, &drain(conn, reader, owner, &1, reducer)}

  defp drain(conn, reader, owner, {:halt, acc}, _reducer) do
    if self() == owner and Transaction.query_reader_registered?(conn, reader) do
      stop(conn, reader, :halted)
    end

    {:halted, acc}
  end

  defp drain(conn, reader, owner, {:cont, acc}, reducer) do
    if self() == owner and Transaction.query_reader_registered?(conn, reader) do
      case QueryReader.pull(reader) do
        {:row, _} = row ->
          next = reduce_row(conn, reader, row, acc, reducer)
          drain(conn, reader, owner, next, reducer)

        terminal ->
          Transaction.unregister_query_reader(conn, reader)
          finish(terminal, acc, reducer)
      end
    else
      finish(session_error(), acc, reducer)
    end
  end

  defp reduce_row(conn, reader, row, acc, reducer) do
    reducer.(row, acc)
  catch
    kind, reason ->
      stop(conn, reader, :consumer_failed)
      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  defp stop(conn, reader, reason) do
    Transaction.unregister_query_reader(conn, reader)
    QueryReader.stop(reader, reason)
  end

  defp finish(event, acc, reducer), do: finish(reducer.(event, acc))

  defp finish({:cont, acc}), do: {:done, acc}
  defp finish({:halt, acc}), do: {:halted, acc}
  defp finish({:suspend, acc}), do: {:suspended, acc, &finish/1}

  defp session_error, do: {:error, %Error{reason: :transaction_unsupported}}

  defimpl Enumerable do
    def reduce(stream, acc, reducer),
      do: Arcadic.Transport.HTTP.QueryEvents.reduce(stream, acc, reducer)

    def count(_stream), do: {:error, __MODULE__}
    def member?(_stream, _value), do: {:error, __MODULE__}
    def slice(_stream), do: {:error, __MODULE__}
  end

  defimpl Inspect do
    def inspect(_stream, _opts), do: "#Arcadic.QueryEvents<>"
  end
end
