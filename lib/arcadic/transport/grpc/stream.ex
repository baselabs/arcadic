# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(Protobuf) do
  defmodule Arcadic.Transport.Grpc.Stream do
    @moduledoc false

    alias Arcadic.Transport.Grpc.{Client, Connection, Response}

    def cursor(conn, rpc, request, opts) do
      Elixir.Stream.resource(
        fn -> open_cursor(conn, rpc, request, opts) end,
        &next/1,
        fn {pid, _} -> Connection.close(pid) end
      )
    end

    def upload(conn, rpc, [first | rest], opts) do
      deadline = Client.deadline(opts[:timeout] || :infinity)

      with {:ok, frame} <- Response.frame(first),
           {:ok, endpoint} <- Client.endpoint(conn),
           {:ok, pid} <- Connection.start(endpoint, deadline, self(), :dedicated) do
        try do
          Connection.request(pid, rpc, opts[:metadata], frame, deadline, rest)
        after
          Connection.close(pid)
        end
      end
    end

    defp open_cursor(conn, rpc, request, opts) do
      deadline = Client.deadline(opts[:timeout] || :infinity)

      with {:ok, frame} <- Response.frame(request),
           {:ok, endpoint} <- Client.endpoint(conn),
           {:ok, pid} <- Connection.start(endpoint, deadline, self(), :dedicated) do
        case Connection.cursor(
               pid,
               rpc,
               opts[:metadata],
               frame,
               deadline,
               opts[:max_buffer_bytes]
             ) do
          :ok ->
            {pid, :open}

          {:error, error} ->
            Connection.close(pid)
            raise error
        end
      else
        {:error, error} -> raise error
      end
    end

    defp next({pid, :done}), do: {:halt, {pid, :done}}

    defp next({pid, :open} = state) do
      case Connection.pull(pid) do
        {:ok, _} = reply -> {[reply], state}
        {:error, _} = error -> {[error], {pid, :done}}
        :done -> {:halt, state}
      end
    end
  end
end
