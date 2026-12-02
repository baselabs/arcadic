# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(Protobuf) do
  defmodule Arcadic.Transport.Grpc do
    @moduledoc """
    Executes queries, transactions, and data operations through ArcadeDB's
    optional gRPC plugin (`GrpcServerPlugin`).

    The server runs a streaming query once and sends batches as the caller
    consumes the stream. Session-scoped requests carry a transaction ID.
    Use HTTP for server settings, user administration, login, and logout.

    ## Selecting it

        conn =
          Arcadic.connect("grpc://localhost:50051", "mydb",
            transport: Arcadic.Transport.Grpc,
            auth: {"root", System.fetch_env!("PW")}
          )

    Requires the optional dependency `{:protobuf, "~> 0.17.1"}`. The endpoint
    comes from `Arcadic.Conn`. Use username and password authentication.
    Admin RPCs authenticate with credentials in the request, and data RPCs
    also send ArcadeDB's authentication metadata.

    ## Deadlines

    The per-call or connection-level `:timeout` sets a monotonic RPC deadline.
    Unary calls default to ten seconds. Streams default to an unbounded
    deadline. The client retries a transient connection failure once before
    sending a request.

    ## Cursors, ingest, and pooling

    A cursor opens a dedicated connection on its first pull. Its owner handles
    HTTP/2 keepalives even while the consumer pauses. Unread decoded batches
    have a 16 MiB default budget, configurable with `:max_buffer_bytes`.
    Exceeding it cancels the RPC and returns `:cursor_buffer_exceeded` on the next
    pull. An early halt also cancels the RPC and closes the connection. Connect
    failures raise at enumeration. A failure after dispatch yields an error
    element. Client-streamed ingest also uses a dedicated connection and
    writes within both HTTP/2 send windows.

    Add `{Arcadic.Transport.Grpc.ChannelPool, []}` to share one multiplexed
    connection for unary calls per endpoint and TLS trust configuration.
    Without a pool, each unary call opens a connection.

    ## TLS

    Use `grpcs://`, `grpc+tls://`, `https://`, or
    `transport_options: [tls: true]` to enable TLS. Mint verifies the server
    certificate and hostname. It uses the OS trust store unless you configure
    `:cacertfile` or `:cacerts`.

    ## Errors and values

    The transport classifies terminal gRPC statuses and exception-class
    trailers as described in `Arcadic.Error`. It discards the raw description
    and value-bearing trailers. Arcadic telemetry reports structure only.
    A reply lost or rejected by the client after dispatch yields
    `:outcome_unknown`. See `Arcadic.TransportError`.

    Protobuf requests, response frames, and decompressed messages are capped
    at 16 MiB per message. Values outside the wire type, such as a non-UTF-8
    string or an integer outside int64, are rejected before encoding. DECIMAL
    values decode to `Decimal` with the server's precision and scale.

    `batch_ingest` uses ArcadeDB's `GraphBatchLoad` RPC. See `Arcadic.Bulk` for
    transaction boundaries and partial progress.
    """
    @behaviour Arcadic.Transport

    alias Arcadic.{Conn, Error, TransportError}
    alias Arcadic.Transport.Grpc.Client

    alias Com.Arcadedb.Grpc.{
      BeginTransactionRequest,
      BulkInsertRequest,
      CommitTransactionRequest,
      CreateDatabaseRequest,
      CreateRecordRequest,
      DatabaseCredentials,
      DeleteRecordRequest,
      DropDatabaseRequest,
      ExecuteCommandRequest,
      ExecuteQueryRequest,
      ExistsDatabaseRequest,
      GetDatabaseInfoRequest,
      GetServerInfoRequest,
      GraphBatchChunk,
      GraphBatchOptions,
      GraphBatchRecord,
      GraphBatchResult,
      GrpcList,
      GrpcMap,
      GrpcRecord,
      GrpcValue,
      InsertChunk,
      InsertOptions,
      InsertSummary,
      ListDatabasesRequest,
      LookupByRidRequest,
      PingRequest,
      PropertiesUpdate,
      RollbackTransactionRequest,
      StreamQueryRequest,
      TransactionContext,
      UpdateRecordRequest
    }

    def execute(conn, _, _, _) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    @impl true
    def execute(%Conn{} = conn, :read, %{statement: stmt, params: params, language: lang}, opts) do
      with :ok <- valid_statement(stmt),
           :ok <- valid_query_limit(opts[:limit] || 0),
           {:ok, encoded} <- safe_encode_params(params),
           do: run_query(conn, stmt, encoded, lang, opts)
    end

    def execute(%Conn{} = conn, :write, %{statement: stmt, params: params, language: lang}, opts) do
      with :ok <- valid_statement(stmt),
           {:ok, encoded} <- safe_encode_params(params),
           do: run_command(conn, stmt, encoded, lang, opts)
    end

    # A non-UTF-8 statement makes the protobuf encoder RAISE with the binary echoed (the
    # Rule-3 leak class) — reject value-free BEFORE any channel is opened.
    defp valid_statement(stmt) when is_binary(stmt) do
      if String.valid?(stmt), do: :ok, else: {:error, %Error{reason: :invalid_params}}
    end

    defp valid_query_limit(limit) when limit in -2_147_483_648..2_147_483_647, do: :ok
    defp valid_query_limit(_limit), do: {:error, %Error{reason: :invalid_params}}

    # The caller's timeout reaches EVERY stub call: `opts[:timeout]` (per-call) or `conn.timeout`
    # (conn default). Unset, the client uses the default for the RPC type.
    defp rpcopts(%Conn{} = conn, opts) do
      timeout = Keyword.get(opts, :timeout) || conn.timeout

      maybe_timeout(
        [metadata: metadata(conn), transaction_progress: conn.transaction_progress],
        timeout
      )
    end

    defp maybe_timeout(opts, nil), do: opts
    defp maybe_timeout(opts, timeout), do: Keyword.put(opts, :timeout, timeout)

    defp run_query(conn, stmt, encoded, lang, opts) do
      req = %ExecuteQueryRequest{
        database: conn.database,
        query: stmt,
        parameters: encoded,
        language: normalize_language(lang),
        limit: opts[:limit] || 0,
        credentials: credentials(conn),
        transaction: transaction_context(conn)
      }

      case Client.unary(conn, :execute_query, req, rpcopts(conn, opts)) do
        {:ok, resp} ->
          {:ok, resp.results |> Enum.flat_map(& &1.records) |> Enum.map(&decode_record/1)}

        {:error, _} = error ->
          error
      end
    end

    defp run_command(conn, stmt, encoded, lang, opts) do
      req = %ExecuteCommandRequest{
        database: conn.database,
        command: stmt,
        parameters: encoded,
        language: normalize_language(lang),
        return_rows: true,
        credentials: credentials(conn),
        transaction: transaction_context(conn)
      }

      case Client.unary(conn, :execute_command, req, rpcopts(conn, opts)) do
        {:ok, %{success: true} = resp} -> {:ok, Enum.map(resp.records, &decode_record/1)}
        {:ok, %{success: false}} -> {:error, %Error{reason: :command_failed}}
        {:error, _} = error -> error
      end
    end

    def explain(conn, _, _) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    # EXPLAIN/PROFILE: the facade prepends the prefix; the plan comes back as a row carrying
    # `executionPlanAsString` (human string) + `executionPlan` (the raw plan map).
    @impl true
    def explain(%Conn{} = conn, %{statement: stmt, params: params, language: lang}, opts) do
      with :ok <- valid_statement(stmt),
           {:ok, encoded} <- safe_encode_params(params),
           do: run_explain(conn, stmt, encoded, lang, opts)
    end

    defp run_explain(conn, stmt, encoded, lang, opts) do
      req = %ExecuteQueryRequest{
        database: conn.database,
        query: stmt,
        parameters: encoded,
        language: normalize_language(lang),
        credentials: credentials(conn),
        transaction: transaction_context(conn)
      }

      case Client.unary(conn, :execute_query, req, rpcopts(conn, opts)) do
        {:ok, resp} -> {:ok, plan_from_rows(resp)}
        {:error, _} = error -> error
      end
    end

    defp plan_from_rows(resp) do
      row =
        resp.results |> Enum.flat_map(& &1.records) |> Enum.map(&decode_record/1) |> List.first()

      row = row || %{}

      %{
        plan: Map.get(row, "executionPlanAsString", ""),
        plan_tree: Map.get(row, "executionPlan", %{}),
        rows: []
      }
    end

    def query_stream(conn, _, _) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    @impl true
    def query_stream(%Conn{} = conn, %{statement: stmt, params: params, language: lang}, opts) do
      batch = Keyword.get(opts, :chunk_size, 100)
      limit = Keyword.get(opts, :max_buffer_bytes, 16 * 1024 * 1024)

      unless is_integer(limit) and limit > 0 do
        raise ArgumentError, ":max_buffer_bytes must be a positive integer"
      end

      with :ok <- valid_statement(stmt),
           {:ok, encoded} <- safe_encode_params(params) do
        req = %StreamQueryRequest{
          database: conn.database,
          query: stmt,
          parameters: encoded,
          language: normalize_language(lang),
          batch_size: batch,
          retrieval_mode: :CURSOR,
          credentials: credentials(conn),
          transaction: transaction_context(conn)
        }

        rpc_opts = Keyword.put(rpcopts(conn, opts), :max_buffer_bytes, limit)
        messages = Client.cursor(conn, :stream_query, req, rpc_opts)

        {:ok,
         Stream.flat_map(messages, fn
           {:ok, %{records: records}} -> Enum.map(records, &decode_record/1)
           {:error, _} = error -> [error]
         end)}
      end
    end

    def batch_ingest(conn, _, _) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    # --- Bulk graph ingest → GraphBatchLoad (client-streaming; the twin of HTTP POST /api/v1/batch) ---
    @impl true
    # GraphBatchChunk carries NO `transaction` field — a batch cannot join an open tx. Fail CLOSED
    # when the conn holds a session, rather than silently auto-commit the batch OUTSIDE the caller's
    # transaction (a silent-atomicity divergence from HTTP, which rides the session header). A caller
    # in a tx uses an `UNWIND $rows` / `INSERT` statement (document ingest also fails closed in a tx).
    def batch_ingest(%Conn{session_id: sid}, _ndjson, _opts) when is_binary(sid),
      do: {:error, %Error{reason: :transaction_unsupported}}

    def batch_ingest(%Conn{} = conn, ndjson, opts) do
      # Build + VALIDATE all records value-free BEFORE opening the channel: an unencodable value
      # (int > int64, non-UTF-8) → {:error, :invalid_record} with NO value echoed, and no mid-send
      # raise. The re-parse is safe — Bulk only hands us NDJSON it just encoded (bulk.ex).
      with {:ok, records} <- ndjson_to_graph_records(ndjson),
           do: run_graph_batch(conn, records, opts)
    end

    defp run_graph_batch(conn, records, opts) do
      chunk = %GraphBatchChunk{
        database: conn.database,
        credentials: credentials(conn),
        options: graph_batch_options(opts),
        records: records
      }

      case Client.upload(conn, :graph_batch_load, [chunk], rpcopts(conn, opts)) do
        {:ok, %GraphBatchResult{} = result} -> {:ok, graph_result_to_http_shape(result)}
        {:error, _} = error -> error
      end
    end

    defp ndjson_to_graph_records(ndjson) do
      ndjson
      |> IO.iodata_to_binary()
      |> String.split("\n", trim: true)
      |> Enum.reduce_while({:ok, []}, fn line, {:ok, acc} ->
        with {:ok, map} <- Jason.decode(line),
             {:ok, rec} <- map_to_graph_record(map) do
          {:cont, {:ok, [rec | acc]}}
        else
          _ -> {:halt, {:error, %Error{reason: :invalid_record}}}
        end
      end)
      |> case do
        {:ok, recs} -> {:ok, Enum.reverse(recs)}
        {:error, _} = err -> err
      end
    end

    # Map a caller vertex/edge map → GraphBatchRecord: structural keys become typed fields, the rest
    # become value-free-encoded properties (safe_map_entries → :error on an unencodable value).
    defp map_to_graph_record(map) when is_map(map) do
      {structural, props} = Map.split(map, ["@type", "@class", "@id", "@from", "@to"])

      case safe_map_entries(props) do
        {:ok, prop_entries} ->
          {:ok,
           %GraphBatchRecord{
             kind: if(Map.get(structural, "@type") == "edge", do: :EDGE, else: :VERTEX),
             type_name: Map.get(structural, "@class"),
             temp_id: Map.get(structural, "@id"),
             from_ref: Map.get(structural, "@from"),
             to_ref: Map.get(structural, "@to"),
             properties: prop_entries
           }}

        :error ->
          :error
      end
    end

    defp map_to_graph_record(_), do: :error

    defp graph_batch_options(opts) do
      light = Keyword.get(opts, :light_edges)
      commit = Keyword.get(opts, :commit_every)

      if is_nil(light) and is_nil(commit),
        do: nil,
        else: %GraphBatchOptions{light_edges: light || false, commit_every: commit || 0}
    end

    # Re-key the atom-keyed GraphBatchResult → the string-keyed map `Arcadic.Bulk.shape/1` requires
    # (`is_map_key(body, "verticesCreated")`), so Bulk.ingest is transport-transparent across HTTP/gRPC.
    defp graph_result_to_http_shape(%GraphBatchResult{} = r) do
      %{
        "verticesCreated" => r.vertices_created,
        "edgesCreated" => r.edges_created,
        "elapsedMs" => r.elapsed_ms,
        "idMapping" => r.id_mapping || %{}
      }
    end

    def insert_rows(conn, _, _, _) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    # --- Document ingest → BulkInsert (unary; rows into a target class, InsertSummary counts) ---
    @impl true
    # BulkInsert manages its OWN transaction (PER_REQUEST) and does NOT honor an outer session tx —
    # live-proven: a BulkInsert inside `transaction/3` survives the rollback (transaction_mode NONE +
    # a passed TransactionContext did not change this). So, like batch_ingest, FAIL CLOSED inside a tx
    # rather than silently auto-commit outside the caller's transaction (tx symmetry, review #2).
    def insert_rows(%Conn{session_id: sid}, _target_class, _rows, _opts) when is_binary(sid),
      do: {:error, %Error{reason: :transaction_unsupported}}

    def insert_rows(%Conn{} = conn, target_class, rows, opts) do
      # Encode + validate rows value-free BEFORE the wire (same shared encoder as batch_ingest).
      # A `:chunk_size` opt streams the rows via InsertStream (client-streaming, chunked send) instead
      # of the unary BulkInsert — the two share the same InsertSummary result shape.
      with {:ok, grpc_rows} <- encode_rows(rows) do
        cond do
          # Empty rows never hit the wire (defense-in-depth: the facade already short-circuits, but a
          # direct callback caller must not stall — an empty InsertStream sends no chunk + never
          # half-closes, so `recv` would block forever).
          grpc_rows == [] ->
            {:ok, %{received: 0, inserted: 0, updated: 0, ignored: 0, failed: 0, errors: []}}

          Keyword.get(opts, :chunk_size) ->
            run_insert_stream(
              conn,
              target_class,
              grpc_rows,
              Keyword.fetch!(opts, :chunk_size),
              opts
            )

          true ->
            run_bulk_insert(conn, target_class, grpc_rows, opts)
        end
      end
    end

    defp run_bulk_insert(conn, target_class, grpc_rows, opts) do
      req = %BulkInsertRequest{
        database: conn.database,
        credentials: credentials(conn),
        options: insert_options(conn, target_class, opts),
        rows: grpc_rows
      }

      case Client.unary(conn, :bulk_insert, req, rpcopts(conn, opts)) do
        {:ok, %InsertSummary{} = s} -> {:ok, insert_summary_to_map(s)}
        {:error, _} = error -> error
      end
    end

    # InsertStream (client-streaming): send the rows as `size`-sized InsertChunks, `last: true` on the
    # final chunk, then one InsertSummary reply. `options.database` is required (same as BulkInsert).
    defp run_insert_stream(conn, target_class, grpc_rows, size, opts) do
      opts_msg = insert_options(conn, target_class, opts)
      chunks = Enum.chunk_every(grpc_rows, max(size, 1))
      last_index = length(chunks) - 1

      requests =
        chunks
        |> Enum.with_index()
        |> Enum.map(fn {chunk_rows, index} ->
          %InsertChunk{
            database: conn.database,
            credentials: credentials(conn),
            options: opts_msg,
            rows: chunk_rows,
            last: index == last_index
          }
        end)

      case Client.upload(conn, :insert_stream, requests, rpcopts(conn, opts)) do
        {:ok, %InsertSummary{} = summary} -> {:ok, insert_summary_to_map(summary)}
        {:error, _} = error -> error
      end
    end

    defp encode_rows(rows) do
      rows
      |> Enum.reduce_while({:ok, []}, fn row, {:ok, acc} ->
        case row_to_grpc_record(row) do
          {:ok, rec} -> {:cont, {:ok, [rec | acc]}}
          :error -> {:halt, {:error, %Error{reason: :invalid_record}}}
        end
      end)
      |> case do
        {:ok, recs} -> {:ok, Enum.reverse(recs)}
        {:error, _} = err -> err
      end
    end

    defp row_to_grpc_record(row) when is_map(row) do
      case safe_map_entries(row) do
        {:ok, entries} -> {:ok, %GrpcRecord{properties: entries}}
        :error -> :error
      end
    end

    defp row_to_grpc_record(_), do: :error

    # `database` is required in the options (the BulkInsert path reads it there, not only top-level —
    # an unset options.database → "Invalid database name: name is required", live-probed).
    defp insert_options(%Conn{} = conn, target_class, opts) do
      %InsertOptions{
        database: conn.database,
        target_class: target_class,
        key_columns: Keyword.get(opts, :key_columns, []),
        conflict_mode: conflict_mode(Keyword.get(opts, :conflict_mode))
      }
    end

    defp conflict_mode(nil), do: :CONFLICT_ERROR
    defp conflict_mode(:error), do: :CONFLICT_ERROR
    defp conflict_mode(:update), do: :CONFLICT_UPDATE
    defp conflict_mode(:ignore), do: :CONFLICT_IGNORE
    defp conflict_mode(:abort), do: :CONFLICT_ABORT

    defp conflict_mode(_),
      do:
        raise(ArgumentError, "unknown conflict_mode; allowed: [:error, :update, :ignore, :abort]")

    # Value-free: the per-row error carries only `row_index` + a categorical `code` — NEVER the
    # InsertError `message`/`field`, which echo the offending value (Rule 3). `code` is proto-typed a
    # free-form `:string`, so it is NOT trusted verbatim: `safe_code/1` passes it through ONLY if it
    # matches a categorical-token shape (upper-snake, bounded), else `nil` — so a value-bearing `code`
    # for some rejection type cannot leak, regardless of server behavior.
    defp insert_summary_to_map(%InsertSummary{} = s) do
      %{
        received: s.received,
        inserted: s.inserted,
        updated: s.updated,
        ignored: s.ignored,
        failed: s.failed,
        errors: Enum.map(s.errors, fn e -> %{row_index: e.row_index, code: safe_code(e.code)} end)
      }
    end

    defp safe_code(code) when is_binary(code) do
      if Regex.match?(~r/\A[A-Z][A-Z0-9_]{0,63}\z/, code), do: code, else: nil
    end

    defp safe_code(_), do: nil

    def create_record(conn, _, _, _) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    # --- Single-record CRUD (CreateRecord/LookupByRid/UpdateRecord/DeleteRecord; raw maps) ---
    @impl true
    def create_record(%Conn{} = conn, type, props, opts) do
      with {:ok, entries} <- safe_props(props),
           do: run_create_record(conn, type, entries, opts)
    end

    defp run_create_record(conn, type, entries, opts) do
      req = %CreateRecordRequest{
        database: conn.database,
        credentials: credentials(conn),
        type: type,
        record: %GrpcRecord{properties: entries},
        transaction: transaction_context(conn)
      }

      case Client.unary(conn, :create_record, req, rpcopts(conn, opts)) do
        {:ok, %{rid: rid}} when is_binary(rid) and rid != "" -> {:ok, rid}
        {:ok, _} -> {:error, %Error{reason: :unexpected_response}}
        {:error, _} = error -> error
      end
    end

    def lookup_record(conn, _, _) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    @impl true
    def lookup_record(%Conn{} = conn, rid, opts) do
      req = %LookupByRidRequest{
        database: conn.database,
        credentials: credentials(conn),
        rid: rid,
        transaction: transaction_context(conn)
      }

      conn
      |> Client.unary(:lookup_by_rid, req, rpcopts(conn, opts))
      |> lookup_result()
    end

    # An absent record surfaces EITHER as `found: false` OR a NOT_FOUND gRPC status (deleted rid) —
    # both are "absent" (`{:ok, nil}`), so lookup is idempotent; any other error propagates value-free.
    defp lookup_result({:ok, %{found: true, record: rec}}), do: {:ok, decode_record(rec)}
    defp lookup_result({:ok, %{found: false}}), do: {:ok, nil}

    defp lookup_result({:error, %Error{reason: :not_found}}), do: {:ok, nil}
    defp lookup_result({:error, _} = error), do: error

    def update_record(conn, _, _, _) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    @impl true
    def update_record(%Conn{} = conn, rid, props, opts) do
      with {:ok, entries} <- safe_props(props),
           do: run_update_record(conn, rid, entries, opts)
    end

    defp run_update_record(conn, rid, entries, opts) do
      # oneof `payload` is a tagged tuple (like GrpcValue.kind): `replace: true` replaces the whole
      # record; the default merges properties (partial update via PropertiesUpdate).
      payload =
        if Keyword.get(opts, :replace, false),
          do: {:record, %GrpcRecord{properties: entries}},
          else: {:partial, %PropertiesUpdate{properties: entries}}

      req = %UpdateRecordRequest{
        database: conn.database,
        credentials: credentials(conn),
        rid: rid,
        payload: payload,
        transaction: transaction_context(conn)
      }

      case Client.unary(conn, :update_record, req, rpcopts(conn, opts)) do
        {:ok, %{success: true}} -> :ok
        {:ok, _} -> {:error, %Error{reason: :unexpected_response}}
        {:error, _} = error -> error
      end
    end

    def delete_record(conn, _, _) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    @impl true
    def delete_record(%Conn{} = conn, rid, opts) do
      req = %DeleteRecordRequest{
        database: conn.database,
        rid: rid,
        credentials: credentials(conn),
        transaction: transaction_context(conn)
      }

      case Client.unary(conn, :delete_record, req, rpcopts(conn, opts)) do
        {:ok, %{success: true}} -> :ok
        {:ok, _} -> {:error, %Error{reason: :unexpected_response}}
        {:error, _} = error -> error
      end
    end

    # Value-free: an unencodable property value → {:error, :invalid_record}, no echo (Rule 3).
    defp safe_props(props) do
      case safe_map_entries(props) do
        {:ok, entries} -> {:ok, entries}
        :error -> {:error, %Error{reason: :invalid_record}}
      end
    end

    def ready?(conn) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    @impl true
    def ready?(%Conn{} = conn), do: ping(conn)

    def health?(conn) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    @impl true
    def health?(%Conn{} = conn), do: ping(conn)

    def begin(conn, _) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    # --- Transactions (BeginTransaction/CommitTransaction/RollbackTransaction, DATA plane) ---
    # The gRPC tx is a server-side `transaction_id` (portable across separate channels — proven live:
    # begin/execute/commit each ran over their own per-call connection). `execute`/`query_stream`
    # carry it as a `TransactionContext` when `conn.session_id` is set (see transaction_context/1).
    @impl true
    def begin(%Conn{} = conn, opts) do
      req = %BeginTransactionRequest{
        database: conn.database,
        credentials: credentials(conn),
        isolation: isolation(opts[:isolation])
      }

      case Client.unary(conn, :begin_transaction, req, rpcopts(conn, opts)) do
        {:ok, %{transaction_id: id}} when is_binary(id) and id != "" -> {:ok, id}
        {:ok, _} -> {:error, %Error{reason: :transaction_error}}
        {:error, _} = error -> error
      end
    end

    def commit(conn) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    @impl true
    def commit(%Conn{session_id: sid} = conn) when is_binary(sid) do
      req = %CommitTransactionRequest{
        transaction: %TransactionContext{transaction_id: sid, database: conn.database},
        credentials: credentials(conn)
      }

      case Client.unary(conn, :commit_transaction, req, rpcopts(conn, [])) do
        {:ok, %{success: true, committed: true}} ->
          :ok

        {:ok, %{success: true, committed: false}} ->
          {:error, %TransportError{reason: :outcome_unknown}}

        {:ok, _} ->
          {:error, %Error{reason: :transaction_error}}

        {:error, _} = error ->
          error
      end
    end

    def commit(%Conn{}), do: {:error, %Error{reason: :transaction_error}}

    def rollback(conn) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    @impl true
    def rollback(%Conn{session_id: sid} = conn) when is_binary(sid) do
      req = %RollbackTransactionRequest{
        transaction: %TransactionContext{transaction_id: sid, database: conn.database},
        credentials: credentials(conn)
      }

      case Client.unary(conn, :rollback_transaction, req, rpcopts(conn, [])) do
        {:ok, %{success: true}} -> :ok
        {:ok, _} -> {:error, %Error{reason: :transaction_error}}
        {:error, _} = error -> error
      end
    end

    def rollback(%Conn{}), do: {:error, %Error{reason: :transaction_error}}

    def list_databases(conn) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    # --- Admin plane (ArcadeDbAdminService — authenticates by the body `credentials` field, NOT
    # metadata; live-proven: metadata-only → Unauthenticated) ---
    @impl true
    def list_databases(%Conn{} = conn) do
      req = %ListDatabasesRequest{credentials: credentials(conn)}

      case Client.unary(conn, :list_databases, req, rpcopts(conn, [])) do
        {:ok, %{databases: dbs}} -> {:ok, dbs}
        {:error, _} = error -> error
      end
    end

    def database_exists?(conn, _) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    @impl true
    def database_exists?(%Conn{} = conn, name) do
      req = %ExistsDatabaseRequest{credentials: credentials(conn), name: name}

      case Client.unary(conn, :exists_database, req, rpcopts(conn, [])) do
        {:ok, %{exists: exists}} -> {:ok, exists}
        {:error, _} = error -> error
      end
    end

    def database_info(conn) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    @impl true
    def database_info(%Conn{} = conn) do
      req = %GetDatabaseInfoRequest{credentials: credentials(conn), name: conn.database}

      case Client.unary(conn, :get_database_info, req, rpcopts(conn, [])) do
        {:ok, info} ->
          {:ok,
           %{
             database: info.database,
             type: info.type,
             records: info.records,
             classes: info.classes,
             size_bytes: info.size_bytes
           }}

        {:error, _} = error ->
          error
      end
    end

    def server_command(conn, _) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    # `Arcadic.Server` builds command strings routed through `server_command`. Only the stable verbs
    # gRPC has typed RPCs for are recognized (create/drop database — the name is already
    # Identifier-validated by Server); anything else (settings, open/close/align/events/shutdown/
    # profiler/users) has NO gRPC admin RPC → value-free `:not_supported` (no command-tail echo).
    @impl true
    def server_command(%Conn{} = conn, command) when is_binary(command) do
      case parse_server_command(command) do
        {:create_database, name} -> admin_create_database(conn, name)
        {:drop_database, name} -> admin_drop_database(conn, name)
        :unsupported -> {:error, %Error{reason: :not_supported}}
      end
    end

    def server_command(%Conn{}, _command), do: {:error, %Error{reason: :not_supported}}

    def server_get(conn, _) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    # Server.info uses a mode query parameter. GetServerInfo has no mode or metrics.
    @impl true
    def server_get(%Conn{} = conn, path)
        when path in [
               "/api/v1/server",
               "/api/v1/server?mode=basic",
               "/api/v1/server?mode=default",
               "/api/v1/server?mode=cluster"
             ],
        do: admin_server_info(conn)

    def server_get(%Conn{}, _path), do: {:error, %Error{reason: :not_supported}}

    def login(conn) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    # gRPC has no token-session model (auth is metadata/body-creds) — login/logout are HTTP-only.
    @impl true
    def login(%Conn{}), do: {:error, %Error{reason: :not_supported}}

    def logout(conn) when not is_struct(conn, Conn),
      do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

    @impl true
    def logout(%Conn{}), do: {:error, %Error{reason: :not_supported}}

    defp parse_server_command(command) do
      case command |> String.trim() |> String.split(~r/\s+/, parts: 3) do
        [verb, "database", name] ->
          case String.downcase(verb) do
            "create" -> {:create_database, name}
            "drop" -> {:drop_database, name}
            _ -> :unsupported
          end

        _ ->
          :unsupported
      end
    end

    defp admin_create_database(conn, name) do
      req = %CreateDatabaseRequest{credentials: credentials(conn), name: name}

      case Client.unary(conn, :create_database, req, rpcopts(conn, [])) do
        {:ok, _} -> {:ok, %{}}
        {:error, _} = error -> error
      end
    end

    defp admin_drop_database(conn, name) do
      req = %DropDatabaseRequest{credentials: credentials(conn), name: name}

      case Client.unary(conn, :drop_database, req, rpcopts(conn, [])) do
        {:ok, _} -> {:ok, %{}}
        {:error, _} = error -> error
      end
    end

    defp admin_server_info(conn) do
      req = %GetServerInfoRequest{credentials: credentials(conn)}

      case Client.unary(conn, :get_server_info, req, rpcopts(conn, [])) do
        {:ok, info} -> {:ok, server_info_to_map(info)}
        {:error, _} = error -> error
      end
    end

    # String-keyed map matching what `Server.info` returns from the HTTP `/api/v1/server` body.
    defp server_info_to_map(info) do
      %{
        "version" => info.version,
        "edition" => info.edition,
        "httpPort" => info.http_port,
        "grpcPort" => info.grpc_port,
        "databasesCount" => info.databases_count
      }
    end

    # --- internals ---

    defp ping(conn) do
      # Ping is on the ADMIN service, which authenticates by the body `credentials` field
      # (the data service uses `x-arcade-*` metadata — verified live). So Ping carries creds.
      case Client.unary(
             conn,
             :ping,
             %PingRequest{credentials: credentials(conn)},
             rpcopts(conn, [])
           ) do
        {:ok, %{ok: ok}} -> {:ok, ok}
        {:error, _} = error -> error
      end
    end

    defp metadata(%Conn{} = conn) do
      {user, pass} = user_pass(conn)

      %{
        "x-arcade-user" => user,
        "x-arcade-password" => pass,
        "x-arcade-database" => conn.database
      }
    end

    defp credentials(%Conn{} = conn) do
      {user, pass} = user_pass(conn)
      %DatabaseCredentials{username: user, password: pass}
    end

    defp user_pass(%Conn{auth: {user, pass}}) when is_binary(user) and is_binary(pass),
      do: {user, pass}

    defp user_pass(%Conn{transport_options: opts}) do
      {to_string(Keyword.get(opts, :username, "")), to_string(Keyword.get(opts, :password, ""))}
    end

    defp normalize_language(nil), do: "sql"
    defp normalize_language(lang) when is_atom(lang), do: Atom.to_string(lang)
    defp normalize_language(lang) when is_binary(lang), do: lang

    # A read/write inside `transaction/3` carries the session's tx_id (stored in `conn.session_id`
    # by the Transaction facade) so the server runs it in the open transaction; nil (no session) →
    # the request's `transaction` field stays unset (autocommit), exactly as before.
    defp transaction_context(%Conn{session_id: sid, database: db}) when is_binary(sid),
      do: %TransactionContext{transaction_id: sid, database: db}

    defp transaction_context(%Conn{}), do: nil

    # `:isolation` maps to the TransactionIsolation enum; nil leaves the server default. Unknown is
    # rejected value-free (mirrors the HTTP transport's isolation_body — echo the allowed set, never
    # the offending value).
    defp isolation(nil), do: nil
    defp isolation(:read_uncommitted), do: :READ_UNCOMMITTED
    defp isolation(:read_committed), do: :READ_COMMITTED
    defp isolation(:repeatable_read), do: :REPEATABLE_READ
    defp isolation(:serializable), do: :SERIALIZABLE

    defp isolation(_other),
      do:
        raise(
          ArgumentError,
          "unknown isolation; allowed: [:read_uncommitted, :read_committed, :repeatable_read, :serializable]"
        )

    # --- value codec (Elixir <-> GrpcValue), VALUE-FREE (Rule 3) ---
    #
    # `safe_to_grpc_value/1` returns `{:ok, %GrpcValue{}} | :error` and NEVER raises on caller data:
    # an integer outside int64, a non-UTF-8 binary, or an unhandled struct returns `:error` (total
    # fallback) so the caller surfaces a value-free `:invalid_params`/`:invalid_record` rather than a
    # `Protobuf.EncodeError` whose message ECHOES the offending value (the recurring facade-leak class).
    # ONE encoder feeds every arm — params (execute/query_stream), batch_ingest records, and (later)
    # document-ingest/record rows — so a guard added here protects all of them.

    @int64_min -0x8000000000000000
    @int64_max 0x7FFFFFFFFFFFFFFF

    defp safe_encode_params(params) when is_map(params) do
      Enum.reduce_while(params, {:ok, %{}}, fn {k, v}, {:ok, acc} ->
        with {:ok, key} <- safe_key(k), {:ok, gv} <- safe_to_grpc_value(v) do
          {:cont, {:ok, Map.put(acc, key, gv)}}
        else
          :error -> {:halt, {:error, %Error{reason: :invalid_params}}}
        end
      end)
    end

    defp safe_encode_params(_), do: {:ok, %{}}

    # A map KEY is coerced value-free too (not just the value): a non-String.Chars key (tuple, pid,
    # map, …) would raise `Protocol.UndefinedError` echoing the key, and a non-UTF-8 binary key would
    # raise `Protobuf.EncodeError` echoing the bytes — both break the no-raise-on-caller-data invariant.
    # Allow the JSON-ish key shapes (UTF-8 binary / atom / integer); anything else → `:error`
    # (value-free). The `String.valid?` guard mirrors the value encoder — symmetric key/value redaction.
    defp safe_key(k) when is_binary(k) do
      if String.valid?(k), do: {:ok, k}, else: :error
    end

    defp safe_key(k) when is_atom(k), do: {:ok, Atom.to_string(k)}
    defp safe_key(k) when is_integer(k), do: {:ok, Integer.to_string(k)}
    defp safe_key(_), do: :error

    defp safe_to_grpc_value(v) when is_boolean(v), do: {:ok, %GrpcValue{kind: {:bool_value, v}}}

    defp safe_to_grpc_value(v) when is_integer(v) and v >= @int64_min and v <= @int64_max,
      do: {:ok, %GrpcValue{kind: {:int64_value, v}}}

    # An int outside int64 has no proto representation (unlike HTTP's JSON text). Reject value-free.
    defp safe_to_grpc_value(v) when is_integer(v), do: :error

    defp safe_to_grpc_value(v) when is_float(v), do: {:ok, %GrpcValue{kind: {:double_value, v}}}

    defp safe_to_grpc_value(v) when is_binary(v) do
      if String.valid?(v), do: {:ok, %GrpcValue{kind: {:string_value, v}}}, else: :error
    end

    defp safe_to_grpc_value(nil), do: {:ok, %GrpcValue{}}

    # Temporal structs bind as ISO-8601 strings (matching the HTTP transport's Jason encoding);
    # handle them BEFORE the generic map clause so they don't serialize `__struct__` as a map.
    defp safe_to_grpc_value(%Date{} = d),
      do: {:ok, %GrpcValue{kind: {:string_value, Date.to_iso8601(d)}}}

    defp safe_to_grpc_value(%DateTime{} = d),
      do: {:ok, %GrpcValue{kind: {:string_value, DateTime.to_iso8601(d)}}}

    defp safe_to_grpc_value(%NaiveDateTime{} = d),
      do: {:ok, %GrpcValue{kind: {:string_value, NaiveDateTime.to_iso8601(d)}}}

    defp safe_to_grpc_value(v) when is_list(v) do
      case safe_reduce(v, &safe_to_grpc_value/1) do
        {:ok, vals} -> {:ok, %GrpcValue{kind: {:list_value, %GrpcList{values: vals}}}}
        :error -> :error
      end
    end

    defp safe_to_grpc_value(v) when is_map(v) and not is_struct(v) do
      case safe_map_entries(v) do
        {:ok, entries} -> {:ok, %GrpcValue{kind: {:map_value, %GrpcMap{entries: entries}}}}
        :error -> :error
      end
    end

    # Total fallback: any unhandled struct/term → value-free error (never a `__struct__`-bearing map
    # nor a raise that echoes the value).
    defp safe_to_grpc_value(_), do: :error

    defp safe_reduce(list, fun) do
      list
      |> Enum.reduce_while({:ok, []}, fn v, {:ok, acc} ->
        case fun.(v) do
          {:ok, gv} -> {:cont, {:ok, [gv | acc]}}
          :error -> {:halt, :error}
        end
      end)
      |> case do
        {:ok, acc} -> {:ok, Enum.reverse(acc)}
        :error -> :error
      end
    end

    defp safe_map_entries(map) do
      Enum.reduce_while(map, {:ok, %{}}, fn {k, v}, {:ok, acc} ->
        with {:ok, key} <- safe_key(k), {:ok, gv} <- safe_to_grpc_value(v) do
          {:cont, {:ok, Map.put(acc, key, gv)}}
        else
          :error -> {:halt, :error}
        end
      end)
    end

    defp decode_record(%{properties: props} = rec) do
      decoded = Map.new(props, fn {k, gv} -> {k, from_grpc_value(gv)} end)

      case single_element(decoded, rec.rid) do
        {:ok, element} ->
          element

        :error ->
          decoded
          |> put_identity("@rid", rec.rid)
          |> put_identity("@type", rec.type)
      end
    end

    # Total fallback: a server that returns `found: true` with an unset `record` (proto3 → nil), or any
    # other unexpected shape, decodes to an empty map rather than a FunctionClauseError (value-free).
    defp decode_record(_), do: %{}

    # A Cypher row that returns exactly one element (`RETURN n`) carries the element under its
    # alias and as the row's own record, beside the `@` metadata the server copies to the row.
    # HTTP returns the element itself, so do the same: the row's RID identifies the single
    # aliased document. An embedded document never carries the owning record's RID, so SQL
    # element rows keep their properties.
    defp single_element(decoded, rid) when rid not in [nil, ""] do
      case Enum.reject(decoded, fn {key, _} -> String.starts_with?(key, "@") end) do
        [{_alias, %{"@rid" => ^rid} = element}] -> {:ok, Map.delete(element, "@props")}
        _ -> :error
      end
    end

    defp single_element(_decoded, _rid), do: :error

    defp put_identity(map, _key, v) when v in [nil, ""], do: map
    defp put_identity(map, key, v), do: Map.put(map, key, v)

    # ArcadeDB encodes a projected document as its HTTP JSON serialization by default. Decode it
    # the way the HTTP transport decodes a response body, so both transports return the same row.
    defp from_grpc_value(%GrpcValue{logical_type: "json", kind: {:bytes_value, json}}) do
      case Jason.decode(json) do
        {:ok, value} -> value
        {:error, _} -> json
      end
    end

    defp from_grpc_value(%GrpcValue{kind: kind}), do: from_kind(kind)
    defp from_grpc_value(_), do: nil

    defp from_kind({:bool_value, v}), do: v
    defp from_kind({:int32_value, v}), do: v
    defp from_kind({:int64_value, v}), do: v
    defp from_kind({:float_value, v}), do: v
    defp from_kind({:double_value, v}), do: v
    defp from_kind({:string_value, v}), do: v
    defp from_kind({:bytes_value, v}), do: v
    defp from_kind({:list_value, %GrpcList{values: vs}}), do: Enum.map(vs, &from_grpc_value/1)

    defp from_kind({:map_value, %GrpcMap{entries: es}}),
      do: Map.new(es, fn {k, gv} -> {k, from_grpc_value(gv)} end)

    defp from_kind({:link_value, link}), do: link.rid

    # A DATETIME column arrives as a google.protobuf.Timestamp (seconds + nanos) → decode to a
    # DateTime rather than dropping it to nil (the silent-data-loss class). Seconds are bounded
    # to the DateTime range so a pathological/hostile value cannot raise `ArgumentError` (which
    # ECHOES the number — Rule 3) and crash the whole row decode.
    @datetime_unix_min -62_167_219_200
    @datetime_unix_max 253_402_300_799

    defp from_kind({:timestamp_value, %{seconds: s, nanos: n}})
         when is_integer(s) and is_integer(n) and s >= @datetime_unix_min and
                s <= @datetime_unix_max do
      case DateTime.from_unix(s * 1_000_000_000 + n, :nanosecond) do
        {:ok, dt} -> dt
        {:error, _} -> nil
      end
    end

    defp from_kind({:timestamp_value, _}), do: nil

    defp from_kind({:decimal_value, decimal}), do: decode_decimal(decimal)

    # An embedded document → a nested plain map (same shape a map_value decodes to).
    defp from_kind({:embedded_value, %{fields: f}}),
      do: Map.new(f, fn {k, gv} -> {k, from_grpc_value(gv)} end)

    defp from_kind(nil), do: nil
    # Any genuinely unknown/unset kind → nil (an absent oneof, not a droppable value).
    defp from_kind(_), do: nil

    # Nonempty unscaled_bytes takes precedence over the scalar. The wire uses signed,
    # big-endian two's complement, including any leading sign byte.
    defp decode_decimal(%{unscaled_bytes: bytes, unscaled: scalar, scale: scale}) do
      size = bit_size(bytes)

      coefficient =
        case bytes do
          <<>> -> scalar
          <<value::signed-size(^size)>> -> value
        end

      sign = if coefficient < 0, do: -1, else: 1
      Decimal.new(sign, abs(coefficient), -scale)
    end

    # --- error mapping (value-free: an atom reason, never the wire message) ---
  end
end
