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
  def check(%Conn{migration_lease: nil}), do: :ok
  def check(%Conn{migration_lease: pid}), do: call(pid, :check)

  @spec fence(pid()) :: {:ok, map()} | {:error, Error.t()}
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
    timeout = min(conn.request_timeout || lease_ms, lease_ms)
    conn = %{conn | request_timeout: timeout, timeout: min(conn.timeout || timeout, timeout)}
    params = Map.merge(@key, %{"holder" => holder_id(), "lease_ms" => lease_ms})

    with :ok <- ensure_type(conn),
         {:ok, generation} <- acquire(conn, params) do
      state = %{
        conn: conn,
        params: Map.put(params, "generation", generation),
        monitor: monitor,
        interval: max(div(lease_ms, 3), 1),
        lost?: false
      }

      schedule_heartbeat(state)
      {:ok, state}
    else
      {:error, error} -> {:stop, {:shutdown, error}}
    end
  end

  @impl true
  def handle_call(:release, _from, state) do
    if not state.lost? do
      _ =
        sql(
          state.conn,
          "UPDATE #{@type_name} SET expires_at = 0 WHERE #{@live}",
          state.params
        )
    end

    {:stop, :normal, :ok, state}
  end

  def handle_call(_request, _from, %{lost?: true} = state),
    do: {:reply, lost(), state}

  def handle_call(:fence, _from, state),
    do: {:reply, {:ok, Map.take(state.params, ["holder", "generation"])}, state}

  def handle_call(:check, _from, state) do
    result = renew(state.conn, state.params)
    {:reply, result, record_loss(state, result)}
  end

  def handle_call({:fenced, fun}, _from, state) do
    result = ledger_transaction(state, fun)
    {:reply, result, record_loss(state, result)}
  end

  @impl true
  def handle_cast(_message, state), do: {:noreply, state}

  @impl true
  def handle_info(:heartbeat, %{lost?: true} = state), do: {:noreply, state}

  def handle_info(:heartbeat, state) do
    state = record_loss(state, renew(state.conn, state.params))
    schedule_heartbeat(state)
    {:noreply, state}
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
    result =
      Transaction.transaction(state.conn, fn tx ->
        with :ok <- renew(tx, state.params),
             :ok <- fun.(tx),
             :ok <- renew(tx, state.params) do
          :ok
        else
          {:error, error} -> Transaction.rollback(tx, error)
        end
      end)

    case result do
      {:ok, :ok} -> :ok
      {:error, %Error{reason: :concurrent_modification}} -> lost()
      {:error, %Error{} = error} -> {:error, redact(error)}
      {:error, _} = error -> error
    end
  end

  defp record_loss(state, {:error, %Error{reason: :migration_lease_lost}}),
    do: %{state | lost?: true}

  defp record_loss(state, _result), do: state

  defp schedule_heartbeat(%{lost?: true}), do: :ok
  defp schedule_heartbeat(state), do: Process.send_after(self(), :heartbeat, state.interval)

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
      {:ok, [%{"generation" => gen}]} when is_integer(gen) and gen > 0 -> {:ok, gen}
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
        {:ok, 1}

      {:ok, _} ->
        lost()

      {:error, %Error{reason: reason}} when reason in [:duplicate_key, :concurrent_modification] ->
        locked()

      {:error, _} = error ->
        error
    end
  end

  defp renew(conn, params) do
    case sql(conn, "UPDATE #{@type_name} SET expires_at = #{@expires} WHERE #{@live}", params) do
      {:ok, [%{"count" => 1}]} -> :ok
      _ -> lost()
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

  defp lost do
    {:error, %Error{reason: :migration_lease_lost, message: "migration lease was lost"}}
  end
end
