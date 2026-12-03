# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic do
  @moduledoc """
  Runs queries, writes, and transactions against ArcadeDB from Elixir.
  HTTP is the default transport. Bolt and gRPC are optional.

  Bind dynamic values with Cypher's `$name` or SQL's `:name`. Choose the
  dialect with `:language`. The calling application owns policy and data
  classification.
  """

  alias Arcadic.{Conn, Error, Opts, Result, Telemetry, Transaction}
  alias Arcadic.Migrator.Lease
  alias Arcadic.Transport.HTTP

  @language_allowlist ~w(cypher sql sqlscript gremlin graphql mongo)
  @command_opts ~w(language limit serializer timeout request_timeout retries auto_commit)a
  @query_opts ~w(language limit serializer timeout request_timeout)a
  @query_events_opts ~w(language limit timeout request_timeout max_buffer_bytes request_id)a
  @query_stream_opts ~w(chunk_size timeout request_timeout language order_key max_buffer_bytes)a
  # explain/profile take only :language + :timeout. retries is EXCLUDED — PROFILE executes, so a
  # retry double-runs the write; limit/serializer are meaningless for a plan.
  @explain_opts ~w(language timeout)a
  @profile_opts ~w(language timeout)a

  @doc "Build a connection handle. See `Arcadic.Conn.new/3`."
  @spec connect(String.t(), String.t(), keyword()) :: Conn.t()
  defdelegate connect(base_url, database, opts \\ []), to: Conn, as: :new

  @doc "Derive a same-pool handle on another database. See `Arcadic.Conn.with_database/2`."
  @spec with_database(Conn.t(), String.t()) :: Conn.t()
  defdelegate with_database(conn, database), to: Conn

  def query(conn, statement, params \\ %{}, opts \\ [])

  def query(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc """
  Runs a read statement and returns rows, a graph, or a structured error.

  Options: `:language` (default `"cypher"`), `:limit`, `:serializer`,
  `:timeout`, and `:request_timeout`. The HTTP read endpoint rejects
  non-idempotent statements. HTTP with `serializer: "graph"` returns
  `%{vertices: vertices, edges: edges}`.
  """
  @spec query(Conn.t(), String.t(), map(), keyword()) ::
          {:ok, Result.t()} | {:error, Exception.t()}
  def query(%Conn{} = conn, statement, params, opts) do
    run(conn, :read, statement, params, validate_opts!(opts, @query_opts))
  end

  def query!(conn, statement, params \\ %{}, opts \\ [])

  def query!(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Run a read statement, returning the result or raising."
  @spec query!(Conn.t(), String.t(), map(), keyword()) :: Result.t()
  def query!(%Conn{} = conn, statement, params, opts),
    do: bang(query(conn, statement, params, opts))

  @doc """
  Runs a write statement and returns rows, a graph, or a structured error.

  Options: `:language`, `:limit`, `:serializer`, `:timeout`,
  `:request_timeout`, `:auto_commit`, and `:retries`. HTTP passes
  `:auto_commit` through to ArcadeDB's `autoCommit` request field and returns
  `%{vertices: vertices, edges: edges}` for `serializer: "graph"`.

  For an HTTP autocommit write, `:retries` asks the server to repeat
  the statement after a concurrent modification. Session writes report
  conflicts at commit. See [Transactions and retries](reliability.html)
  for replay boundaries and transaction retries.
  """
  @spec command(Conn.t(), String.t(), map(), keyword()) ::
          {:ok, Result.t()} | {:error, Exception.t()}
  def command(conn, statement, params \\ %{}, opts \\ [])

  def command(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def command(%Conn{} = conn, statement, params, opts) do
    run(conn, :write, statement, params, validate_opts!(opts, @command_opts))
  end

  def command!(conn, statement, params \\ %{}, opts \\ [])

  def command!(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Run a write statement, returning the result or raising."
  @spec command!(Conn.t(), String.t(), map(), keyword()) :: Result.t()
  def command!(%Conn{} = conn, statement, params, opts),
    do: bang(command(conn, statement, params, opts))

  def command_async(conn, statement, params \\ %{}, opts \\ [])

  def command_async(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc """
  Submits an asynchronous HTTP write. Returns `:ok` when the server
  accepts it with HTTP 202. Use `command/4` when you need the write result.
  Accepts the same options as `command/4`. On a migration connection, use
  `command/4` to wait for the result.
  """
  @spec command_async(Conn.t(), String.t(), map(), keyword()) :: :ok | {:error, Exception.t()}
  def command_async(%Conn{migration_lease: lease}, _statement, _params, _opts)
      when not is_nil(lease),
      do: migration_request_not_supported()

  def command_async(%Conn{} = conn, statement, params, opts) do
    opts = validate_opts!(opts, @command_opts)
    validate_statement!(statement)
    validate_params!(params)
    language = opts[:language] || "cypher"
    request = %{statement: statement, params: params, language: language}

    Telemetry.span(:command, %{language: language, mode: :write, async?: true}, fn ->
      result = run_async(conn, request, opts)
      {result, %{reason: async_reason(result)}}
    end)
  end

  @doc """
  Like `query/4` but returns `{:ok, result, conn'}` where `conn'` carries the updated
  read-your-writes bookmark (`X-ArcadeDB-Commit-Index`), monotonically advanced. Thread
  `conn'` into the next call to observe your own writes. HTTP-only (`:not_supported`
  otherwise). On a single-server the index is absent → the bookmark is unchanged.

  **The conn must be built with `consistency: :read_your_writes`** (via
  `connect(consistency: :read_your_writes)` or `Arcadic.Conn.with_consistency/2`) for the
  bookmark to be SENT: the `X-ArcadeDB-Read-After` request header rides only a
  `:read_your_writes` conn. On the default `:eventual` conn the bookmark is still captured
  into `conn'`, but it is never sent, so a lagging replica can serve a stale read and the
  read-your-writes guarantee does NOT hold — set the level, or bookmarking is inert.

  Bookmarked calls target the primary host and do NOT participate in multi-host failover
  (the bookmark is host-relative); point `base_url` at a load balancer, or use the
  non-bookmarked `query/4`/`command/4` for availability failover.
  """
  @spec query_bookmarked(Conn.t(), String.t(), map(), keyword()) ::
          {:ok, Result.t(), Conn.t()} | {:error, Exception.t()}
  def query_bookmarked(conn, statement, params \\ %{}, opts \\ [])

  def query_bookmarked(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def query_bookmarked(%Conn{} = conn, statement, params, opts) do
    run_bookmarked(conn, :read, statement, params, validate_opts!(opts, @query_opts))
  end

  def query_bookmarked!(conn, statement, params \\ %{}, opts \\ [])

  def query_bookmarked!(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Like `query_bookmarked/4` but returns `{result, conn'}` or raises."
  @spec query_bookmarked!(Conn.t(), String.t(), map(), keyword()) :: {Result.t(), Conn.t()}
  def query_bookmarked!(%Conn{} = conn, statement, params, opts),
    do: bang_bookmarked(query_bookmarked(conn, statement, params, opts))

  @doc """
  Like `command/4` but returns `{:ok, result, conn'}` with the updated read-your-writes
  bookmark. See `query_bookmarked/4`.
  """
  @spec command_bookmarked(Conn.t(), String.t(), map(), keyword()) ::
          {:ok, Result.t(), Conn.t()} | {:error, Exception.t()}
  def command_bookmarked(conn, statement, params \\ %{}, opts \\ [])

  def command_bookmarked(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def command_bookmarked(%Conn{} = conn, statement, params, opts) do
    run_bookmarked(conn, :write, statement, params, validate_opts!(opts, @command_opts))
  end

  def command_bookmarked!(conn, statement, params \\ %{}, opts \\ [])

  def command_bookmarked!(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Like `command_bookmarked/4` but returns `{result, conn'}` or raises."
  @spec command_bookmarked!(Conn.t(), String.t(), map(), keyword()) :: {Result.t(), Conn.t()}
  def command_bookmarked!(%Conn{} = conn, statement, params, opts),
    do: bang_bookmarked(command_bookmarked(conn, statement, params, opts))

  def explain(conn, statement, params \\ %{}, opts \\ [])

  def explain(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc """
  Return the execution plan for a statement WITHOUT running it: prepends `EXPLAIN `
  and returns `{:ok, %{plan: <human string>, plan_tree: <raw, transport-defined map>,
  rows: []}}`.

  EXPLAIN is plan-only and side-effect-free (portable across read/write statements);
  its telemetry span is read-labeled (`mode: :read`). Takes only `:language` (default `"cypher"`) and
  `:timeout`; `:retries`/`:limit`/`:serializer` are rejected value-free (a plan is
  not a paged, retried, or serialized row set). Returns
  `{:error, %Arcadic.Error{reason: :not_supported}}` when the active transport does
  not implement `explain/3`.
  """
  @spec explain(Conn.t(), String.t(), map(), keyword()) :: {:ok, map()} | {:error, Exception.t()}
  def explain(%Conn{} = conn, statement, params, opts) do
    validate_statement!(statement)
    run_explain(conn, :read, "EXPLAIN " <> statement, params, validate_opts!(opts, @explain_opts))
  end

  def explain!(conn, statement, params \\ %{}, opts \\ [])

  def explain!(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Like `explain/4` but returns the plan map or raises."
  @spec explain!(Conn.t(), String.t(), map(), keyword()) :: map()
  def explain!(%Conn{} = conn, statement, params, opts),
    do: bang_plan(explain(conn, statement, params, opts))

  def profile(conn, statement, params \\ %{}, opts \\ [])

  def profile(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc """
  Profile a statement by EXECUTING it, returning its plan annotated with real runtime
  metrics: prepends `PROFILE ` and returns `{:ok, %{plan: <human string>,
  plan_tree: <raw, transport-defined map>, rows: <executed rows>}}`.

  **PROFILE runs the statement** — a write mutates — so it routes the write path and
  its telemetry span carries `in_transaction?` (like `command/4`). Takes only
  `:language` (default `"cypher"`) and `:timeout`; `:retries` is EXCLUDED (a retry
  would double-run the write) and `:limit`/`:serializer` are meaningless for a plan —
  all rejected value-free. Returns `{:error, %Arcadic.Error{reason: :not_supported}}`
  when the active transport does not implement `explain/3`.
  """
  @spec profile(Conn.t(), String.t(), map(), keyword()) :: {:ok, map()} | {:error, Exception.t()}
  def profile(%Conn{} = conn, statement, params, opts) do
    validate_statement!(statement)

    run_explain(
      conn,
      :write,
      "PROFILE " <> statement,
      params,
      validate_opts!(opts, @profile_opts)
    )
  end

  def profile!(conn, statement, params \\ %{}, opts \\ [])

  def profile!(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Like `profile/4` but returns the plan map or raises."
  @spec profile!(Conn.t(), String.t(), map(), keyword()) :: map()
  def profile!(%Conn{} = conn, statement, params, opts),
    do: bang_plan(profile(conn, statement, params, opts))

  @doc """
  Lazily stream a large read result as raw row maps. Returns `{:ok, Stream.t()}` or
  `{:error, Arcadic.Error.t()}` if the statement/opts don't fit the active
  transport's streaming contract.

  `:chunk_size` (rows per round-trip, default 1000) must be a positive integer, else a
  value-free `ArgumentError`.

  **HTTP** (the default transport): pages the statement itself behind the scenes via an
  arcadic-owned paging suffix — an O(n) `@rid` keyset for WHERE-less SQL, offset otherwise
  (see "The streamable statement class" below). `@rid`/`id(<identifier>)` is a total ORDER,
  so a page is stably ordered, but each page is an independent stateless request — it is NOT
  a consistent snapshot, so a concurrent write can change which rows a later page sees (the
  offset path can skip an already-emitted row on a concurrent delete; the keyset path avoids
  that offset-shift but is still not a snapshot); use a Bolt in-tx cursor when you need
  snapshot consistency. A statement carrying its own `ORDER BY`/`SKIP`/`LIMIT`,
  a comment (`--`/`/*` for SQL, `//` for Cypher, which would neutralize the appended
  suffix), or a param named `__arcadic_skip`/`__arcadic_limit` (reserved), is rejected
  value-free (`reason: :not_supported`). `:timeout` bounds each page POST (default
  `:infinity` — a stream is long-running, so it does NOT inherit the conn's per-call
  timeout; set `:timeout` to bound a stalled server). Refuses inside a transaction
  (`reason: :not_supported`) — HTTP has no cursor to scope to a session.

  ## The streamable statement class (HTTP)

  A streamable HTTP statement carries NO `ORDER BY` / `SKIP` / `LIMIT` / comment anywhere (arcadic
  appends its own paging suffix; a caller clause or a `--`/`/*`/`//` comment would collide with or
  neutralize it, so each is rejected value-free). Roughly a bare `SELECT … FROM …` (SQL) or
  `MATCH … RETURN …` (Cypher).

  **SQL** pages by an arcadic-owned `@rid` keyset for a WHERE-less statement — `WHERE @rid > <cursor>
  ORDER BY @rid LIMIT` — which is O(n) and free of the offset-shift skip a concurrent delete causes on
  the offset path (though still not a snapshot); a statement with its own `WHERE` falls back to
  `ORDER BY @rid SKIP/LIMIT` offset (O(n²), arcadic cannot inject a keyset predicate without parsing).
  Because `@rid` is arcadic's SQL paging column, a streamed SQL statement must not alias an output
  column to `@rid` (a rebind would silently mis-page) — rejected value-free. **Cypher** requires
  `:order_key` (e.g. `order_key: "id(v)"`), restricted
  to `id(<identifier>)` — the only total, unique order — and pages by offset with Cypher `$name`
  placeholders; documents are Cypher-unmatchable, so stream them as SQL. HTTP streaming is stateless
  offset/keyset, not a consistent snapshot: for O(n) snapshot-consistent in-transaction Cypher
  streaming use the **Bolt** cursor (`transport: Arcadic.Transport.Bolt` inside `transaction/3`).

  **Bolt**: opens a dedicated connection for the stream's lifetime and pulls
  `:chunk_size` rows per round-trip (default 1000). Inside `transaction/3`, streams
  over the transaction's own connection instead (so it sees the transaction's own
  uncommitted writes), guarded so an `execute` on that conn cannot interleave an
  open cursor on the shared socket. **The in-transaction stream is lazy and bound to the
  transaction's connection — you MUST consume it (e.g. `Enum.to_list/1`) INSIDE the
  `transaction/3` body; enumerating the returned stream after `transaction/3` has returned
  fails (the connection is no longer checked out).** `:timeout` bounds each RUN and PULL
  receive (default `:infinity`; set it to bound a stalled server) — a breach raises
  `%Arcadic.TransportError{reason: :timeout}`. Any protocol error mid-stream RAISES
  a typed error; the connection is always torn down on completion, early halt, or
  error.

  **gRPC** opens a server cursor on the first pull. It passes the transaction
  ID when given a session-scoped connection. Finish consuming that stream
  before the transaction ends. A halt cancels the cursor on a pooled channel.

  On a migration connection, use an eager query.
  """
  @spec query_stream(Conn.t(), String.t(), map(), keyword()) ::
          {:ok, Enumerable.t()} | {:error, Error.t()}
  def query_stream(conn, statement, params \\ %{}, opts \\ [])

  def query_stream(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def query_stream(%Conn{migration_lease: lease}, _statement, _params, _opts)
      when not is_nil(lease),
      do: migration_request_not_supported()

  def query_stream(%Conn{} = conn, statement, params, opts) do
    opts = validate_opts!(opts, @query_stream_opts)
    validate_chunk_size!(opts[:chunk_size])
    validate_params!(params)

    if Code.ensure_loaded?(conn.transport) and
         function_exported?(conn.transport, :query_stream, 3) do
      request = %{statement: statement, params: params, language: opts[:language] || "cypher"}
      conn.transport.query_stream(conn, request, opts)
    else
      {:error, %Error{reason: :not_supported, message: "transport does not support streaming"}}
    end
  end

  @doc """
  Streams one read from ArcadeDB's native HTTP NDJSON endpoint.

  The enumerable opens the request on its first pull. It yields `{:row, row}`
  for each result and finishes with one `{:done, stats}` or `{:error, error}`.
  Success stats contain the server's `:limit`, `:returned`, and `:truncated`.
  Early halt closes the reader. Rows already delivered remain available if a
  later error ends the stream.

  Options are `:language` (default `"cypher"`), `:limit` (the server's response
  limit), `:timeout` (receive silence in ms, Conn setting or 15 seconds),
  `:request_timeout` (total time in ms, Conn setting or 60 seconds),
  `:max_buffer_bytes` (16 MiB by default), and `:request_id`. A supplied request
  ID must be a 1 to 128 byte ASCII token. The reader checks the response echo.
  The ID is for correlation.

  Only the default HTTP adapter is supported. For transaction reads, consume
  the enumerable in the owning `transaction/3` callback before it returns.
  See the [streaming guide](stream-results.html).
  """
  @spec query_events(Conn.t(), String.t(), map(), keyword()) ::
          {:ok, Enumerable.t()} | {:error, Exception.t()}
  def query_events(conn, statement, params \\ %{}, opts \\ [])

  def query_events(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def query_events(%Conn{migration_lease: lease}, _statement, _params, _opts)
      when not is_nil(lease),
      do: migration_request_not_supported()

  def query_events(%Conn{transport: HTTP} = conn, statement, params, opts) do
    opts = validate_opts!(opts, @query_events_opts)
    validate_statement!(statement)
    validate_params!(params)

    request = %{statement: statement, params: params, language: opts[:language] || "cypher"}
    HTTP.query_events(conn, request, opts)
  end

  def query_events(%Conn{}, _statement, _params, _opts),
    do: {:error, %Error{reason: :not_supported, message: "query events require HTTP"}}

  @doc "Run a function within a session transaction. See `Arcadic.Transaction.transaction/3`."
  @spec transaction(Conn.t(), (Conn.t() -> result), keyword()) :: {:ok, result} | {:error, term()}
        when result: var
  defdelegate transaction(conn, fun, opts \\ []), to: Transaction

  @doc "Roll back the current transaction with a reason. See `Arcadic.Transaction.rollback/2`."
  @spec rollback(Conn.t(), term()) :: no_return()
  defdelegate rollback(tx, reason), to: Transaction

  # ── internals ──────────────────────────────────────────────────────────────

  defp run(conn, mode, statement, params, opts) do
    validate_statement!(statement)
    validate_params!(params)
    language = opts[:language] || "cypher"
    request = %{statement: statement, params: params, language: language}
    op = if(mode == :read, do: :query, else: :command)

    Telemetry.span(op, start_meta(mode, language, conn), fn ->
      result =
        with :ok <- Lease.check(conn), do: conn.transport.execute(conn, mode, request, opts)

      case result do
        {:ok, result} = ok ->
          {ok, %{http_status: 200, reason: :ok, row_count: result_count(result)}}

        {:error, err} = error ->
          {error, %{reason: reason_of(err)}}
      end
    end)
  end

  defp result_count(%{vertices: vertices, edges: edges}), do: length(vertices) + length(edges)
  defp result_count(rows), do: length(rows)

  # Bookmarked read/write: dispatch the optional execute_with_index/4 callback (guarded by
  # function_exported?, like run_explain/5) — a transport without it gets a typed
  # `:not_supported`, never an UndefinedFunctionError. The span dispatch is extracted to
  # dispatch_bookmarked/5 so neither the guard nor the span nests too deep (credo max-depth 2).
  defp run_bookmarked(conn, mode, statement, params, opts) do
    validate_statement!(statement)
    validate_params!(params)

    if Code.ensure_loaded?(conn.transport) and
         function_exported?(conn.transport, :execute_with_index, 4) do
      dispatch_bookmarked(conn, mode, statement, params, opts)
    else
      {:error,
       %Error{
         reason: :not_supported,
         message: "transport does not support bookmarked reads/writes"
       }}
    end
  end

  # Runs the execute_with_index/4 span (mirroring run/5), monotonically advancing the bookmark and
  # returning {:ok, rows, conn'}; op-label and start_meta match query/command per spec §10.
  defp dispatch_bookmarked(conn, mode, statement, params, opts) do
    language = opts[:language] || "cypher"
    request = %{statement: statement, params: params, language: language}
    op = if(mode == :read, do: :query, else: :command)

    Telemetry.span(op, start_meta(mode, language, conn), fn ->
      result =
        with :ok <- Lease.check(conn),
             do: conn.transport.execute_with_index(conn, mode, request, opts)

      case result do
        {:ok, result, index} ->
          conn2 = %{conn | read_after: advance_bookmark(conn.read_after, index)}

          {{:ok, result, conn2},
           %{http_status: 200, reason: :ok, row_count: result_count(result)}}

        {:error, err} = error ->
          {error, %{reason: reason_of(err)}}
      end
    end)
  end

  # Nil-safe MONOTONE bookmark combine. A plain max(old, new) is a trap: Elixir term ordering
  # sorts an atom (nil) ABOVE any integer, so max(100, nil) == nil would REGRESS the bookmark and
  # silently break read-your-writes. Special-case nil BEFORE max.
  defp advance_bookmark(old, nil), do: old
  defp advance_bookmark(nil, new), do: new
  defp advance_bookmark(old, new) when is_integer(old) and is_integer(new), do: max(old, new)

  defp bang_bookmarked({:ok, rows, conn}), do: {rows, conn}
  defp bang_bookmarked({:error, error}), do: raise(error)

  # Command spans carry `in_transaction?` (spec §10 telemetry table); query spans do not.
  defp start_meta(:write, language, conn),
    do: %{language: language, mode: :write, in_transaction?: not is_nil(conn.session_id)}

  defp start_meta(mode, language, _conn), do: %{language: language, mode: mode}

  defp reason_of(%{reason: reason}), do: reason
  defp reason_of(_), do: :error

  # explain/profile dispatch to the OPTIONAL transport `explain/3` callback (guarded by
  # function_exported?, like query_stream/4) — a transport without it gets a typed
  # `:not_supported`, never an UndefinedFunctionError. The span dispatch is extracted to
  # dispatch_explain/5 so neither the guard nor the span nests too deep (credo max-depth 2).
  defp run_explain(conn, mode, statement, params, opts) do
    validate_params!(params)

    if Code.ensure_loaded?(conn.transport) and function_exported?(conn.transport, :explain, 3) do
      dispatch_explain(conn, mode, statement, params, opts)
    else
      {:error,
       %Error{
         reason: :not_supported,
         message: "transport does not support explain/profile"
       }}
    end
  end

  # The `:explain` span mirrors run/5: start_meta from explain_meta/3, stop_meta carries
  # reason + row_count of the executed rows (0 for EXPLAIN's plan-only result).
  defp dispatch_explain(conn, mode, statement, params, opts) do
    language = opts[:language] || "cypher"
    request = %{statement: statement, params: params, language: language}

    Telemetry.span(:explain, explain_meta(mode, language, conn), fn ->
      result = with :ok <- Lease.check(conn), do: conn.transport.explain(conn, request, opts)

      case result do
        {:ok, plan} = ok -> {ok, %{http_status: 200, reason: :ok, row_count: length(plan.rows)}}
        {:error, err} = error -> {error, %{reason: reason_of(err)}}
      end
    end)
  end

  # EXPLAIN is plan-only → read span; PROFILE executes → write span carrying `in_transaction?`
  # (spec §10 telemetry table), mirroring start_meta/3 for command/4.
  defp explain_meta(:read, language, _conn), do: %{language: language, mode: :read}

  defp explain_meta(:write, language, conn),
    do: %{language: language, mode: :write, in_transaction?: not is_nil(conn.session_id)}

  defp bang_plan({:ok, plan}), do: plan
  defp bang_plan({:error, error}), do: raise(error)

  # Async is an OPTIONAL transport capability — a transport without execute_async/3
  # (Bolt, a minimal mock) gets a typed error, never an UndefinedFunctionError.
  defp run_async(conn, request, opts) do
    if Code.ensure_loaded?(conn.transport) and
         function_exported?(conn.transport, :execute_async, 3) do
      conn.transport.execute_async(conn, request, opts)
    else
      {:error, %Error{reason: :not_supported, message: "transport does not support async writes"}}
    end
  end

  defp migration_request_not_supported do
    {:error,
     %Error{
       reason: :not_supported,
       message: "a migration connection requires synchronous statements with eager results"
     }}
  end

  defp async_reason(:ok), do: :ok
  defp async_reason({:error, err}), do: reason_of(err)

  defp bang({:ok, rows}), do: rows
  defp bang({:error, error}), do: raise(error)

  # Key-shape + allowlist guard is delegated to the shared value-free `Arcadic.Opts.validate_keys!/2`
  # (which guards with `Keyword.keyword?/1` BEFORE `Keyword.keys/1` — an improper-list opts would
  # otherwise leak the offending entry through the raised message, AGENTS.md Rule 3). This module
  # layers its two extra concerns on top: validate the `:language` VALUE, and return `opts` for
  # inline threading.
  defp validate_opts!(opts, allowed) do
    Opts.validate_keys!(opts, allowed)
    if language = opts[:language], do: validate_language!(language)
    opts
  end

  # A non-positive chunk_size is a caller error, not a valid stream: on HTTP a `LIMIT 0` yields a
  # silently empty stream and a `LIMIT -1` (returns ALL rows, so `length < chunk` is never true)
  # walks the offset backwards forever re-emitting the whole result set; on Bolt a bad `PULL {n}`
  # is equally wrong. Reject value-free at the facade so both transports are normalized. `nil`
  # defers to each transport's default (1000).
  defp validate_chunk_size!(nil), do: :ok
  defp validate_chunk_size!(n) when is_integer(n) and n > 0, do: :ok

  defp validate_chunk_size!(_),
    do: raise(ArgumentError, "chunk_size must be a positive integer")

  # `params` must be a map before it reaches the transport — downstream `Map.has_key?/2` (the reserved
  # paging guard) and `map_size/1` (`build_body`) raise a `BadMapError` that echoes the whole value, so
  # a caller passing a keyword list (a natural mistake — `opts` IS a keyword list) would leak its values
  # into the message (Rule 3). Reject value-free at the facade instead. `nil` is not a valid params.
  defp validate_params!(params) when is_map(params), do: :ok
  defp validate_params!(_), do: raise(ArgumentError, "params must be a map")

  # `statement` must be a binary BEFORE it reaches the wire: a non-binary term either raises
  # mid-encode (an atom keyword list) or silently stringifies (a bare atom) — and the raise path
  # echoes the whole term into the message (the Rule-3 leak class validate_params!/1 guards for
  # params). Reject value-free at the facade on EVERY statement-taking entry point.
  defp validate_statement!(statement) when is_binary(statement), do: :ok
  defp validate_statement!(_), do: raise(ArgumentError, "statement must be a string")

  defp validate_language!(language) when language in @language_allowlist, do: :ok

  defp validate_language!(language),
    do:
      raise(
        ArgumentError,
        "unknown language #{inspect(language)}; allowed: #{inspect(@language_allowlist)}"
      )
end
