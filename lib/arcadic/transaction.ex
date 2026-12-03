# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Transaction do
  @moduledoc """
  Session transactions. `transaction/3` begins a session, runs the fun with a
  session-scoped conn, and commits on a normal return. On an exception it rolls
  back and RERAISES (postgrex semantics — unexpected failures propagate, they do
  not become `{:error, …}`). Use `rollback/2` for an intentional abort that yields
  `{:error, reason}`. Nesting raises — there is no verified HTTP savepoint contract.
  """

  alias Arcadic.{Conn, Error, Opts, Telemetry, TransportError}
  alias Arcadic.Migrator.Lease
  alias Arcadic.Transport.HTTP

  require Logger

  @rollback_throw :arcadic_rollback

  # Value-free opt-key allowlist (mirrors the query/command surface via Arcadic.Opts.validate_keys!/2).
  # An unknown key is a caller TYPO — a mis-spelled `:retry` would otherwise be silently ignored and
  # silently mean "no retry" (a transaction that should survive a conflict would not).
  @transaction_opts [:isolation, :retry]

  # A raised Arcadic.Error predates the final commit and allows the fuller retry set, subject to
  # the partial-commit signal. A returned {:error, %Error{}} can be a final commit failure, where
  # a timeout is ambiguous and unsafe to retry.
  @retriable_precommit [:concurrent_modification, :not_leader, :timeout]
  @retriable_commit [:concurrent_modification, :not_leader]

  @doc "Run `fun` inside a session transaction. Opts: `:isolation` (`:read_committed` | `:repeatable_read`)."
  @spec transaction(Conn.t(), (Conn.t() -> result), keyword()) ::
          {:ok, result} | {:error, Error.t() | TransportError.t() | term()}
        when result: var
  # Function head declares the default; the clauses below must NOT repeat `\\`
  # (multiple clauses + a per-clause default is a compile warning → gate failure).
  def transaction(conn, fun, opts \\ [])

  def transaction(conn, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def transaction(%Conn{session_id: sid}, _fun, _opts) when is_binary(sid) do
    raise ArgumentError, "nested transactions are not supported (no HTTP savepoint contract)"
  end

  def transaction(%Conn{} = conn, fun, opts) when is_function(fun, 1) do
    Opts.validate_keys!(opts, @transaction_opts)
    validate_isolation!(opts[:isolation])
    retry = parse_retry!(opts[:retry])

    Telemetry.span(:transaction, %{isolation: opts[:isolation]}, fn ->
      result =
        if retry, do: run_with_retry(conn, fun, opts, retry, 1), else: dispatch(conn, fun, opts)

      result = unwrap_abort(result)
      {result, %{reason: reason_tag(result)}}
    end)
  end

  # A deliberate rollback/2 abort is tagged {:__rollback__, reason} by BOTH transport runners so the
  # retry loop's `{:error, %Error{}}` retriable match never mistakes it for a server fault (D7: the
  # abort reason is caller-chosen, never retried — even when it happens to be a retriable %Error{}).
  # Unwrap it to the public {:error, reason} here.
  defp unwrap_abort({:__rollback__, reason}), do: {:error, reason}
  defp unwrap_abort(other), do: other

  # The default (no :retry) path — byte-identical to pre-S10: Bolt native transaction/3, else the
  # HTTP session runner. Extracted so retry wraps it without perturbing the default stacktrace.
  defp dispatch(conn, fun, opts) do
    if Code.ensure_loaded?(conn.transport) and function_exported?(conn.transport, :transaction, 3) do
      with :ok <- Lease.check(conn), do: conn.transport.transaction(conn, fun, opts)
    else
      run(conn, fun, opts)
    end
  end

  # Managed retry. Each attempt runs inside ONE try/rescue (attempt_once/3) that returns a TAG; the
  # loop recurses OUTSIDE the try so a raise from a later attempt is never caught by an earlier
  # frame's rescue. If replay is unsafe or attempts are exhausted, the captured `on_exhaust`
  # closure preserves the original raise or return. A non-retriable raise propagates immediately.
  # The response reader can run in another process, so it records the verdict in a shared cell
  # scoped to this attempt.
  defp run_with_retry(conn, fun, opts, retry, attempt) do
    progress = :atomics.new(1, [])
    conn = %{conn | transaction_progress: progress}

    case attempt_once(conn, fun, opts) do
      {:done, result} ->
        result

      {:retriable, reason, on_exhaust} ->
        if attempt < retry.max_attempts and :atomics.get(progress, 1) == 0 do
          backoff(retry, attempt)
          emit_retry(attempt, reason)
          run_with_retry(conn, fun, opts, retry, attempt + 1)
        else
          on_exhaust.()
        end
    end
  end

  # Implicit try: the case is the function body; rescue catches a pre-commit raise from dispatch.
  defp attempt_once(conn, fun, opts) do
    case dispatch(conn, fun, opts) do
      {:error, %TransportError{reason: :not_sent}} = err ->
        {:retriable, :not_sent, fn -> err end}

      {:error, %Error{reason: r}} = err when r in @retriable_commit ->
        {:retriable, r, fn -> err end}

      other ->
        {:done, other}
    end
  rescue
    e in Arcadic.Error ->
      st = __STACKTRACE__

      if e.reason in @retriable_precommit,
        do: {:retriable, e.reason, fn -> reraise e, st end},
        else: reraise(e, st)

    e in Arcadic.TransportError ->
      st = __STACKTRACE__

      if e.reason == :not_sent,
        do: {:retriable, :not_sent, fn -> reraise(e, st) end},
        else: reraise(e, st)
  end

  @doc false
  def observe_partial_commit(nil, _headers), do: :ok

  def observe_partial_commit(progress, %{"arcadedb-session-partial-commit" => values})
      when is_list(values) do
    if "true" in values, do: :atomics.put(progress, 1, 1), else: :ok
  end

  def observe_partial_commit(progress, headers) when is_list(headers) do
    if {"arcadedb-session-partial-commit", "true"} in headers,
      do: :atomics.put(progress, 1, 1),
      else: :ok
  end

  def observe_partial_commit(_progress, _headers), do: :ok

  defp emit_retry(attempt, reason),
    do: Telemetry.event([:arcadic, :transaction, :retry], %{attempt: attempt}, %{reason: reason})

  # Exponential backoff with full jitter, capped. attempt is 1-based.
  defp backoff(retry, attempt) do
    ceiling = min(retry.max_backoff_ms, retry.base_backoff_ms * Integer.pow(2, attempt - 1))
    Process.sleep(:rand.uniform(max(ceiling, 1)))
  end

  # :retry accepts nil (off), true (defaults), or a keyword; anything else is value-free-rejected.
  defp parse_retry!(nil), do: nil
  defp parse_retry!(true), do: %{max_attempts: 3, base_backoff_ms: 50, max_backoff_ms: 1000}

  defp parse_retry!(opts) when is_list(opts) do
    %{
      max_attempts: retry_pos_int!(opts, :max_attempts, 3),
      base_backoff_ms: retry_pos_int!(opts, :base_backoff_ms, 50),
      max_backoff_ms: retry_pos_int!(opts, :max_backoff_ms, 1000)
    }
  end

  defp parse_retry!(_),
    do: raise(ArgumentError, "retry must be true or a keyword list of options")

  # Each retry knob must be a positive integer. A non-integer max_attempts would defeat the
  # `attempt < max_attempts` loop bound (Elixir term ordering sorts an integer below a string, so
  # `1 < "3"` is true → unbounded retry); a non-integer backoff would crash `:rand.uniform`. Reject
  # the SHAPE value-free (echo the key + expectation, never the offending value — Rule 3).
  defp retry_pos_int!(opts, key, default) do
    case Keyword.get(opts, key, default) do
      n when is_integer(n) and n > 0 -> n
      _ -> raise ArgumentError, "retry #{key} must be a positive integer"
    end
  end

  # The isolation VALUE is validated value-free at the facade: the transport's own raise is
  # defense-in-depth, but the facade must reject before any wire call (echo the allowed set,
  # never the offending value — Rule 3).
  defp validate_isolation!(nil), do: :ok
  defp validate_isolation!(level) when level in [:read_committed, :repeatable_read], do: :ok

  defp validate_isolation!(_level),
    do: raise(ArgumentError, "unknown isolation; allowed: [:read_committed, :repeatable_read]")

  defp run(conn, fun, opts) do
    with {:ok, tx} <- begin_pinned(conn, [conn.base_url | conn.hosts], opts) do
      try do
        result = with_query_reader_scope(tx, fun)

        case commit(tx) do
          :ok ->
            {:ok, result}

          # A dispatch without a confirmed outcome may already have committed.
          {:error, %TransportError{reason: :outcome_unknown}} = error ->
            error

          {:error, error} ->
            _ = safe_rollback(tx)
            {:error, error}
        end
      rescue
        exception ->
          _ = safe_rollback(tx)
          reraise(exception, __STACKTRACE__)
      catch
        :throw, {@rollback_throw, reason} ->
          _ = safe_rollback(tx)
          {:__rollback__, reason}

        # Any other non-local exit (a bare throw or an exit) must still roll the
        # session back before it propagates — otherwise the transaction leaks open.
        kind, value when kind in [:throw, :exit] ->
          _ = safe_rollback(tx)
          :erlang.raise(kind, value, __STACKTRACE__)
      end
    end
  end

  # The scope is unique to this callback invocation, including managed retries.
  # Only its owner has the local registration and can await the reader's shutdown.
  defp with_query_reader_scope(%Conn{transport: HTTP} = tx, fun) do
    scope = make_ref()
    Process.put({__MODULE__, scope}, :idle)

    try do
      fun.(%{tx | transaction_scope: scope})
    after
      close_query_reader(scope)
    end
  end

  defp with_query_reader_scope(tx, fun), do: fun.(tx)

  @doc false
  def query_reader_available?(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def query_reader_available?(%Conn{session_id: nil}), do: true

  def query_reader_available?(%Conn{transaction_scope: scope}),
    do: Process.get({__MODULE__, scope}) == :idle

  @doc false
  def register_query_reader(conn, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def register_query_reader(%Conn{session_id: nil}, _reader, _close), do: :ok

  def register_query_reader(%Conn{transaction_scope: scope}, reader, close),
    do: Process.put({__MODULE__, scope}, {reader, close})

  @doc false
  def query_reader_registered?(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def query_reader_registered?(%Conn{session_id: nil}, _reader), do: true

  def query_reader_registered?(%Conn{transaction_scope: scope}, reader),
    do: match?({^reader, _}, Process.get({__MODULE__, scope}))

  @doc false
  def unregister_query_reader(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def unregister_query_reader(%Conn{session_id: nil}, _reader), do: :ok

  def unregister_query_reader(%Conn{transaction_scope: scope} = conn, reader) do
    if query_reader_registered?(conn, reader), do: Process.put({__MODULE__, scope}, :idle)
    :ok
  end

  defp close_query_reader(nil), do: :ok

  defp close_query_reader(scope) do
    case Process.delete({__MODULE__, scope}) do
      {_reader, close} -> close.()
      _ -> :ok
    end
  end

  # Try begin against each host in order; PIN the session conn to the first host that answers
  # (the session id is host-local, so the tx must not fail over mid-flight). A begin that fails
  # with a pre-send connect error, or with a `:not_leader` REJECTION (an unambiguous 400 — no
  # session was created), rolls to the next host (D15/D16: begin iterates until it succeeds; a
  # :not_leader rejection is "safe for both modes", mirroring the data-plane `failover?/2`). Any
  # other begin error is returned (failing over would mask a genuine fault). `hosts` is cleared on
  # the pinned conn so no downstream fold re-selects mid-tx.
  defp begin_pinned(_conn, [], _opts),
    do: {:error, %TransportError{reason: :econnrefused}}

  defp begin_pinned(conn, [url | rest], opts) do
    host_conn = %{conn | base_url: url, hosts: []}

    result = with :ok <- Lease.check(host_conn), do: conn.transport.begin(host_conn, opts)

    case result do
      {:ok, session_id} ->
        {:ok, %{host_conn | session_id: session_id}}

      {:error, %TransportError{reason: reason}}
      when reason in [:econnrefused, :nxdomain, :not_sent] and rest != [] ->
        begin_pinned(conn, rest, opts)

      {:error, %Error{reason: :not_leader}} when rest != [] ->
        begin_pinned(conn, rest, opts)

      {:error, _} = err ->
        err
    end
  end

  defp reason_tag({:ok, _}), do: :commit
  defp reason_tag({:error, _}), do: :rollback

  def rollback(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Abort the current transaction with `reason`; the enclosing `transaction/3` returns `{:error, reason}`."
  @spec rollback(Conn.t(), term()) :: no_return()
  def rollback(%Conn{}, reason), do: throw({@rollback_throw, reason})

  @doc "Begin a session; returns a session-scoped conn."
  @spec begin(Conn.t(), keyword()) :: {:ok, Conn.t()} | {:error, Error.t() | TransportError.t()}
  def begin(conn, opts \\ [])

  def begin(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  # A conn already carrying a session must not open a nested one (mirrors the
  # transaction/3 nested guard; low-level begin/2 returns a tagged error).
  def begin(%Conn{session_id: sid}, _opts) when is_binary(sid) do
    {:error, %Error{reason: :transaction_error, message: "already in a session"}}
  end

  def begin(%Conn{} = conn, opts) do
    with :ok <- Lease.check(conn),
         {:ok, session_id} <- conn.transport.begin(conn, opts),
         do: {:ok, %{conn | session_id: session_id}}
  end

  def commit(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Commit a session-scoped conn."
  @spec commit(Conn.t()) :: :ok | {:error, Error.t() | TransportError.t()}
  def commit(%Conn{session_id: nil}),
    do: {:error, %Error{reason: :transaction_error, message: "no active session"}}

  def commit(%Conn{} = conn) do
    close_query_reader(conn.transaction_scope)
    with :ok <- Lease.check(conn), do: conn.transport.commit(conn)
  end

  def rollback(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Roll back a session-scoped conn."
  @spec rollback(Conn.t()) :: :ok | {:error, Error.t() | TransportError.t()}
  def rollback(%Conn{session_id: nil}), do: :ok
  # Session cleanup remains available after a migration loses its lease.
  def rollback(%Conn{} = conn) do
    close_query_reader(conn.transaction_scope)
    conn.transport.rollback(conn)
  end

  # Rollback during unwinding must never mask the original failure — neither an {:error, _}
  # return, nor a raise, nor an EXIT (a Bolt rollback under DBConnection can exit; an exit
  # here would otherwise REPLACE the commit error the caller actually needs to see).
  defp safe_rollback(tx) do
    case conn_rollback(tx) do
      :ok ->
        :ok

      {:error, error} ->
        Logger.warning("arcadic: rollback failed during unwind: #{inspect(error.__struct__)}")
    end
  rescue
    _ ->
      Logger.warning("arcadic: rollback raised during unwind")
      :ok
  catch
    _, _ ->
      Logger.warning("arcadic: rollback exited during unwind")
      :ok
  end

  defp conn_rollback(%Conn{} = tx), do: tx.transport.rollback(tx)
end
