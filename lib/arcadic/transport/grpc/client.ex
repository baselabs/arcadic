# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(Protobuf) do
  defmodule Arcadic.Transport.Grpc.Client do
    @moduledoc false

    alias Arcadic.{Conn, Error, TransportError}
    alias Arcadic.Transport.Grpc.{ChannelPool, Connection, Response}
    alias Com.Arcadedb.Grpc, as: Proto
    alias Mint.HTTP2

    @data_service "/com.arcadedb.grpc.ArcadeDbService/"
    @admin_service "/com.arcadedb.grpc.ArcadeDbAdminService/"
    @rpc %{
      execute_query: {@data_service <> "ExecuteQuery", Proto.ExecuteQueryResponse},
      execute_command: {@data_service <> "ExecuteCommand", Proto.ExecuteCommandResponse},
      stream_query: {@data_service <> "StreamQuery", Proto.QueryResult},
      graph_batch_load: {@data_service <> "GraphBatchLoad", Proto.GraphBatchResult},
      bulk_insert: {@data_service <> "BulkInsert", Proto.InsertSummary},
      insert_stream: {@data_service <> "InsertStream", Proto.InsertSummary},
      create_record: {@data_service <> "CreateRecord", Proto.CreateRecordResponse},
      lookup_by_rid: {@data_service <> "LookupByRid", Proto.LookupByRidResponse},
      update_record: {@data_service <> "UpdateRecord", Proto.UpdateRecordResponse},
      delete_record: {@data_service <> "DeleteRecord", Proto.DeleteRecordResponse},
      begin_transaction: {@data_service <> "BeginTransaction", Proto.BeginTransactionResponse},
      commit_transaction: {@data_service <> "CommitTransaction", Proto.CommitTransactionResponse},
      rollback_transaction:
        {@data_service <> "RollbackTransaction", Proto.RollbackTransactionResponse},
      list_databases: {@admin_service <> "ListDatabases", Proto.ListDatabasesResponse},
      exists_database: {@admin_service <> "ExistsDatabase", Proto.ExistsDatabaseResponse},
      get_database_info: {@admin_service <> "GetDatabaseInfo", Proto.GetDatabaseInfoResponse},
      create_database: {@admin_service <> "CreateDatabase", Proto.CreateDatabaseResponse},
      drop_database: {@admin_service <> "DropDatabase", Proto.DropDatabaseResponse},
      get_server_info: {@admin_service <> "GetServerInfo", Proto.GetServerInfoResponse},
      ping: {@admin_service <> "Ping", Proto.PingResponse}
    }
    @connect_timeout 15_000
    @stream_receive_window 65_535
    @send_timeout 15_000
    @default_unary_timeout 10_000
    @transient_connect [:closed, :econnrefused, :econnreset, :enetunreach, :ehostunreach]
    @unknown %TransportError{reason: :outcome_unknown}

    def unary(conn, operation, request, opts) do
      deadline = deadline(opts[:timeout] || @default_unary_timeout)

      with {:ok, endpoint} <- endpoint(conn),
           {:ok, frame} <- Response.frame(request) do
        request = fn pid ->
          Connection.request(pid, Map.fetch!(@rpc, operation), opts[:metadata], frame, deadline)
        end

        run_unary(Process.whereis(ChannelPool), endpoint, deadline, request)
      end
    end

    defp run_unary(nil, endpoint, deadline, request),
      do: on_connection(endpoint, deadline, request)

    defp run_unary(pool, endpoint, deadline, request) do
      with {:ok, pid} <- ChannelPool.checkout(pool, endpoint, deadline), do: request.(pid)
    end

    defp on_connection(endpoint, deadline, fun) do
      with {:ok, pid} <- Connection.start(endpoint, deadline, self()) do
        try do
          fun.(pid)
        after
          Connection.close(pid)
        end
      end
    end

    def cursor(conn, operation, request, opts),
      do: Arcadic.Transport.Grpc.Stream.cursor(conn, Map.fetch!(@rpc, operation), request, opts)

    def upload(conn, operation, requests, opts),
      do: Arcadic.Transport.Grpc.Stream.upload(conn, Map.fetch!(@rpc, operation), requests, opts)

    def endpoint(%Conn{} = conn) do
      uri = URI.parse(conn.base_url)
      host = uri.host || "localhost"
      port = uri.port || 50_051
      opts = conn.transport_options

      if uri.scheme in ["grpcs", "grpc+tls", "https"] or Keyword.get(opts, :tls, false) do
        case Keyword.take(opts, [:cacertfile, :cacerts]) do
          [] ->
            {:ok, {:https, host, port, []}}

          [_] = trust ->
            {:ok, {:https, host, port, trust}}

          _ ->
            {:error,
             %Error{
               reason: :invalid_transport_options,
               message: "pass at most one of :cacertfile or :cacerts in :transport_options"
             }}
        end
      else
        {:ok, {:http, host, port, []}}
      end
    end

    def connect(endpoint, mode, deadline), do: connect(endpoint, mode, deadline, 1)

    defp connect({scheme, host, port, trust} = endpoint, kind, deadline, retries) do
      timeout = min(remaining(deadline), @connect_timeout)
      transport = [timeout: timeout, send_timeout: @send_timeout, send_timeout_close: true]

      transport =
        if scheme == :https,
          do: [verify: :verify_peer, depth: 3] ++ trust ++ transport,
          else: transport

      if timeout == 0 do
        {:error, %TransportError{reason: :timeout}}
      else
        opts = [
          mode: :active,
          hostname: host,
          transport_opts: transport,
          client_settings: [enable_push: false]
        ]

        opts =
          if kind == :dedicated do
            opts
            |> Keyword.put(:connection_window_size, @stream_receive_window)
            |> Keyword.put(:receive_window_update_threshold, div(@stream_receive_window, 2))
            |> Keyword.put(:client_settings,
              enable_push: false,
              initial_window_size: @stream_receive_window
            )
          else
            opts
          end

        case HTTP2.connect(scheme, host, port, opts) do
          {:ok, socket} ->
            {:ok, socket}

          {:error, %Mint.TransportError{reason: reason}}
          when retries > 0 and reason in @transient_connect ->
            Process.sleep(min(25, remaining(deadline)))
            connect(endpoint, kind, deadline, retries - 1)

          {:error, _} ->
            {:error, %TransportError{reason: :connect_failed}}
        end
      end
    rescue
      _ -> {:error, %TransportError{reason: :connect_failed}}
    end

    def open(socket, path, metadata, deadline) do
      case remaining(deadline) do
        0 ->
          {:error, socket, %TransportError{reason: :timeout}}

        timeout ->
          headers = [
            {"content-type", "application/grpc"},
            {"te", "trailers"},
            {"grpc-accept-encoding", "gzip"}
          ]

          headers =
            if timeout == :infinity,
              do: headers,
              else: [{"grpc-timeout", grpc_timeout(timeout)} | headers]

          case HTTP2.request(socket, "POST", path, headers ++ Enum.to_list(metadata), :stream) do
            {:ok, socket, ref} ->
              {:ok, socket, ref}

            {:error, socket, %Mint.HTTPError{reason: reason}}
            when reason in [:closed, :closed_for_writing, :too_many_concurrent_requests] ->
              {:error, socket, %TransportError{reason: :not_sent}}

            {:error, socket, reason} ->
              {:error, retire_on_send_failure(socket, reason), @unknown}
          end
      end
    end

    def send_chunk(socket, ref, data) do
      case HTTP2.stream_request_body(socket, ref, data) do
        {:ok, socket} -> {:ok, socket}
        {:error, socket, reason} -> {:error, retire_on_send_failure(socket, reason), @unknown}
      end
    end

    def send_size(socket, ref) do
      max(
        0,
        min(
          HTTP2.get_window_size(socket, :connection),
          HTTP2.get_window_size(socket, {:request, ref})
        )
      )
    end

    def cancel(socket, ref) do
      case HTTP2.cancel_request(socket, ref) do
        {:ok, socket} -> socket
        {:error, socket, reason} -> retire_on_send_failure(socket, reason)
      end
    end

    # A transport write failure can leave a partial HTTP/2 frame on the wire.
    defp retire_on_send_failure(socket, %Mint.TransportError{}) do
      {:ok, socket} = HTTP2.close(socket)
      socket
    end

    defp retire_on_send_failure(socket, _error), do: socket

    def deadline(:infinity), do: :infinity
    def deadline(timeout), do: System.monotonic_time(:millisecond) + timeout

    def remaining(:infinity), do: :infinity
    def remaining(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)

    defp grpc_timeout(ms) when ms <= 99_999_999, do: Integer.to_string(ms) <> "m"

    defp grpc_timeout(ms) when ms <= 99_999_999_000,
      do: Integer.to_string(div(ms + 999, 1000)) <> "S"

    defp grpc_timeout(ms) do
      minutes = div(ms + 59_999, 60_000)
      if minutes <= 99_999_999, do: Integer.to_string(minutes) <> "M", else: "99999999H"
    end
  end
end
