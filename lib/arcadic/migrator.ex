# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Migrator do
  @moduledoc """
  Runs ordered ArcadeDB migrations and records their state in a durable ledger.

  Use an HTTP or gRPC connection outside a transaction. Operations that modify
  migration history hold one database-wide lease from ledger preparation
  through their final transition.
  The lease renews during callbacks. A held lease returns `:migration_locked`.
  A lost lease prevents the next guarded statement and ledger transition.

  ## History and crash recovery

  Pass a registry module or a list of migration modules. The `:namespace` option
  selects a history stream (default `"default"`). The first operation upgrades
  old history into the default stream and creates its compound unique index.
  Duplicate versions return `{:error, {:duplicate_migration_versions, versions}}`.

  The migrator commits an `up_started` or `down_started` marker before calling
  the migration. Only a successful callback finalizes the attempt. An error or
  process exit leaves the marker. A process that dies with a command in flight
  leaves its lease to expire. `:lease_ms` sets its duration (default 60 seconds).

  `migrate/3`, `rollback/3` and `reset/3` replay the recorded direction only for
  migrations declaring `c:Arcadic.Migration.schema_only?/0`. For other migrations,
  inspect schema and data and record the established outcome with `resolve/3`.
  In-flight DDL can still complete after a connection loss. Use the supplied
  connection for each synchronous statement, including any recovery checks.

  `history/2`, `status/3`, and `interrupted/2` read without acquiring the
  lease or creating or upgrading the ledger. `status/3` refuses while a marker
  exists in the selected history. Use `history/2` to inspect the recorded state.
  """

  alias Arcadic.{Conn, Error, MigrationSource, Opts, Server, TransportError}
  alias Arcadic.Migrator.{Lease, Ledger}
  alias Arcadic.Transport.Bolt

  @type source :: module() | [module()]
  @type result :: {:ok, non_neg_integer()} | {:error, term()}

  @typedoc "A recorded migration and its completed or interrupted state."
  @type history_entry :: %{version: pos_integer(), status: :applied | :up_started | :down_started}

  @typedoc "The inclusive rollback floor (zero if unset) and entries in version order."
  @type history :: %{floor: non_neg_integer(), entries: [history_entry()]}

  @lease_ms 60_000
  @common_opts [:namespace, :lease_ms]

  @doc "Apply pending migrations in ascending order and return the number applied."
  @spec migrate(Conn.t(), source(), keyword()) :: result()
  def migrate(conn, source, opts \\ []) do
    with_history(conn, source, opts, fn context, modules, rows ->
      with {:ok, recovering} <- recoverable(modules, rows),
           :ok <- floor_for_range(rows, down_rows(recovering)),
           :ok <- preflight(context.conn, reversal_modules([], recovering)),
           :ok <- recover(context, recovering) do
        resumed = up_versions(recovering)
        applied = Enum.map(done_rows(rows), & &1.version) ++ resumed
        run_up(context, pending_migrations(modules, applied), length(resumed))
      end
    end)
  end

  @doc "Return each registered migration's recorded status, ascending by version."
  @spec status(Conn.t(), source(), keyword()) ::
          {:ok, [{pos_integer(), :up | :down}]} | {:error, term()}
  def status(conn, source, opts \\ []) do
    with {:ok, modules} <- ordered_source(conn, source),
         {:ok, rows} <- read_state(conn, opts),
         :ok <- refuse_interrupted(rows) do
      applied = MapSet.new(done_rows(rows), & &1.version)

      {:ok, Enum.map(modules, &migration_status(&1.version(), applied))}
    end
  end

  @doc """
  Read the selected namespace's applied and interrupted history and rollback floor.

  Pass `:namespace` to select a stream (defaults to `"default"`). Legacy
  rows belong to the default stream. This read takes no lease and neither
  creates nor upgrades the ledger.
  """
  @spec history(Conn.t(), keyword()) ::
          {:ok, history()}
          | {:error,
             Error.t() | TransportError.t() | {:duplicate_migration_versions, [integer()]}}
  def history(conn, opts \\ []) do
    with {:ok, rows} <- read_state(conn, opts) do
      entries = for row <- rows, row.version > 0, do: history_entry(row)
      {:ok, %{floor: rollback_floor(rows), entries: entries}}
    end
  end

  @doc "Return pending modules in ascending version order, without contacting ArcadeDB."
  @spec pending_migrations([module()], [integer()]) :: [module()]
  def pending_migrations(modules, applied) do
    applied = MapSet.new(applied)

    modules
    |> Enum.sort_by(& &1.version())
    |> Enum.reject(&MapSet.member?(applied, &1.version()))
  end

  @doc "List the namespace's interrupted versions in ascending order."
  @spec interrupted(Conn.t(), keyword()) :: {:ok, [pos_integer()]} | {:error, term()}
  def interrupted(conn, opts \\ []) do
    with {:ok, rows} <- read_state(conn, opts) do
      {:ok, for(row <- rows, Ledger.started?(row), do: row.version)}
    end
  end

  @doc """
  Record an interrupted migration's reconciled outcome.

  Pass `:applied` if its effects are present or `:not_applied` if they are
  absent. Reconcile partial effects before recording either outcome.
  """
  @spec resolve(Conn.t(), integer(), :applied | :not_applied, keyword()) ::
          :ok | {:error, term()}
  def resolve(conn, version, outcome, opts \\ []) do
    unless is_integer(version) and outcome in [:applied, :not_applied] do
      raise ArgumentError, "resolve requires an integer version and :applied or :not_applied"
    end

    with_state(conn, opts, fn context, rows ->
      row = Enum.find(rows, &(&1.version == version and Ledger.started?(&1)))

      case {row, outcome} do
        {nil, _} -> invalid_state("no interrupted marker for that version")
        {row, :applied} -> claim(context, row, "done")
        {row, :not_applied} -> remove_resolved(context, rows, row)
      end
    end)
  end

  @doc """
  Reverse the last `n` applied migrations or reverse all versions above `:to`.

  Pass a positive integer for the count (default 1), or keyword options with
  `:to` (a nonnegative version) or `:steps` (a positive count). The range is
  preflighted newest first before any reversal. The baseline floor is inclusive.
  """
  @spec rollback(Conn.t(), source(), pos_integer() | keyword()) :: result()
  def rollback(conn, source, target \\ 1) do
    {target, opts} = rollback_options!(target)

    with_history(conn, source, opts, fn context, modules, rows ->
      reverse(context, modules, rows, target)
    end)
  end

  @doc """
  Run the reversal checks for the same source and target as `rollback/3`.

  Reads the selected history and runs the selected read-only preflight callbacks,
  passing through their errors. It takes no lease, writes no history, and runs
  neither reversal nor recovery. Rollback prepares the ledger and repeats the
  reversal checks under its lease.
  """
  @spec preflight_rollback(Conn.t(), source(), pos_integer() | keyword()) ::
          :ok | {:error, term()}
  def preflight_rollback(conn, source, target \\ 1) do
    {target, opts} = rollback_options!(target)

    with {:ok, modules} <- ordered_source(conn, source),
         {:ok, rows} <- read_state(conn, opts),
         {:ok, _range, _recovering} <- prepare_reversal(conn, modules, rows, target) do
      :ok
    end
  end

  @doc """
  Check whether the migration state permits dropping the database in `conn`.

  Any positive rollback floor or interrupted marker in any namespace blocks the
  drop. An absent database passes. This read takes no lease and creates no state.
  Use `drop_database/1` to repeat the check under the lease and perform the drop.
  """
  @spec preflight_drop_database(Conn.t()) ::
          :ok | {:error, atom() | Error.t() | TransportError.t()}
  def preflight_drop_database(conn), do: with_existing_database(conn, &check_drop_history/1)

  @doc """
  Drop the database in `conn` under its database-wide migration lease.

  Supply a session-free, admin-capable HTTP or gRPC connection. Every namespace
  must have a zero rollback floor and no interrupted migration. A missing database
  returns `:ok`. Unsupported transports return an `Arcadic.Error` with reason
  `:not_supported`. Coordinate separately with callers that administer the
  database outside the migrator.
  """
  @spec drop_database(Conn.t()) :: :ok | {:error, atom() | Error.t() | TransportError.t()}
  def drop_database(conn), do: with_existing_database(conn, &drop_with_lease/1)

  @doc "Reverse the entire history under one lease, then apply the registered migrations."
  @spec reset(Conn.t(), source(), keyword()) :: result()
  def reset(conn, source, opts \\ []) do
    with_history(conn, source, opts, fn context, modules, rows ->
      with {:ok, _} <- reverse(context, modules, rows, {:to, 0}) do
        run_up(context, modules, 0)
      end
    end)
  end

  @doc """
  Record a verified history prefix and its inclusive rollback floor in one transaction.

  Pass a registered version. `:assert_applied` lists prefix versions whose effects
  were confirmed separately. Every migration in the prefix without a schema-only
  declaration requires an assertion. Returns the number of newly recorded versions.

  The caller is responsible for verifying the live schema. Pass a read-only
  `:verify` callback returning `:ok` or `{:error, reason}` to do that under the
  same lease before recording the baseline.
  """
  @spec baseline(Conn.t(), source(), pos_integer(), keyword()) :: result()
  def baseline(conn, source, version, opts) do
    validate_conn!(conn)
    Opts.validate_keys!(opts, [:assert_applied, :verify | @common_opts])
    verify = Keyword.get(opts, :verify, fn _conn -> :ok end)
    asserted = Keyword.get(opts, :assert_applied, [])

    unless is_integer(version) and version > 0 and is_function(verify, 1) and is_list(asserted) do
      raise ArgumentError,
            "baseline requires a positive version, an assertion list, and a verifier"
    end

    with_history(conn, source, Keyword.take(opts, @common_opts), fn context, modules, rows ->
      baseline_prefix(context, modules, rows, version, MapSet.new(asserted), verify)
    end)
  end

  defp migration_status(version, applied) do
    {version, if(MapSet.member?(applied, version), do: :up, else: :down)}
  end

  defp history_entry(%{version: version, status: status}),
    do: %{version: version, status: history_status(status)}

  defp history_status("up_started"), do: :up_started
  defp history_status("down_started"), do: :down_started
  defp history_status(status) when status in [nil, "done"], do: :applied

  defp with_existing_database(conn, fun) do
    validate_session_free!(conn)

    with :ok <- validate_drop_transport(conn),
         {:ok, exists?} <- database_exists(conn) do
      if exists?, do: confirm_missing(fun.(conn), conn), else: :ok
    end
  end

  defp validate_drop_transport(%Conn{transport: Bolt}), do: drop_not_supported()

  defp validate_drop_transport(%Conn{transport: transport}) do
    if Code.ensure_loaded?(transport) and
         function_exported?(transport, :database_exists?, 2) and
         function_exported?(transport, :server_command, 2),
       do: :ok,
       else: drop_not_supported()
  end

  defp drop_not_supported do
    {:error, %Error{reason: :not_supported, message: "transport does not support database drops"}}
  end

  defp database_exists(conn), do: redact_admin_error(Server.database_exists?(conn, conn.database))

  defp confirm_missing({:error, %Error{reason: reason}} = error, conn)
       when reason in [:database_not_found, :not_found] do
    if database_exists(conn) == {:ok, false}, do: :ok, else: error
  end

  defp confirm_missing(result, _conn), do: result

  defp check_drop_history(conn) do
    case Ledger.read_drop_blocker(conn) do
      {:ok, []} -> :ok
      {:ok, [%{version: 0} | _]} -> drop_floor_error()
      {:ok, [_ | _]} -> interrupted_error()
      {:error, _} = error -> error
    end
  end

  defp drop_floor_error do
    {:error, %Error{reason: :rollback_floor, message: "database has a migration baseline floor"}}
  end

  defp drop_with_lease(conn) do
    # Verify ownership on the server in the same transaction as the ledger read.
    # The server-level drop itself requires the original, session-free connection.
    with_lease(conn, @lease_ms, fn guarded, lease, _fence ->
      with :ok <- Lease.fenced(lease, &check_drop_history/1),
           :ok <- Lease.check(guarded) do
        redact_admin_error(Server.drop_database(conn, conn.database))
      end
    end)
  end

  defp redact_admin_error({:error, %Error{} = error}),
    do: {:error, %{error | detail: nil, message: nil}}

  defp redact_admin_error(result), do: result

  defp baseline_prefix(context, modules, rows, version, asserted, verify) do
    prefix = Enum.take_while(modules, &(&1.version() <= version))
    versions = MapSet.new(prefix, & &1.version())

    with :ok <- refuse_interrupted(rows),
         :ok <- floor_for_target(rows, {:to, version}),
         :ok <- validate_baseline(versions, prefix, version, asserted),
         :ok <- callback_result(verify.(context.conn)) do
      record_baseline(context, rows, prefix, version, asserted)
    end
  end

  defp validate_baseline(versions, prefix, version, asserted) do
    missing =
      for mod <- prefix,
          not schema_only?(mod),
          not MapSet.member?(asserted, mod.version()) do
        mod.version()
      end

    cond do
      not MapSet.member?(versions, version) ->
        invalid_state("baseline version is missing from the source")

      not MapSet.subset?(asserted, versions) ->
        invalid_state("baseline assertions must name versions in the prefix")

      missing != [] ->
        {:error, {:unasserted_migration_versions, missing}}

      true ->
        :ok
    end
  end

  defp record_baseline(context, rows, prefix, version, asserted) do
    applied = Map.new(done_rows(rows), &{&1.version, &1})
    floor = Enum.find(rows, &(&1.version == 0))

    result =
      Lease.fenced(context.lease, fn tx ->
        record_version = &record_baseline_version(tx, context, applied, &1.version(), asserted)

        with :ok <- each(prefix, record_version) do
          Ledger.set_floor(tx, context.namespace, floor, version, context.fence)
        end
      end)

    with :ok <- result, do: {:ok, length(pending_migrations(prefix, Map.keys(applied)))}
  end

  defp record_baseline_version(tx, context, applied, version, asserted) do
    asserted? = MapSet.member?(asserted, version)

    case Map.get(applied, version) do
      nil ->
        row = %{Ledger.version_row(version, "done") | asserted?: asserted?}
        Ledger.insert(tx, context.namespace, row, context.fence)

      %{asserted?: false} = row when asserted? ->
        Ledger.assert_applied(tx, context.namespace, row, context.fence)

      _ ->
        :ok
    end
  end

  defp reverse(context, modules, rows, target) do
    with {:ok, range, recovering} <- prepare_reversal(context.conn, modules, rows, target),
         :ok <- recover(context, recovering) do
      remaining = range_after_recovery(range, recovering, context.fence)
      run_down(context, remaining, length(down_rows(recovering)))
    end
  end

  defp prepare_reversal(conn, modules, rows, target) do
    with :ok <- floor_for_target(rows, target),
         {:ok, recovering} <- recoverable(modules, rows),
         {:ok, range} <- rollback_range(modules, rows, target),
         :ok <- floor_for_range(rows, range ++ down_rows(recovering)),
         :ok <- preflight(conn, reversal_modules(range, recovering)) do
      {:ok, range, recovering}
    end
  end

  defp rollback_range(modules, rows, target) do
    by_version = Map.new(modules, &{&1.version(), &1})
    newest = rows |> Enum.reject(&(&1.version == 0)) |> Enum.reverse()

    case target do
      {:to, version} ->
        newest
        |> Enum.take_while(&(&1.version > version))
        |> require_modules(by_version)

      {:steps, n} ->
        range =
          newest
          |> Enum.filter(&Map.has_key?(by_version, &1.version))
          |> Enum.take(n)

        require_modules(range, by_version)
    end
  end

  defp require_modules(rows, by_version) do
    if Enum.all?(rows, &Map.has_key?(by_version, &1.version)) do
      {:ok, Enum.map(rows, &{Map.fetch!(by_version, &1.version), &1})}
    else
      invalid_state("rollback range includes a version missing from the source")
    end
  end

  defp reversal_modules(range, recovering) do
    (range ++ down_rows(recovering))
    |> Enum.map(&elem(&1, 0))
    |> Enum.uniq()
    |> Enum.sort_by(& &1.version(), :desc)
  end

  defp range_after_recovery(range, recovering, fence) do
    down_versions = MapSet.new(down_rows(recovering), fn {_mod, row} -> row.version end)
    up_versions = MapSet.new(up_versions(recovering))

    for {mod, row} <- range, not MapSet.member?(down_versions, row.version) do
      if MapSet.member?(up_versions, row.version),
        do: {mod, Ledger.with_fence(row, "done", fence)},
        else: {mod, row}
    end
  end

  defp floor_for_target(rows, {:to, version}) do
    if version < rollback_floor(rows), do: below_floor(), else: :ok
  end

  defp floor_for_target(_rows, {:steps, _n}), do: :ok

  defp floor_for_range(rows, range) do
    floor = rollback_floor(rows)
    if Enum.any?(range, fn {_mod, row} -> row.version <= floor end), do: below_floor(), else: :ok
  end

  defp rollback_floor(rows) do
    case Enum.find(rows, &(&1.version == 0)) do
      nil -> 0
      row -> row.floor
    end
  end

  defp remove_resolved(context, rows, row) do
    if row.version <= rollback_floor(rows), do: below_floor(), else: remove(context, row)
  end

  defp done_rows(rows), do: Enum.filter(rows, &(&1.version > 0 and not Ledger.started?(&1)))

  defp refuse_interrupted(rows) do
    if Enum.any?(rows, &Ledger.started?/1), do: interrupted_error(), else: :ok
  end

  defp recoverable(modules, rows) do
    markers = Enum.filter(rows, &Ledger.started?/1)
    by_version = Map.new(modules, &{&1.version(), &1})
    recovering = Enum.map(markers, &{Map.get(by_version, &1.version), &1})

    if Enum.all?(recovering, fn {mod, _row} -> schema_only?(mod) end) do
      {:ok, recovering}
    else
      interrupted_error()
    end
  end

  defp schema_only?(mod),
    do: function_exported?(mod, :schema_only?, 0) and mod.schema_only?() == true

  defp down_rows(recovering),
    do: Enum.filter(recovering, fn {_mod, row} -> row.status == "down_started" end)

  defp up_versions(recovering) do
    for {_mod, %{status: "up_started", version: version}} <- recovering, do: version
  end

  defp preflight(conn, modules) do
    each(modules, fn mod ->
      if function_exported?(mod, :preflight_down, 1),
        do: callback_result(mod.preflight_down(conn)),
        else: :ok
    end)
  end

  defp recover(context, recovering) do
    {down, up} = Enum.split_with(recovering, fn {_mod, row} -> row.status == "down_started" end)

    each(Enum.reverse(down, up), fn {mod, row} ->
      direction = if row.status == "up_started", do: :up, else: :down

      with :ok <- claim(context, row, row.status) do
        complete(context, mod, row, row.status, direction)
      end
    end)
  end

  defp run_up(_context, [], count), do: {:ok, count}

  defp run_up(context, [mod | rest], count) do
    row = Ledger.version_row(mod.version(), "up_started")

    with :ok <- insert(context, row),
         :ok <- complete(context, mod, row, "up_started", :up) do
      run_up(context, rest, count + 1)
    end
  end

  defp run_down(_context, [], count), do: {:ok, count}

  defp run_down(context, [{mod, row} | rest], count) do
    with :ok <- claim(context, row, "down_started"),
         :ok <- complete(context, mod, row, "down_started", :down) do
      run_down(context, rest, count + 1)
    end
  end

  defp complete(context, mod, row, status, direction) do
    with :ok <- callback_result(apply(mod, direction, [context.conn])) do
      claimed = Ledger.with_fence(row, status, context.fence)
      if direction == :up, do: claim(context, claimed, "done"), else: remove(context, claimed)
    end
  end

  defp insert(context, row) do
    Lease.fenced(context.lease, fn tx ->
      Ledger.insert(tx, context.namespace, row, context.fence)
    end)
  end

  defp claim(context, row, status) do
    Lease.fenced(context.lease, fn tx ->
      Ledger.claim(tx, context.namespace, row, status, context.fence)
    end)
  end

  defp remove(context, row) do
    Lease.fenced(context.lease, fn tx ->
      Ledger.remove(tx, context.namespace, row)
    end)
  end

  defp each(items, callback) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case callback.(item) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp with_history(conn, source, opts, fun) do
    with {:ok, ordered} <- ordered_source(conn, source) do
      with_state(conn, opts, fn context, rows -> fun.(context, ordered, rows) end)
    end
  end

  defp ordered_source(conn, source) do
    validate_conn!(conn)
    MigrationSource.ordered(source_modules!(source))
  end

  defp source_modules!(registry) when is_atom(registry),
    do: source_modules!(registry.migrations())

  defp source_modules!(modules) when is_list(modules), do: modules

  defp source_modules!(_),
    do: raise(ArgumentError, "expected a migration registry or module list")

  defp read_state(conn, opts) do
    {namespace, _lease_ms} = state_options!(conn, opts)
    Ledger.read(conn, namespace)
  end

  defp with_state(conn, opts, fun) do
    {namespace, lease_ms} = state_options!(conn, opts)

    with_lease(conn, lease_ms, fn guarded, lease, fence ->
      with :ok <- Ledger.prepare(guarded, lease),
           {:ok, rows} <- Ledger.read(guarded, namespace) do
        fun.(%{conn: guarded, lease: lease, namespace: namespace, fence: fence}, rows)
      end
    end)
  end

  defp with_lease(conn, lease_ms, fun) do
    case Lease.start(conn, lease_ms) do
      {:ok, lease} -> run_locked(conn, lease, fun)
      {:error, {:shutdown, error}} -> {:error, error}
      {:error, _} -> invalid_state("could not start the migration lease")
    end
  end

  defp state_options!(conn, opts) do
    validate_conn!(conn)
    Opts.validate_keys!(opts, @common_opts)
    namespace = Keyword.get(opts, :namespace, Ledger.default_namespace())
    lease_ms = Keyword.get(opts, :lease_ms, @lease_ms)
    validate_options!(namespace, lease_ms)
    {namespace, lease_ms}
  end

  defp run_locked(conn, lease, fun) do
    with {:ok, table, fence} <- Lease.fence(lease) do
      fun.(%{conn | migration_lease: table}, lease, fence)
    end
  rescue
    error in Error ->
      if error.reason == :migration_lease_lost,
        do: {:error, error},
        else: reraise(error, __STACKTRACE__)
  after
    Lease.release(lease)
  end

  defp validate_conn!(%Conn{transport: Bolt}) do
    raise ArgumentError, "migrator requires a SQL-capable connection"
  end

  defp validate_conn!(conn), do: validate_session_free!(conn)

  defp validate_session_free!(%Conn{session_id: nil, migration_lease: nil}), do: :ok

  defp validate_session_free!(%Conn{}),
    do: raise(ArgumentError, "migrator requires a session-free connection outside a migration")

  defp validate_session_free!(_),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  defp validate_options!(namespace, lease_ms) do
    unless is_binary(namespace) and namespace != "" and String.valid?(namespace) do
      raise ArgumentError, "migration namespace must be a nonempty UTF-8 string"
    end

    unless is_integer(lease_ms) and lease_ms in 1..4_294_967_295 do
      raise ArgumentError, "migration lease duration must be a positive millisecond count"
    end
  end

  defp rollback_options!(steps) when is_integer(steps) and steps > 0, do: {{:steps, steps}, []}

  defp rollback_options!(opts) do
    Opts.validate_keys!(opts, [:to, :steps | @common_opts])
    {rollback_target!(Keyword.take(opts, [:to, :steps])), Keyword.take(opts, @common_opts)}
  end

  defp rollback_target!([]), do: {:steps, 1}
  defp rollback_target!(to: version) when is_integer(version) and version >= 0, do: {:to, version}
  defp rollback_target!(steps: steps) when is_integer(steps) and steps > 0, do: {:steps, steps}
  defp rollback_target!(_), do: raise(ArgumentError, "use a nonnegative :to or a positive :steps")

  defp callback_result(:ok), do: :ok
  defp callback_result({:error, _} = error), do: error

  defp callback_result(_),
    do: invalid_state("migration callback must return :ok or {:error, reason}")

  defp invalid_state(message), do: {:error, %Error{reason: :invalid_state, message: message}}

  defp interrupted_error do
    {:error,
     %Error{
       reason: :interrupted_migration,
       message: "inspect the interrupted migration and record its outcome with Migrator.resolve/3"
     }}
  end

  defp below_floor do
    {:error, %Error{reason: :rollback_floor, message: "rollback would cross the baseline floor"}}
  end
end
