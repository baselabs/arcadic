# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Transport.HTTP do
  @moduledoc """
  Runs Arcadic operations over ArcadeDB's HTTP API.

  Buffered operations use Req and Finch. Native NDJSON reads use a dedicated
  Mint connection. See `Arcadic.query_events/4`.

  Reads use `POST /api/v1/query/<db>` and writes use
  `POST /api/v1/command/<db>`. Both send the statement's `language`,
  `command`, and `params`. ArcadeDB rejects non-idempotent reads.
  The client returns rows from the `result` key. See `Arcadic.Result`
  for normalization.

  Session transactions use `POST /api/v1/begin/<db>`. By default the
  request has no body. An explicit body must include `isolationLevel`.
  The begin response supplies the `arcadedb-session-id` header. The
  transport sends it on statements and on commit or rollback.

  `GET /api/v1/ready` returning 204 indicates readiness. The transport
  rejects redirects as `:http_redirect` and disables Req retries.
  ArcadeDB handles statement retries through the `:retries` option.
  """

  alias Arcadic.{Conn, Error, Result, Telemetry, Transaction, Transport, TransportError}
  alias Arcadic.Migrator.Lease
  alias Req.{Request, Response}

  @behaviour Transport

  require Logger

  def execute(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  # Writes may have been applied before a post-send close (ambiguous), so a WRITE fails over only
  # on PRE-SEND connect-phase errors; a READ is idempotent → fails over on any connection error.
  # A :not_leader response body is a rejection (nothing applied) → fails over for both modes.
  @presend_reasons [:econnrefused, :nxdomain]

  @impl true
  def execute(%Conn{} = conn, mode, request, opts) when mode in [:read, :write] do
    path = "/api/v1/#{endpoint(mode)}/#{conn.database}"
    body = build_body(request, opts)
    execute_hosts(conn, [conn.base_url | conn.hosts], path, body, opts, mode, 0)
  end

  # Last host: return whatever it yields (no more failover targets).
  defp execute_hosts(conn, [url], path, body, opts, _mode, _idx) do
    %{conn | base_url: url} |> post(path, body, opts) |> handle_result()
  end

  defp execute_hosts(conn, [url | rest], path, body, opts, mode, idx) do
    result = %{conn | base_url: url} |> post(path, body, opts) |> handle_result()

    if failover?(result, mode) do
      # Value-free (D18): log the host INDEX, never the URL (base_url may carry userinfo) or a value.
      Logger.warning("arcadic: host index #{idx} unavailable - failing over to the next host")

      with :ok <- Lease.check(conn) do
        execute_hosts(conn, rest, path, body, opts, mode, idx + 1)
      end
    else
      result
    end
  end

  defp failover?({:error, %TransportError{reason: reason}}, :read) when is_atom(reason), do: true

  defp failover?({:error, %TransportError{reason: reason}}, :write),
    do: reason in @presend_reasons

  # A rejected-by-non-leader write/read is safe to re-send to another host (nothing applied).
  defp failover?({:error, %Error{reason: :not_leader}}, _mode), do: true
  defp failover?(_result, _mode), do: false

  @impl true
  @spec execute_with_index(Conn.t(), :read | :write, Transport.request(), keyword()) ::
          {:ok, Result.t(), integer() | nil} | {:error, Error.t() | TransportError.t()}
  def execute_with_index(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def execute_with_index(%Conn{} = conn, mode, request, opts) when mode in [:read, :write] do
    path = "/api/v1/#{endpoint(mode)}/#{conn.database}"
    body = build_body(request, opts)

    case post(conn, path, body, opts) do
      {:ok, %Response{} = resp} = ok ->
        case handle_result(ok) do
          {:ok, rows} -> {:ok, rows, commit_index(resp)}
          {:error, _} = err -> err
        end

      {:error, _} = err ->
        handle_result(err)
    end
  end

  # The HA commit-index bookmark rides the X-ArcadeDB-Commit-Index response header; absent on a
  # single (non-HA) server. Parse value-free (Integer.parse, never String.to_integer which would
  # echo a malformed value into a raise — Rule 3).
  defp commit_index(%Response{} = resp) do
    case Response.get_header(resp, "x-arcadedb-commit-index") do
      [raw | _] ->
        case Integer.parse(raw) do
          {n, _} -> n
          :error -> nil
        end

      _ ->
        nil
    end
  end

  @impl true
  @spec explain(Conn.t(), Transport.request(), keyword()) :: Transport.plan_result()
  def explain(conn, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def explain(%Conn{} = conn, request, opts) do
    conn
    |> post("/api/v1/command/#{conn.database}", build_body(request, opts), opts)
    |> handle_plan_result()
  end

  defp endpoint(:read), do: "query"
  defp endpoint(:write), do: "command"

  @paging_clause_re ~r/\b(order\s+by|skip|limit)\b/i
  # SQL comment tokens; a trailing `--` or `/*` would comment OUT arcadic's appended paging suffix so
  # the page runs unpaged (full result, HTTP 200) and `length(rows) < chunk` never trips — a silent,
  # non-terminating stream. Cypher additionally has `//` (line comment) with the same hazard (probed).
  @sql_comment_re ~r/(--|\/\*)/
  @cypher_comment_re ~r/(--|\/\*|\/\/)/

  defp comment_re("cypher"), do: @cypher_comment_re
  defp comment_re(_), do: @sql_comment_re

  # A Cypher :order_key is a caller-supplied ORDER expression interpolated into the paging suffix.
  # It is restricted to EXACTLY `id(<identifier>)` — the only probed TOTAL order over HTTP (a
  # non-unique key like `n.age` would silently dup/lose rows across stateless offset pages, so the
  # allowlist is correctness-tight, not merely injection-tight). Anchored \A…\z (never ^…$ — PCRE $
  # matches before a trailing newline, which would admit `id(n)\n<payload>`).
  @order_key_re ~r/\Aid\([A-Za-z_][A-Za-z0-9_]*\)\z/
  # arcadic OWNS these param names (it binds the offsets); a caller param of the same name would be
  # silently clobbered by Map.merge, mis-binding the caller's own predicate. Reserve BOTH the string
  # and atom forms — Jason stringifies an atom key, so an atom `:__arcadic_skip` would slip a
  # string-only guard and then collide as a DUPLICATE JSON key that ArcadeDB binds last.
  @reserved_params ["__arcadic_skip", "__arcadic_limit", :__arcadic_skip, :__arcadic_limit]

  # The keyset cursor is an arcadic-owned, server-returned @rid LITERAL interpolated into the next
  # page's `WHERE @rid > <cursor>` (param-bound @rid is dead — probed). It is injection-inert ONLY
  # by this positive allowlist: exactly `#<cluster>:<position>`, digits only, anchored \A…\z (never
  # ^…$ — PCRE $ matches before a trailing newline). Any other shape fails the stream LOUD.
  @rid_cursor_re ~r/\A#\d+:\d+\z/

  # @rid is arcadic's RESERVED SQL paging column: the appended `ORDER BY @rid` orders by it and the
  # keyset cursor is READ from it. A caller projection that REBINDS @rid — `… AS `@rid`` (backtick),
  # `… AS @rid` (bare), or the backtick implicit-alias `… `@rid`` (all three accepted by ArcadeDB,
  # probed 2026-07-06) — makes ORDER BY @rid bind to the caller's column, so the real record RID
  # never reaches the row and the cursor becomes caller-controlled: SILENT truncation or a re-serve
  # loop, injection-free (the shadow value still passes @rid_cursor_re). Structurally a shadowed row
  # is indistinguishable from a bare row (both carry @rid, no alias column), so this can only be
  # caught in the STATEMENT text — reject it value-free, the same collision-guard posture as
  # @paging_clause_re / comment_re / @reserved_params. A backtick-quoted `@rid`, or `@rid` right after
  # `AS`, is only ever an alias TARGET; a legitimate bare `SELECT @rid, …` (real-RID projection) has
  # neither, so it streams unaffected. SQL-only — Cypher pages by an offset counter, never an @rid
  # cursor. Best-effort like the sibling textual guards (an exotic alias syntax is a documented
  # residual; @rid is reserved — see the query_stream/4 @doc).
  @rid_alias_re ~r/(?:`|\bas\s+`?)@rid/i

  @impl true
  @spec query_stream(Conn.t(), Transport.request(), keyword()) ::
          {:ok, Enumerable.t()} | {:error, Error.t()}
  def query_stream(conn, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def query_stream(%Conn{session_id: sid}, _request, _opts) when is_binary(sid) do
    {:error,
     %Error{
       reason: :not_supported,
       message: "HTTP streaming is not available inside a transaction"
     }}
  end

  def query_stream(
        %Conn{} = conn,
        %{statement: statement, params: params, language: language},
        opts
      ) do
    with :ok <- check_streamable(statement, params, language) do
      if language == "cypher",
        do: stream_cypher(conn, statement, params, opts),
        else: {:ok, build_sql_stream(conn, statement, params, opts)}
    end
  end

  # Every value-free streamability rejection in one place (`:ok` or `{:error, Error.t()}`) so
  # query_stream/3 stays flat: an unsupported language; a caller ORDER BY/SKIP/LIMIT that would
  # collide with arcadic's suffix; a comment (--, /*, or // for cypher) that would neutralize it; a
  # caller param colliding with the reserved paging namespace; and (SQL) a projection that rebinds
  # arcadic's reserved @rid paging column (see @rid_alias_re). None echoes the statement/value (Rule 3).
  defp check_streamable(statement, params, language) do
    cond do
      language not in ["sql", "cypher"] ->
        {:error,
         %Error{
           reason: :not_supported,
           message: "HTTP streaming requires language: \"sql\" or \"cypher\""
         }}

      Regex.match?(@paging_clause_re, statement) ->
        {:error,
         %Error{
           reason: :not_supported,
           message:
             "HTTP streaming statement must not contain ORDER BY / SKIP / LIMIT (arcadic pages it)"
         }}

      Regex.match?(comment_re(language), statement) ->
        {:error,
         %Error{
           reason: :not_supported,
           message:
             "HTTP streaming statement must not contain a comment (--, /*, or // for cypher) — it would neutralize arcadic's paging suffix"
         }}

      Enum.any?(@reserved_params, &Map.has_key?(params, &1)) ->
        {:error,
         %Error{
           reason: :not_supported,
           message:
             "HTTP streaming reserves the params __arcadic_skip / __arcadic_limit (arcadic pages the statement)"
         }}

      language == "sql" and Regex.match?(@rid_alias_re, statement) ->
        {:error,
         %Error{
           reason: :not_supported,
           message:
             "HTTP SQL streaming reserves @rid as its paging column — the statement must not alias an output column to @rid"
         }}

      true ->
        :ok
    end
  end

  # SQL streaming: WHERE-less pages by the O(n) @rid keyset, a caller WHERE falls back to O(n²) offset.
  defp build_sql_stream(conn, statement, params, opts) do
    chunk = Keyword.get(opts, :chunk_size, 1000)
    timeout = Keyword.get(opts, :timeout, :infinity)
    rt = Keyword.get(opts, :request_timeout)

    if has_where?(statement),
      do: build_offset_stream(conn, statement, params, chunk, timeout, rt),
      else: build_keyset_stream(conn, statement, params, chunk, timeout, rt)
  end

  # Cypher streaming: validate the required :order_key, then OFFSET-page over it with Cypher $name
  # placeholders (Cypher has no variable-free order pseudo-column to append, and a keyset predicate
  # would need a mid-statement WHERE = no-parse-blocked → offset only). Documents are
  # Cypher-unmatchable (ClassCastException, probed) → they stay on the SQL path.
  defp stream_cypher(conn, statement, params, opts) do
    case Keyword.get(opts, :order_key) do
      key when is_binary(key) ->
        if Regex.match?(@order_key_re, key) do
          chunk = Keyword.get(opts, :chunk_size, 1000)
          timeout = Keyword.get(opts, :timeout, :infinity)
          rt = Keyword.get(opts, :request_timeout)
          {:ok, build_cypher_offset_stream(conn, statement, key, params, chunk, timeout, rt)}
        else
          {:error,
           %Error{
             reason: :not_supported,
             message: "cypher :order_key must be exactly id(<identifier>) (a total, unique order)"
           }}
        end

      _ ->
        {:error,
         %Error{
           reason: :not_supported,
           message: "cypher HTTP streaming requires :order_key (e.g. order_key: \"id(v)\")"
         }}
    end
  end

  # The shared paging skeleton for all three HTTP stream modes (SQL keyset, SQL offset, Cypher
  # offset): value-free `[:arcadic, :query_stream, :start|:stop]` telemetry (spec §6) around a
  # per-page `step` fun. `start` fires on the first page; the after-fun runs on drain, early halt,
  # AND a mid-stream raise, so `:stop` always fires (`reason`: `:ok` drained, `:halted` stopped
  # early). Mirrors the Bolt stream path (bolt.ex stream_start/stream_stop). Every acc carries
  # `rows` + `done` (the mode-specific `offset`/`cursor` rides alongside); `step` is only ever
  # called with a NOT-done acc and returns a `Stream.resource` reduce result.
  defp page_stream(init_acc, step) do
    Stream.resource(
      fn ->
        Telemetry.event([:arcadic, :query_stream, :start], %{}, %{mode: :read})
        init_acc
      end,
      fn
        %{done: true} = acc -> {:halt, acc}
        acc -> step.(acc)
      end,
      fn acc ->
        reason = if acc.done, do: :ok, else: :halted

        Telemetry.event([:arcadic, :query_stream, :stop], %{row_count: acc.rows}, %{
          mode: :read,
          reason: reason
        })
      end
    )
  end

  # Offset paging (WHERE-present SQL, and Cypher): append arcadic's OWN fixed suffix; offsets ride
  # params. Stable ordering within a snapshot, but each page is an independent stateless POST — a
  # concurrent DELETE of an already-emitted row shifts later rows down and the next SKIP can step
  # over one. Use a Bolt in-tx cursor for snapshot consistency. ArcadeDB SQL binds `:name`
  # placeholders, NOT `$name` (Cypher's syntax); a `$`-named SQL param binds to null → `Invalid
  # value for LIMIT: null`.
  defp build_offset_stream(conn, statement, params, chunk, timeout, rt) do
    paged = statement <> " ORDER BY @rid SKIP :__arcadic_skip LIMIT :__arcadic_limit"

    page_stream(%{offset: 0, rows: 0, done: false}, fn %{offset: offset} = acc ->
      page_params = Map.merge(params, %{"__arcadic_skip" => offset, "__arcadic_limit" => chunk})
      emit_page(page(conn, paged, page_params, timeout, rt, "sql"), chunk, acc)
    end)
  end

  # Cypher offset paging: same machinery as build_offset_stream but with a Cypher suffix ($name
  # placeholders + the validated order_key) and language "cypher" on the page body.
  defp build_cypher_offset_stream(conn, statement, order_key, params, chunk, timeout, rt) do
    paged = statement <> " ORDER BY #{order_key} SKIP $__arcadic_skip LIMIT $__arcadic_limit"

    page_stream(%{offset: 0, rows: 0, done: false}, fn %{offset: offset} = acc ->
      page_params = Map.merge(params, %{"__arcadic_skip" => offset, "__arcadic_limit" => chunk})
      emit_page(page(conn, paged, page_params, timeout, rt, "cypher"), chunk, acc)
    end)
  end

  # Keyset paging (O(n)) for WHERE-less SQL: page 1 has no WHERE; each later page adds a trailing
  # `WHERE @rid > <cursor-literal>` where <cursor> is the MAX @rid of the previous page (rows come
  # back @rid-ascending). Free of the offset-shift skip a concurrent delete causes, and O(n) instead
  # of O(n²) (no re-scan). The cursor is arcadic-owned + allowlist-validated. A page-1 projection
  # with no readable cursor (ArcadeDB ≥ 26.10 dropped the synthetic ordering column) falls back to
  # OFFSET paging mid-stream — see emit_keyset_page/3.
  defp build_keyset_stream(conn, statement, params, chunk, timeout, rt) do
    page_stream(%{mode: :keyset, cursor: nil, offset: 0, page: 1, rows: 0, done: false}, fn acc ->
      case acc.mode do
        :keyset ->
          paged = keyset_page_statement(statement, acc.cursor)
          page_params = Map.merge(params, %{"__arcadic_limit" => chunk})
          emit_keyset_page(page(conn, paged, page_params, timeout, rt, "sql"), chunk, acc)

        :offset ->
          paged = statement <> " ORDER BY @rid SKIP :__arcadic_skip LIMIT :__arcadic_limit"

          page_params =
            Map.merge(params, %{"__arcadic_skip" => acc.offset, "__arcadic_limit" => chunk})

          emit_page(page(conn, paged, page_params, timeout, rt, "sql"), chunk, acc)
      end
    end)
  end

  # Page 1 (cursor nil): the bare statement + ORDER BY @rid LIMIT. Page N: a trailing keyset predicate.
  defp keyset_page_statement(statement, nil),
    do: statement <> " ORDER BY @rid LIMIT :__arcadic_limit"

  defp keyset_page_statement(statement, cursor),
    do: statement <> " WHERE @rid > #{cursor} ORDER BY @rid LIMIT :__arcadic_limit"

  # A full page (== chunk) advances the offset; a short/empty page is the last (drain).
  defp emit_page({:ok, []}, _chunk, acc), do: {:halt, %{acc | done: true}}

  defp emit_page({:ok, rows}, chunk, acc) do
    shaped = Enum.map(rows, &strip_order_alias/1)
    acc = %{acc | rows: acc.rows + length(rows), offset: acc.offset + chunk}
    next = if length(rows) < chunk, do: %{acc | done: true}, else: acc
    {shaped, next}
  end

  defp emit_page({:error, e}, _chunk, _acc), do: raise(e)

  # A full page (== chunk) advances the cursor to the page's MAX @rid; a short/empty page drains.
  # PAGE 1 of a projection whose rows carry NO cursor column (ArcadeDB ≥ 26.10 dropped the
  # synthetic `_$$$ORDER_BY_ALIAS$$$` ordering column from projected rows — probed 2026-10-15)
  # FALLS BACK to offset paging: the already-fetched rows are correct, so they are emitted and
  # the stream continues in offset mode (same data, O(n²) paging) with one value-free warning.
  # A cursor that disappears MID-stream (page > 1) is protocol drift — loud, never silent.
  defp emit_keyset_page({:ok, []}, _chunk, acc), do: {:halt, %{acc | done: true}}

  defp emit_keyset_page({:ok, rows}, chunk, acc) do
    case rid_cursor(List.last(rows)) do
      cursor when is_binary(cursor) ->
        emit_keyset_rows(rows, chunk, acc, cursor)

      nil when acc.cursor == nil and acc.page == 1 ->
        Logger.warning(
          "arcadic: HTTP stream keyset cursor unavailable on this server (projected rows carry no @rid) - falling back to offset paging"
        )

        # This page's rows are CORRECT (page 1 of keyset == page 1 of offset) — emit them and
        # continue in offset mode PAST this page (offset advanced, or the next page would
        # re-emit these rows).
        emit_keyset_rows(rows, chunk, %{acc | mode: :offset, offset: acc.offset + chunk}, nil)

      nil ->
        raise %Error{
          reason: :server_error,
          message: "HTTP keyset stream: page row carried no parseable @rid cursor"
        }
    end
  end

  defp emit_keyset_page({:error, e}, _chunk, _acc), do: raise(e)

  defp emit_keyset_rows(rows, chunk, acc, cursor) do
    shaped = Enum.map(rows, &strip_order_alias/1)

    acc = %{acc | rows: acc.rows + length(rows), cursor: cursor, page: acc.page + 1}
    next = if length(rows) < chunk, do: %{acc | done: true}, else: acc
    {shaped, next}
  end

  # The cursor is read from the row's `@rid` key (bare SELECT) or the `_$$$ORDER_BY_ALIAS$$$_0`
  # column (projection, ArcadeDB ≤ 26.9). Returns the validated cursor or nil — the CALLER
  # decides whether nil is fatal. No caller statement/value is ever echoed (Rule 3).
  defp rid_cursor(row) do
    raw = row["@rid"] || row["_$$$ORDER_BY_ALIAS$$$_0"]

    if is_binary(raw) and Regex.match?(@rid_cursor_re, raw), do: raw, else: nil
  end

  # `\bwhere\b` (case-insensitive, word-bounded) — a false positive routes to the correct O(n²)
  # offset path (never wrong data); a real SQL WHERE is always tokenized so there is no false
  # negative (which would append a SECOND WHERE and parse-error, a LOUD failure, not silent-wrong).
  defp has_where?(statement), do: Regex.match?(~r/\bwhere\b/i, statement)

  # The body-level `limit` mirrors the statement's `LIMIT :__arcadic_limit` (== chunk). Without it,
  # ArcadeDB's DEFAULT body limit (20000) caps a page BELOW the statement LIMIT, and since a page
  # shorter than `chunk` is treated as the last, a `chunk_size` above the server default would
  # SILENTLY truncate the stream. Setting it to the chunk makes the statement LIMIT the only cap.
  # `rt` is the per-call whole-response bound (nil → post/4 falls back to conn.request_timeout).
  defp page(conn, statement, params, timeout, rt, language) do
    body = %{
      language: language,
      command: statement,
      params: params,
      limit: params["__arcadic_limit"]
    }

    conn
    |> post("/api/v1/query/#{conn.database}", body, timeout: timeout, request_timeout: rt)
    |> handle_result()
  end

  # Appending `ORDER BY @rid` to a PROJECTION makes ArcadeDB inject a synthetic
  # `_$$$ORDER_BY_ALIAS$$$_N` ordering column (probed live) — drop it. `@props` is already
  # dropped by Result.normalize inside handle_result.
  defp strip_order_alias(row) when is_map(row) do
    :maps.filter(fn k, _ -> not String.starts_with?(k, "_$$$ORDER_BY_ALIAS$$$_") end, row)
  end

  defp strip_order_alias(row), do: row

  def begin(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def begin(%Conn{} = conn, opts) do
    body = isolation_body(opts[:isolation])

    case post(conn, "/api/v1/begin/#{conn.database}", body, opts) do
      {:ok, %Response{status: status} = resp} when status in 200..299 ->
        case session_id(resp) do
          nil ->
            {:error,
             %Error{reason: :server_error, http_status: status, message: "no session id returned"}}

          id ->
            {:ok, id}
        end

      other ->
        handle_status_only(other)
    end
  end

  def commit(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def commit(%Conn{} = conn),
    do: handle_status_only(post(conn, "/api/v1/commit/#{conn.database}", nil))

  def rollback(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def rollback(%Conn{} = conn),
    do: handle_status_only(post(conn, "/api/v1/rollback/#{conn.database}", nil))

  # nil isolation → NO body (the verified default); explicit → isolationLevel body.
  defp isolation_body(nil), do: nil
  defp isolation_body(:read_committed), do: %{isolationLevel: "READ_COMMITTED"}
  defp isolation_body(:repeatable_read), do: %{isolationLevel: "REPEATABLE_READ"}

  defp isolation_body(_other),
    do:
      raise(
        ArgumentError,
        "unknown isolation; allowed: [:read_committed, :repeatable_read]"
      )

  defp session_id(%Response{headers: headers}) do
    case headers["arcadedb-session-id"] do
      [id | _] -> id
      _ -> nil
    end
  end

  defp handle_status_only({:error, %Error{} = err}), do: {:error, err}

  defp handle_status_only({:ok, %Response{status: status}}) when status in 200..299, do: :ok

  defp handle_status_only({:ok, %Response{status: status, body: body}}) when is_map(body),
    do: {:error, Error.from_response(status, body)}

  defp handle_status_only({:ok, %Response{status: status}}),
    do: {:error, Error.from_response(status, %{"error" => "HTTP #{status}"})}

  defp handle_status_only({:error, %{reason: reason}}),
    do: {:error, %TransportError{reason: reason}}

  defp handle_status_only({:error, _}), do: {:error, %TransportError{reason: :unknown}}

  @doc false
  @spec build_body(Transport.request(), keyword()) :: map()
  def build_body(%{statement: statement, params: params, language: language}, opts) do
    %{language: language, command: statement}
    |> put_if(map_size(params) > 0, :params, params)
    |> put_if(opts[:limit], :limit, opts[:limit])
    |> put_if(opts[:serializer], :serializer, opts[:serializer])
    |> put_if(opts[:retries], :retries, opts[:retries])
    |> put_if(not is_nil(opts[:auto_commit]), :autoCommit, opts[:auto_commit])
  end

  defp put_if(map, condition, key, value),
    do: if(condition, do: Map.put(map, key, value), else: map)

  @doc false
  @spec query_events(Conn.t(), Transport.request(), keyword()) ::
          {:ok, Enumerable.t()} | {:error, Error.t()}
  defdelegate query_events(conn, request, opts), to: Arcadic.Transport.HTTP.QueryEvents, as: :new

  # Shared POST used by execute/begin/commit/rollback/server ops.
  @doc false
  @spec post(Conn.t(), String.t(), map() | nil, keyword()) ::
          {:ok, Response.t()} | {:error, Exception.t()}
  def post(conn, path, body, opts \\ [])

  def post(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def post(%Conn{} = conn, path, body, opts) do
    request(conn, :post, path, opts, json: body)
  rescue
    # The LAST redaction seam for unencodable caller data: Jason (an invalid-UTF-8 binary) and
    # the Encoder protocol (a tuple/pid/unknown struct) both raise with the offending VALUE in
    # the message. Map to a typed, value-free error — the facades' pre-validators catch the
    # common shapes early with better messages; this closes the whole surface once (Rule 3).
    _e in [Jason.EncodeError, Protocol.UndefinedError] ->
      {:error,
       %Error{reason: :invalid_params, message: "params or statement failed value encoding"}}
  end

  defp request(conn, method, path, opts, extra_opts) do
    {extra_headers, extra_opts} = Keyword.pop(extra_opts, :headers, [])

    req_opts = [
      method: method,
      url: conn.base_url <> path,
      headers: extra_headers ++ headers(conn),
      retry: false,
      redirect: false,
      finch: conn.transport_options[:finch],
      plug: conn.transport_options[:plug],
      receive_timeout: opts[:timeout] || conn.timeout,
      request_timeout: opts[:request_timeout] || conn.request_timeout
    ]

    progress = conn.transaction_progress

    (extra_opts ++ req_opts)
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Req.new()
    |> Request.prepend_response_steps(
      partial_commit: fn {request, response} ->
        Transaction.observe_partial_commit(progress, response.headers)
        {request, response}
      end,
      reject_redirect: &reject_redirect/1
    )
    |> Req.request()
  end

  # With redirects disabled, reject the status before Req can decode an untrusted body.
  defp reject_redirect({%Request{options: %{redirect: false}} = request, response})
       when response.status in 300..399 do
    Request.halt(request, %Error{
      reason: :http_redirect,
      http_status: response.status,
      message: "HTTP redirect refused"
    })
  end

  defp reject_redirect(request_response), do: request_response

  def headers(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc false
  @spec headers(Conn.t()) :: [{String.t(), String.t()}]
  def headers(%Conn{} = conn) do
    conn
    |> auth_headers()
    |> maybe_session(conn.session_id)
    |> maybe_consistency(conn)
  end

  defp auth_headers(%Conn{auth: {:bearer, token}}), do: [{"authorization", "Bearer " <> token}]

  defp auth_headers(%Conn{auth: {user, pass}}),
    do: [{"authorization", "Basic " <> Base.encode64("#{user}:#{pass}")}]

  defp maybe_session(headers, nil), do: headers
  defp maybe_session(headers, sid), do: [{"arcadedb-session-id", sid} | headers]

  # :eventual sends NO header (ArcadeDB's ReadConsistency.EVENTUAL == "no headers"), so a
  # default conn is byte-identical to pre-S10. read_your_writes also sends X-ArcadeDB-Read-After
  # when a bookmark is present (nil on single-server → omitted). Applied to BOTH auth clauses.
  defp maybe_consistency(headers, %Conn{consistency: :eventual}), do: headers

  defp maybe_consistency(headers, %Conn{consistency: level} = conn) do
    headers = [{"x-arcadedb-read-consistency", Atom.to_string(level)} | headers]
    maybe_read_after(headers, conn)
  end

  defp maybe_read_after(headers, %Conn{consistency: :read_your_writes, read_after: idx})
       when is_integer(idx),
       do: [{"x-arcadedb-read-after", Integer.to_string(idx)} | headers]

  defp maybe_read_after(headers, _conn), do: headers

  # Result handling for a query/command response.
  defp handle_result({:ok, %Response{status: status, body: body}})
       when status in 200..299 and is_map(body) do
    Result.normalize(body)
  end

  # A 2xx whose body is empty/non-map (Req leaves an empty body as "") is a
  # no-result success — degrade to an empty row list, never a FunctionClauseError.
  defp handle_result({:ok, %Response{status: status}}) when status in 200..299 do
    {:ok, []}
  end

  defp handle_result({:ok, %Response{status: status, body: body}}) when is_map(body) do
    {:error, Error.from_response(status, body)}
  end

  defp handle_result({:ok, %Response{status: status}}) do
    {:error, Error.from_response(status, %{"error" => "HTTP #{status}"})}
  end

  # An already-typed Arcadic.Error (e.g. the param-encoding boundary) passes through UNTOUCHED —
  # the generic reason-clause below would flatten it into a TransportError and misreport a
  # client-side error class as a transport failure.
  defp handle_result({:error, %Error{} = err}), do: {:error, err}

  defp handle_result({:error, %{reason: reason}}), do: {:error, %TransportError{reason: reason}}

  defp handle_result({:error, exception}),
    do: {:error, %TransportError{reason: inspect_reason(exception)}}

  # Exceptions are always structs (Req returns `{:error, Exception.t()}`), so this
  # single clause is exhaustive per the type — a `_` catch-all would be dead code
  # (dialyzer `pattern_match_cov`).
  defp inspect_reason(%{__struct__: mod}), do: mod

  # Like handle_result/1 but the 2xx-map branch extracts the PLAN (normalize_plan, not normalize —
  # normalize/1's :use_explain clause would fire on explain's own explainPlan envelope and wrongly
  # return {:error, :use_explain}), and the 2xx-empty branch returns the empty plan MAP so the
  # success type stays inside plan_result() (a real EXPLAIN always returns a map body; the empty
  # branch is defensive). Kept SEPARATE from the monomorphic handle_result/1 so execute/4's
  # list-shaped result() contract is not polluted by normalize_plan's map (dialyzer).
  # An already-typed Arcadic.Error (the param-encoding boundary) passes through untouched.
  defp handle_plan_result({:error, %Error{} = err}), do: {:error, err}

  defp handle_plan_result({:ok, %Response{status: status, body: body}})
       when status in 200..299 and is_map(body),
       do: Result.normalize_plan(body)

  defp handle_plan_result({:ok, %Response{status: status}}) when status in 200..299,
    do: {:ok, %{plan: "", plan_tree: %{}, rows: []}}

  defp handle_plan_result({:ok, %Response{status: status, body: body}}) when is_map(body),
    do: {:error, Error.from_response(status, body)}

  defp handle_plan_result({:ok, %Response{status: status}}),
    do: {:error, Error.from_response(status, %{"error" => "HTTP #{status}"})}

  defp handle_plan_result({:error, %{reason: reason}}),
    do: {:error, %TransportError{reason: reason}}

  defp handle_plan_result({:error, exception}),
    do: {:error, %TransportError{reason: inspect_reason(exception)}}

  def server_command(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def server_command(%Conn{} = conn, command) do
    conn |> post("/api/v1/server", %{command: command}, []) |> unwrap_body()
  end

  def batch_ingest(conn, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def batch_ingest(%Conn{session_id: sid}, _ndjson, _opts) when is_binary(sid),
    do: {:error, %Error{reason: :transaction_unsupported}}

  def batch_ingest(%Conn{} = conn, ndjson, opts) do
    path = "/api/v1/batch/#{conn.database}" <> batch_query(opts)

    conn
    |> request(:post, path, opts,
      headers: [{"content-type", "application/x-ndjson"}],
      body: ndjson
    )
    |> unwrap_body()
  end

  # Only the provided knobs ride the query string, as ArcadeDB's camelCase param names. Edge
  # endpoints resolve by the vertex `@id` temp key in the NDJSON body (or a real RID), never a
  # query param — the endpoint has no `idProperty` support (live-probed 26.8.1-SNAPSHOT).
  defp batch_query(opts) do
    pairs =
      [
        {"lightEdges", opts[:light_edges]},
        {"commitEvery", opts[:commit_every]}
      ]
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)
      |> Enum.map(fn {k, v} -> {k, to_string(v)} end)

    case pairs do
      [] -> ""
      list -> "?" <> URI.encode_query(list)
    end
  end

  def ts_write(conn, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def ts_write(%Conn{} = conn, lines, opts) do
    path = "/api/v1/ts/#{conn.database}/write" <> precision_query(opts[:precision])

    # The /ts write contract is 204 exactly. Any OTHER 2xx is off-contract (fail closed, F8) —
    # handle_status_only's blanket 2xx→:ok must not admit it; its non-2xx/fault arms still apply.
    case request(conn, :post, path, opts, headers: [{"content-type", "text/plain"}], body: lines) do
      {:ok, %Response{status: 204}} ->
        :ok

      {:ok, %Response{status: status}} when status in 200..299 ->
        {:error, %Error{reason: :unexpected_response, message: "off-contract ts write response"}}

      other ->
        handle_status_only(other)
    end
  end

  # The FACADE validates :precision; encode here anyway (URI.encode_query, the batch_query/1
  # precedent) and reject a non-binary value-free (defense in depth — an uncontrolled `#{}`
  # coercion would echo the value via a Protocol.UndefinedError raise, Rule 3).
  defp precision_query(nil), do: ""
  defp precision_query(p) when is_binary(p), do: "?" <> URI.encode_query([{"precision", p}])
  defp precision_query(_p), do: raise(ArgumentError, "invalid :precision")

  def ts_query(conn, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def ts_query(%Conn{} = conn, body, opts) do
    case post(conn, "/api/v1/ts/#{conn.database}/query", body, opts) do
      {:ok, %Response{status: status, body: b}} when status in 200..299 ->
        shape_ts_query(b)

      other ->
        other |> unwrap_body() |> drop_ok()
    end
  end

  # The query endpoint answers one of two shapes; atomize the KNOWN keys, fail closed otherwise.
  # The envelope keys are REQUIRED (pattern-matched, F9) — fabricating columns/count defaults
  # would dress an off-contract body up as a valid empty result.
  defp shape_ts_query(%{"rows" => rows, "columns" => columns, "count" => count})
       when is_list(rows) do
    {:ok, %{columns: columns, rows: rows, count: count}}
  end

  defp shape_ts_query(%{"buckets" => buckets, "aggregations" => aggregations, "count" => count})
       when is_list(buckets) do
    case shape_buckets(buckets) do
      {:ok, shaped} ->
        {:ok, %{aggregations: aggregations, buckets: shaped, count: count}}

      :error ->
        off_contract_ts_query()
    end
  end

  defp shape_ts_query(_b), do: off_contract_ts_query()

  defp off_contract_ts_query,
    do: {:error, %Error{reason: :unexpected_response, message: "off-contract ts query body"}}

  # A non-map bucket (or non-list values) fails the WHOLE response closed, value-free — a bare
  # Map.get would raise BadMapError echoing raw peer data (F10, Rule 3).
  defp shape_buckets(buckets) do
    buckets
    |> Enum.reduce_while({:ok, []}, fn
      %{} = bk, {:ok, acc} ->
        values = Map.get(bk, "values", [])

        if is_list(values) do
          {:cont, {:ok, [%{timestamp: Map.get(bk, "timestamp"), values: values} | acc]}}
        else
          {:halt, :error}
        end

      _bk, _acc ->
        {:halt, :error}
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      :error -> :error
    end
  end

  # unwrap_body's 2xx clause returns {:ok, body}; error paths pass through. This helper exists so
  # the non-2xx/fault arms of ts_query/ts_latest reuse unwrap_body WITHOUT admitting its 2xx
  # success (already handled by the caller's own 2xx clause) into the return type.
  defp drop_ok({:ok, _body}),
    do: {:error, %Error{reason: :unexpected_response, message: "off-contract ts body"}}

  defp drop_ok({:error, _} = err), do: err

  def ts_latest(conn, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def ts_latest(%Conn{} = conn, params, opts) do
    path = "/api/v1/ts/#{conn.database}/latest?" <> URI.encode_query(params)

    # BOTH contract keys are REQUIRED (F9 + round-2 NEW-2, no fabricated defaults) — the live
    # server always sends "columns" (probed) and sends "latest": null for an empty type
    # (on-contract; normalize to []). A 2xx map missing either key is off-contract → drop_ok path.
    case raw_get(conn, path, opts) do
      {:ok, %Response{status: status, body: %{"latest" => latest, "columns" => columns}}}
      when status in 200..299 ->
        {:ok, %{columns: columns, latest: latest || []}}

      other ->
        other |> unwrap_body() |> drop_ok()
    end
  end

  @prom_paths %{
    query: "query",
    query_range: "query_range",
    labels: "labels",
    series: "series"
  }

  def ts_prom_get(conn, _, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def ts_prom_get(%Conn{} = conn, op, params, opts) do
    suffix = prom_suffix(op)
    qs = if params == [], do: "", else: "?" <> URI.encode_query(params)
    path = "/api/v1/ts/#{conn.database}/prom/api/v1/#{suffix}" <> qs

    # The success arm REQUIRES the "data" key (F9) — a keyless success envelope is off-contract
    # and falls through to the drop_ok fail-closed path, never a fabricated %{}.
    case raw_get(conn, path, opts) do
      {:ok, %Response{status: status, body: %{"status" => "success", "data" => data}}}
      when status in 200..299 ->
        {:ok, data}

      {:ok, %Response{status: status, body: %{"status" => "error"} = b}} ->
        {:error,
         Error.from_response(max(status, 400), %{
           "error" => b["errorType"] || "prometheus error",
           "detail" => b["error"]
         })}

      other ->
        other |> unwrap_body() |> drop_ok()
    end
  end

  # The label rides the URL path: facade-validated (Prometheus label grammar) AND encoded here —
  # defense in depth, value-free on the unknown-op arm (never echo the op's companions).
  defp prom_suffix({:label_values, label}) when is_binary(label),
    do: "label/#{URI.encode_www_form(label)}/values"

  defp prom_suffix(op) when is_map_key(@prom_paths, op), do: @prom_paths[op]
  defp prom_suffix(_op), do: raise(ArgumentError, "unknown prom op")

  def server_get(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  # Inlines a map-guarded success branch (NOT the shared unwrap_body/1, whose 2xx clause returns
  # {:ok, term()}) so the success type stays the monomorphic {:ok, map()} the @callback declares.
  @impl true
  def server_get(%Conn{} = conn, path) do
    case raw_get(conn, path) do
      {:ok, %Response{status: status, body: body}} when status in 200..299 and is_map(body) ->
        {:ok, body}

      {:ok, %Response{status: status, body: body}} when is_map(body) ->
        {:error, Error.from_response(status, body)}

      {:ok, %Response{status: status}} ->
        {:error, Error.from_response(status, %{"error" => "HTTP #{status}"})}

      {:error, %Error{}} = err ->
        err

      {:error, %{reason: reason}} ->
        {:error, %TransportError{reason: reason}}

      {:error, _} ->
        {:error, %TransportError{reason: :unknown}}
    end
  end

  def health?(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def health?(%Conn{} = conn) do
    case raw_get(conn, "/api/v1/health") do
      {:ok, %Response{status: 204}} -> {:ok, true}
      {:ok, %Response{}} -> {:ok, false}
      {:error, %Error{}} = err -> err
      {:error, %{reason: reason}} -> {:error, %TransportError{reason: reason}}
      {:error, _} -> {:error, %TransportError{reason: :unknown}}
    end
  end

  def login(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def login(%Conn{} = conn) do
    case post(conn, "/api/v1/login", nil, []) do
      {:ok, %Response{status: status, body: %{"token" => token}}}
      when status in 200..299 and is_binary(token) ->
        {:ok, token}

      {:ok, %Response{status: status, body: body}} when is_map(body) ->
        {:error, Error.from_response(status, body)}

      {:ok, %Response{status: status}} ->
        {:error, Error.from_response(status, %{"error" => "HTTP #{status}"})}

      # Already-typed arcadic errors (the param/credentials encoding boundary) pass through.
      {:error, %Error{}} = err ->
        err

      {:error, %{reason: reason}} ->
        {:error, %TransportError{reason: reason}}

      {:error, _} ->
        {:error, %TransportError{reason: :unknown}}
    end
  end

  def logout(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def logout(%Conn{} = conn), do: handle_status_only(post(conn, "/api/v1/logout", nil))

  def list_databases(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def list_databases(%Conn{} = conn) do
    case get(conn, "/api/v1/databases") do
      {:ok, %{"result" => names}} when is_list(names) ->
        {:ok, names}

      # Off-contract 2xx fails CLOSED (the F9 posture): a malformed body must never read as
      # "no databases" — database_exists? would then answer false on protocol drift.
      {:ok, _} ->
        {:error, %Error{reason: :unexpected_response, message: "off-contract databases body"}}

      {:error, error} ->
        {:error, error}
    end
  end

  def database_exists?(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def database_exists?(%Conn{} = conn, name) do
    with {:ok, names} <- list_databases(conn), do: {:ok, name in names}
  end

  def database_info(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def database_info(%Conn{} = conn) do
    # HTTP has no dedicated db-info endpoint; `SELECT FROM schema:database` returns the row. Records
    # and class COUNTS aren't in that row (they are in gRPC's GetDatabaseInfo) → `nil` here, so the
    # normalized shape is consistent across transports (nil = not cheaply available on this transport).
    req = %{statement: "SELECT FROM schema:database", params: %{}, language: "sql"}

    case execute(conn, :read, req, []) do
      {:ok, [row | _]} ->
        {:ok,
         %{database: row["name"], type: nil, records: nil, classes: nil, size_bytes: row["size"]}}

      {:ok, []} ->
        {:error, %Error{reason: :not_found}}

      {:error, _} = err ->
        err
    end
  end

  def execute_async(conn, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def execute_async(%Conn{} = conn, request, opts) do
    body = request |> build_body(opts) |> Map.put(:awaitResponse, false)

    case post(conn, "/api/v1/#{endpoint(:write)}/#{conn.database}", body, opts) do
      {:error, %Error{}} = err ->
        err

      {:ok, %Response{status: status}} when status in 200..299 ->
        :ok

      {:ok, %Response{status: status, body: b}} when is_map(b) ->
        {:error, Error.from_response(status, b)}

      {:ok, %Response{status: status}} ->
        {:error, Error.from_response(status, %{"error" => "HTTP #{status}"})}

      {:error, %{reason: reason}} ->
        {:error, %TransportError{reason: reason}}

      {:error, _} ->
        {:error, %TransportError{reason: :unknown}}
    end
  end

  def ready?(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @impl true
  def ready?(%Conn{} = conn) do
    case raw_get(conn, "/api/v1/ready") do
      {:ok, %Response{status: 204}} -> {:ok, true}
      {:ok, %Response{}} -> {:ok, false}
      {:error, %Error{}} = err -> err
      {:error, %{reason: reason}} -> {:error, %TransportError{reason: reason}}
      {:error, _} -> {:error, %TransportError{reason: :unknown}}
    end
  end

  # GET returning a decoded body map (for /databases).
  defp get(%Conn{} = conn, path), do: conn |> raw_get(path) |> unwrap_body()

  # opts carries an optional per-call :timeout (the ts_* read paths); default callers keep conn.timeout.
  defp raw_get(%Conn{} = conn, path, opts \\ []) do
    request(conn, :get, path, opts, [])
  end

  defp unwrap_body({:error, %Error{} = err}), do: {:error, err}

  defp unwrap_body({:ok, %Response{status: status, body: body}}) when status in 200..299,
    do: {:ok, body}

  defp unwrap_body({:ok, %Response{status: status, body: body}}) when is_map(body),
    do: {:error, Error.from_response(status, body)}

  defp unwrap_body({:ok, %Response{status: status}}),
    do: {:error, Error.from_response(status, %{"error" => "HTTP #{status}"})}

  defp unwrap_body({:error, %{reason: reason}}), do: {:error, %TransportError{reason: reason}}
  defp unwrap_body({:error, _}), do: {:error, %TransportError{reason: :unknown}}
end
