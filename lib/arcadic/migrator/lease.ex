# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Migrator.Lease do
  @moduledoc false
  @behaviour :gen_server

  alias Arcadic.{Conn, Error, Transaction}

  @type_name "_arcadic_migration_lock"
  @clock "sysdate().asLong()"
  @key %{"lock_key" => "schema"}
  @owned "lock_key = :lock_key AND holder = :holder AND generation = :generation"
  @live "#{@owned} AND expires_at > #{@clock}"
  @expires "#{@clock} + :lease_ms"
  @index "CREATE INDEX IF NOT EXISTS ON #{@type_name} (lock_key) UNIQUE NULL_STRATEGY ERROR"

  @spec start(Conn.t(), pos_integer()) :: GenServer.on_start()
  def start(conn, lease_ms) do
    GenServer.start(__MODULE__, {conn, lease_ms, self()}, timeout: :infinity)
  end

  @spec check(Conn.t()) :: :ok | {:error, Error.t()}
  def check(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def check(%Conn{migration_lease: nil}), do: :ok

  def check(%Conn{migration_lease: table}) do
    case :ets.lookup(table, :deadline) do
      [{:deadline, deadline}] -> if now() < deadline, do: :ok, else: lost()
      [] -> lost()
    end
  rescue
    ArgumentError -> lost()
  end

  @spec fence(pid()) :: {:ok, :ets.tid(), map()} | {:error, Error.t()}
  def fence(pid), do: call(pid, :fence)

  @spec fenced(pid(), (Conn.t() -> :ok | {:error, term()})) :: :ok | {:error, term()}
  def fenced(pid, fun), do: call(pid, {:fenced, fun})

  @spec release(pid()) :: :ok
  def release(pid) do
    _ = call(pid, :release)
    :ok
  end

  @impl true
  def init({conn, lease_ms, owner}) do
    monitor = Process.monitor(owner)

    # Internal requests need a bound even when the caller's migration statements
    # use an unbounded request timeout. Never transfer client clocks to the server.
    conn = bounded_conn(conn, lease_ms)
    params = Map.merge(@key, %{"holder" => holder_id(), "lease_ms" => lease_ms})

    with :ok <- ensure_type(conn),
         {:ok, generation, sent_at} <- acquire(conn, params) do
      table = :ets.new(__MODULE__, [:protected, read_concurrency: true])
      interval = max(div(lease_ms, 3), 1)
      validity = lease_ms - max(div(lease_ms, 10), 1)
      deadline = sent_at + validity

      state = %{
        conn: conn,
        params: Map.put(params, "generation", generation),
        monitor: monitor,
        table: table,
        interval: interval,
        validity: validity,
        deadline: deadline
      }

      if remaining(state) > 0 do
        :ets.insert(table, {:deadline, deadline})
        schedule_heartbeat(state, interval)
        {:ok, state}
      else
        {:stop, {:shutdown, loss_error()}}
      end
    else
      {:error, error} -> {:stop, {:shutdown, error}}
    end
  end

  @impl true
  def handle_call(:release, _from, state) do
    live? = remaining(state) > 0
    state = mark_lost(state)

    if live? do
      _ =
        sql(
          state.conn,
          "UPDATE #{@type_name} SET expires_at = 0 WHERE #{@live}",
          state.params
        )
    end

    {:stop, :normal, :ok, state}
  end

  def handle_call(_request, _from, %{deadline: nil} = state),
    do: {:reply, lost(), state}

  def handle_call(:fence, _from, state) do
    if remaining(state) > 0 do
      {:reply, {:ok, state.table, Map.take(state.params, ["holder", "generation"])}, state}
    else
      {:reply, lost(), mark_lost(state)}
    end
  end

  def handle_call({:fenced, fun}, _from, state) do
    if remaining(state) > 0 do
      {reply, state} = record_renewal(state, ledger_transaction(state, fun))
      {:reply, reply, state}
    else
      {:reply, lost(), mark_lost(state)}
    end
  end

  @impl true
  def handle_cast(_message, state), do: {:noreply, state}

  @impl true
  def handle_info(:heartbeat, state) do
    remaining = remaining(state)

    if remaining > 0 do
      conn = bounded_conn(state.conn, min(state.interval, remaining))
      {reply, state} = record_renewal(state, renew(conn, state.params))
      delay = if reply == :ok, do: state.interval, else: retry_delay(state.interval)
      schedule_heartbeat(state, delay)
      {:noreply, state}
    else
      {:noreply, mark_lost(state)}
    end
  end

  # The owner may die with a command in flight. Let the lease expire without issuing
  # further renewals. A late worker cannot release or renew a newer generation.
  def handle_info({:DOWN, monitor, :process, _pid, _reason}, %{monitor: monitor} = state),
    do: {:stop, :normal, state}

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def format_status(status), do: Map.replace(status, :state, :redacted)

  defp ledger_transaction(state, fun) do
    # The lease row and the ledger writes commit in the SAME transaction. A takeover
    # writes the same lock record, so a stale transaction cannot commit alongside it.
    conn = bounded_conn(%{state.conn | migration_lease: state.table}, remaining(state))

    Transaction.transaction(conn, fn tx ->
      with {:ok, _} <- renew(tx, state.params),
           :ok <- fun.(tx),
           {:ok, sent_at} <- renew(tx, state.params) do
        sent_at
      else
        {:error, error} -> Transaction.rollback(tx, error)
      end
    end)
  end

  defp record_renewal(state, {:ok, sent_at}) do
    deadline = sent_at + state.validity

    # A slow reply cannot revive a lease whose previous local deadline passed.
    if remaining(state) > 0 and now() < deadline do
      :ets.insert(state.table, {:deadline, deadline})
      {:ok, %{state | deadline: deadline}}
    else
      {lost(), mark_lost(state)}
    end
  end

  defp record_renewal(state, {:error, %Error{reason: :migration_lease_lost}} = error),
    do: {error, mark_lost(state)}

  defp record_renewal(state, {:error, error}) do
    if remaining(state) > 0,
      do: {{:error, redact(error)}, state},
      else: {lost(), mark_lost(state)}
  end

  defp mark_lost(state) do
    :ets.delete(state.table, :deadline)
    %{state | deadline: nil}
  end

  defp remaining(%{deadline: nil}), do: 0
  defp remaining(state), do: max(state.deadline - now(), 0)

  defp retry_delay(interval), do: interval |> div(4) |> min(250) |> max(1)

  defp schedule_heartbeat(%{deadline: nil}, _delay), do: :ok

  defp schedule_heartbeat(state, delay),
    do: Process.send_after(self(), :heartbeat, min(delay, remaining(state)))

  defp bounded_conn(conn, limit) do
    limit = max(limit, 1)
    timeout = min(conn.request_timeout || limit, limit)
    %{conn | request_timeout: timeout, timeout: min(conn.timeout || timeout, timeout)}
  end

  defp now, do: System.monotonic_time(:millisecond)

  defp call(pid, request) do
    GenServer.call(pid, request, :infinity)
  catch
    :exit, _ -> lost()
  end

  defp ensure_type(conn) do
    with {:ok, _} <- sql(conn, "CREATE DOCUMENT TYPE #{@type_name} IF NOT EXISTS"),
         {:ok, _} <- sql(conn, "CREATE PROPERTY #{@type_name}.lock_key IF NOT EXISTS STRING"),
         {:ok, _} <- sql(conn, "CREATE PROPERTY #{@type_name}.holder IF NOT EXISTS STRING"),
         {:ok, _} <- sql(conn, "CREATE PROPERTY #{@type_name}.generation IF NOT EXISTS LONG"),
         {:ok, _} <- sql(conn, "CREATE PROPERTY #{@type_name}.expires_at IF NOT EXISTS LONG"),
         {:ok, _} <- sql(conn, @index) do
      :ok
    end
  end

  defp acquire(conn, params) do
    sent_at = now()

    result =
      sql(
        conn,
        """
        UPDATE #{@type_name}
        SET holder = :holder, generation = generation + 1, expires_at = #{@expires}
        RETURN AFTER generation
        WHERE lock_key = :lock_key AND expires_at <= #{@clock}
        """,
        params
      )

    case result do
      {:ok, [%{"generation" => gen}]} when is_integer(gen) and gen > 0 -> {:ok, gen, sent_at}
      {:ok, []} -> acquire_or_report_lock(conn, params)
      {:ok, _} -> lost()
      {:error, %Error{reason: :concurrent_modification}} -> locked()
      {:error, _} = error -> error
    end
  end

  defp acquire_or_report_lock(conn, params) do
    case sql(conn, "SELECT generation FROM #{@type_name} WHERE lock_key = :lock_key", @key) do
      {:ok, []} -> insert_first(conn, params)
      {:ok, [_]} -> locked()
      {:ok, _} -> lost()
      {:error, _} = error -> error
    end
  end

  defp insert_first(conn, params) do
    holder = params["holder"]
    sent_at = now()

    result =
      sql(
        conn,
        """
        INSERT INTO #{@type_name}
        SET lock_key = :lock_key, holder = :holder, generation = 1, expires_at = #{@expires}
        """,
        params
      )

    case result do
      {:ok, [%{"generation" => 1, "holder" => ^holder}]} ->
        {:ok, 1, sent_at}

      {:ok, _} ->
        lost()

      {:error, %Error{reason: reason}}
      when reason in [:duplicate_key, :concurrent_modification] ->
        locked()

      {:error, _} = error ->
        error
    end
  end

  defp renew(conn, params) do
    sent_at = now()

    case sql(conn, "UPDATE #{@type_name} SET expires_at = #{@expires} WHERE #{@live}", params) do
      {:ok, [%{"count" => 1}]} -> {:ok, sent_at}
      {:ok, [%{"count" => 0}]} -> lost()
      {:ok, _} -> {:error, %Error{reason: :unexpected_response}}
      {:error, _} = error -> error
    end
  end

  defp holder_id, do: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

  defp sql(conn, statement, params \\ %{}) do
    case Arcadic.command(conn, statement, params, language: "sql") do
      {:error, %Error{} = error} -> {:error, redact(error)}
      result -> result
    end
  end

  defp redact(%Error{http_status: status} = error) when is_integer(status),
    do: %{error | detail: nil, message: nil}

  defp redact(error), do: error

  defp locked,
    do: {:error, %Error{reason: :migration_locked, message: "database migration lease is held"}}

  defp lost, do: {:error, loss_error()}

  defp loss_error,
    do: %Error{reason: :migration_lease_lost, message: "migration lease was lost"}
end
