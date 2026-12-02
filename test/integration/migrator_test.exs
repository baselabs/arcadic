# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Integration.MigratorTest do
  use ExUnit.Case, async: false
  @moduletag :integration
  alias Arcadic.{Admin, Bulk, Conn, Error, Ingest, Migrator, Record, Server, TimeSeries}
  alias Arcadic.Migrator.Lease

  defmodule V1 do
    @behaviour Arcadic.Migration
    @impl true
    def version, do: 1
    @impl true
    def up(conn),
      do:
        (
          Arcadic.command!(conn, "CREATE VERTEX TYPE Account", %{}, language: "sql")
          :ok
        )

    @impl true
    def down(conn),
      do:
        (
          Arcadic.command!(conn, "DROP TYPE Account IF EXISTS", %{}, language: "sql")
          :ok
        )
  end

  defmodule V2 do
    @behaviour Arcadic.Migration
    @impl true
    def version, do: 2
    @impl true
    def up(conn),
      do:
        (
          Arcadic.command!(conn, "CREATE VERTEX TYPE Ledger", %{}, language: "sql")
          :ok
        )

    @impl true
    def down(conn),
      do:
        (
          Arcadic.command!(conn, "DROP TYPE Ledger IF EXISTS", %{}, language: "sql")
          :ok
        )
  end

  defmodule Registry do
    use Arcadic.MigrationRegistry
    migrations([V1, V2])
  end

  setup_all do
    url = System.get_env("ARCADIC_TEST_URL") || flunk("set ARCADIC_TEST_URL")
    pass = System.get_env("ARCADIC_TEST_PASSWORD") || flunk("set ARCADIC_TEST_PASSWORD")
    admin = Conn.new(url, "arcadic_mig_it", auth: {"root", pass})
    _ = Server.drop_database(admin, "arcadic_mig_it")
    :ok = Server.create_database!(admin, "arcadic_mig_it")
    on_exit(fn -> Server.drop_database(admin, "arcadic_mig_it") end)
    {:ok, conn: admin}
  end

  test "migrate runs all, status reflects up, rollback reverses, reset re-applies", %{conn: conn} do
    assert {:ok, 2} = Migrator.migrate(conn, Registry)
    assert {:ok, [{1, :up}, {2, :up}]} = Migrator.status(conn, Registry)
    # schema exists:
    assert {:ok, [_]} =
             Arcadic.command(conn, "SELECT FROM schema:types WHERE name = 'Ledger'", %{},
               language: "sql"
             )

    # re-running migrate is a no-op:
    assert {:ok, 0} = Migrator.migrate(conn, Registry)

    # rollback the last one:
    assert {:ok, 1} = Migrator.rollback(conn, Registry, 1)
    assert {:ok, [{1, :up}, {2, :down}]} = Migrator.status(conn, Registry)

    # reset: rollback all remaining, then migrate all:
    assert {:ok, 2} = Migrator.reset(conn, Registry)
    assert {:ok, [{1, :up}, {2, :up}]} = Migrator.status(conn, Registry)
  end

  # A migration that DIES mid-up (deterministic in-process kill — the crash window itself):
  # the marker was committed BEFORE the callback ran, so the next migrate refuses instead of
  # re-running a possibly half-applied migration, and resolve records the operator's outcome.
  defmodule Killer do
    @behaviour Arcadic.Migration
    @impl true
    def version, do: 9

    @impl true
    def up(conn) do
      # Half-applied on purpose: this statement COMMITS before the process dies.
      Arcadic.command!(conn, "CREATE VERTEX TYPE HalfApplied IF NOT EXISTS", %{}, language: "sql")
      Process.exit(self(), :kill)
    end

    @impl true
    def down(conn) do
      Arcadic.command!(conn, "DROP TYPE HalfApplied IF EXISTS", %{}, language: "sql")
      :ok
    end
  end

  defmodule KillerRegistry do
    use Arcadic.MigrationRegistry
    migrations([Killer])
  end

  # The crash window itself, live: run the killer migration in a nolinked child, await its
  # :killed exit, then prove the loud-stop contract end to end on the real substrate.
  test "kill-proof contract: marker survives, migrate refuses, callback does not re-run, resolve recovers",
       %{conn: conn} do
    db = "arcadic_mig_kill2_" <> Base.encode16(:crypto.strong_rand_bytes(3), case: :lower)
    scoped = %{conn | database: db}
    :ok = Server.create_database!(conn, db)
    on_exit(fn -> Server.drop_database(conn, db) end)

    {:ok, :killed} = kill_during_migrate(scoped, KillerRegistry)
    Process.sleep(1_200)

    # The marker is durable: interrupted/1 sees version 9.
    assert {:ok, [9]} = Migrator.interrupted(scoped)

    # The next migrate REFUSES (value-free) instead of re-running the killed migration.
    assert {:error, %Arcadic.Error{reason: :interrupted_migration}} =
             Migrator.migrate(scoped, KillerRegistry)

    # ...and the half-applied DDL from the dead attempt is still there (the operator inspects
    # exactly this before resolving).
    assert {:ok, [_]} =
             Arcadic.command(scoped, "SELECT FROM schema:types WHERE name = 'HalfApplied'", %{},
               language: "sql"
             )

    # The operator establishes it APPLIED → resolve finalizes → migrate proceeds (no-op).
    assert :ok = Migrator.resolve(scoped, 9, :applied)
    assert {:ok, []} = Migrator.interrupted(scoped)
    assert {:ok, 0} = Migrator.migrate(scoped, KillerRegistry)
  end

  test "legacy status-less rows read as applied; a down_started marker refuses rollback", %{
    conn: conn
  } do
    db = "arcadic_mig_legacy_" <> Base.encode16(:crypto.strong_rand_bytes(3), case: :lower)
    scoped = %{conn | database: db}
    :ok = Server.create_database!(conn, db)
    on_exit(fn -> Server.drop_database(conn, db) end)

    # Simulate a pre-marker-contract database: a tracking row with NO status property.
    Arcadic.command!(scoped, "CREATE DOCUMENT TYPE _arcadic_migrations", %{}, language: "sql")

    Arcadic.command!(scoped, "INSERT INTO _arcadic_migrations SET version = 1", %{},
      language: "sql"
    )

    assert {:ok, [{1, :up}, {2, :down}]} = Migrator.status(scoped, Registry)

    assert {:ok, %{floor: 0, entries: [%{version: 1, status: :applied}]}} =
             Migrator.history(scoped)

    assert :ok = Migrator.preflight_rollback(scoped, Registry, to: 0)

    assert [%{"count" => 1}] =
             sql!(
               scoped,
               "SELECT count(*) AS count FROM _arcadic_migrations WHERE namespace IS NULL"
             )

    assert [] = sql!(scoped, "SELECT FROM schema:types WHERE name = '_arcadic_migration_lock'")
    assert {:ok, 1} = Migrator.migrate(scoped, Registry)

    # A hand-forged down_started marker (a down that died before the DELETE) refuses the
    # next rollback AND migrate, until resolved :applied (the migration is still applied).
    Arcadic.command!(
      scoped,
      "UPDATE _arcadic_migrations SET status = 'down_started' WHERE version = 1",
      %{},
      language: "sql"
    )

    assert {:error, %Arcadic.Error{reason: :interrupted_migration}} =
             Migrator.rollback(scoped, Registry)

    assert :ok = Migrator.resolve(scoped, 1, :applied)
    assert {:ok, [{1, :up}, {2, :up}]} = Migrator.status(scoped, Registry)
  end

  defmodule Guarded do
    @behaviour Arcadic.Migration
    @impl true
    def version, do: 10
    @impl true
    def up(conn) do
      test = :ets.lookup_element(__MODULE__, :test, 2)
      send(test, {:inside_migration, self(), conn})

      receive do
        :continue -> :ok
      after
        10_000 -> raise "integration test did not release migration"
      end

      case Arcadic.command(conn, "CREATE DOCUMENT TYPE GuardedEffect", %{}, language: "sql") do
        {:ok, _} -> :ok
        {:error, _} = error -> error
      end
    end

    @impl true
    def down(_conn), do: :ok
  end

  defmodule Replayable do
    @behaviour Arcadic.Migration
    @impl true
    def version, do: 11
    @impl true
    def schema_only?, do: true

    @impl true
    def up(conn) do
      if test = Process.get(__MODULE__), do: send(test, {:replayed, :up})

      Arcadic.command!(conn, "CREATE DOCUMENT TYPE ReplayableEffect IF NOT EXISTS", %{},
        language: "sql"
      )

      :ok
    end

    @impl true
    def down(conn) do
      if test = Process.get(__MODULE__), do: send(test, {:replayed, :down})

      Arcadic.command!(conn, "DROP TYPE ReplayableEffect IF EXISTS", %{}, language: "sql")
      :ok
    end
  end

  defmodule RefusesDown do
    @behaviour Arcadic.Migration
    @impl true
    def version, do: 1
    @impl true
    def up(conn), do: V1.up(conn)
    @impl true
    def down(conn), do: V1.down(conn)
    @impl true
    def preflight_down(_conn), do: {:error, :has_data}
  end

  test "a database lease renews during a blocked callback and excludes another namespace", %{
    conn: conn
  } do
    scoped = fresh_db(conn)
    {task, _guarded} = blocked_migration(scoped)

    Process.sleep(1_200)

    assert {:error, %Error{reason: :migration_locked}} =
             Migrator.migrate(scoped, [V1], namespace: "another_stream")

    assert {:error, %Error{reason: :interrupted_migration}} = Migrator.status(scoped, [Guarded])
    assert {:ok, [10]} = Migrator.interrupted(scoped)
    assert {:ok, []} = Migrator.interrupted(scoped, namespace: "another_stream")

    send(task.pid, :continue)
    assert {:ok, 1} = Task.await(task)
    assert {:ok, 1} = Migrator.migrate(scoped, [V1], namespace: "another_stream")
  end

  test "a lost fencing token stops the next callback statement and preserves the marker", %{
    conn: conn
  } do
    scoped = fresh_db(conn)
    {task, guarded} = blocked_migration(scoped)

    assert [%{"count" => 1}] =
             sql!(scoped, "UPDATE _arcadic_migration_lock SET generation = generation + 1")

    await_lease_loss(guarded)
    send(task.pid, :continue)
    assert {:error, %Error{reason: :migration_lease_lost}} = Task.await(task)
    assert [] = sql!(scoped, "SELECT FROM schema:types WHERE name = 'GuardedEffect'")

    assert [%{"status" => "up_started"}] =
             sql!(scoped, "SELECT status FROM _arcadic_migrations WHERE version = 10")
  end

  test "legacy duplicates refuse self-migration with the affected versions", %{conn: conn} do
    scoped = fresh_db(conn)
    sql!(scoped, "CREATE DOCUMENT TYPE _arcadic_migrations")
    sql!(scoped, "INSERT INTO _arcadic_migrations SET version = 1")
    sql!(scoped, "INSERT INTO _arcadic_migrations SET version = 1")
    assert {:error, {:duplicate_migration_versions, [1]}} = Migrator.status(scoped, Registry)
    assert {:error, {:duplicate_migration_versions, [1]}} = Migrator.migrate(scoped, Registry)
  end

  test "default and named history streams can record the same version", %{conn: conn} do
    scoped = fresh_db(conn)
    assert {:ok, 1} = Migrator.migrate(scoped, [Replayable])
    assert {:ok, [{11, :down}]} = Migrator.status(scoped, [Replayable], namespace: "other")
    assert {:ok, 1} = Migrator.migrate(scoped, [Replayable], namespace: "other")

    assert [%{"count" => 2}] =
             sql!(scoped, "SELECT count(*) AS count FROM _arcadic_migrations WHERE version = 11")

    assert {:error, %Error{reason: :duplicate_key}} =
             Arcadic.command(
               scoped,
               "INSERT INTO _arcadic_migrations SET version = 11, namespace = 'other'",
               %{},
               language: "sql"
             )

    assert {:error, %Error{}} =
             Arcadic.command(
               scoped,
               "INSERT INTO _arcadic_migrations SET version = 99",
               %{},
               language: "sql"
             )
  end

  test "schema-only markers replay the interrupted direction", %{conn: conn} do
    scoped = fresh_db(conn)
    assert {:ok, 1} = Migrator.migrate(scoped, [Replayable])
    sql!(scoped, "UPDATE _arcadic_migrations SET status = 'up_started' WHERE version = 11")
    assert {:ok, [11]} = Migrator.interrupted(scoped)
    assert {:ok, 1} = Migrator.migrate(scoped, [Replayable])

    sql!(scoped, "UPDATE _arcadic_migrations SET status = 'down_started' WHERE version = 11")
    :ok = Replayable.down(scoped)
    assert {:ok, 1} = Migrator.rollback(scoped, [Replayable], to: 0)
    assert {:ok, [{11, :down}]} = Migrator.status(scoped, [Replayable])
  end

  test "range rollback preflights older steps before changing newer steps", %{conn: conn} do
    scoped = fresh_db(conn)
    modules = [RefusesDown, V2]
    assert {:ok, 2} = Migrator.migrate(scoped, modules)
    assert {:error, :has_data} = Migrator.preflight_rollback(scoped, modules, to: 0)
    assert {:error, :has_data} = Migrator.preflight_rollback(scoped, modules, steps: 2)
    assert :ok = Migrator.preflight_rollback(scoped, modules, 1)
    assert {:ok, [{1, :up}, {2, :up}]} = Migrator.status(scoped, modules)
    assert [_] = sql!(scoped, "SELECT FROM schema:types WHERE name = 'Ledger'")
    assert {:error, :has_data} = Migrator.rollback(scoped, modules, to: 0)
    assert {:ok, [{1, :up}, {2, :up}]} = Migrator.status(scoped, modules)
    assert [_] = sql!(scoped, "SELECT FROM schema:types WHERE name = 'Ledger'")

    assert {:ok, 1} = Migrator.rollback(scoped, modules, to: 1)
    assert {:ok, [{1, :up}, {2, :down}]} = Migrator.status(scoped, modules)
  end

  test "baseline requires data assertions and sets the rollback floor for its stream", %{
    conn: conn
  } do
    scoped = fresh_db(conn)
    modules = [V1, Replayable]

    assert {:error, {:unasserted_migration_versions, [1]}} =
             Migrator.baseline(scoped, modules, 11, [])

    assert {:ok, [{1, :down}, {11, :down}]} = Migrator.status(scoped, modules)
    assert {:ok, 2} = Migrator.baseline(scoped, modules, 11, assert_applied: [1])
    assert {:ok, 0} = Migrator.baseline(scoped, modules, 11, assert_applied: [1])
    assert {:ok, [{1, :up}, {11, :up}]} = Migrator.status(scoped, modules)

    assert {:ok, [{1, :down}, {11, :down}]} =
             Migrator.status(scoped, modules, namespace: "other")

    assert [] = sql!(scoped, "SELECT FROM schema:types WHERE name = 'ReplayableEffect'")

    assert [%{"asserted_applied" => true}] =
             sql!(scoped, "SELECT asserted_applied FROM _arcadic_migrations WHERE version = 1")

    assert {:error, %Error{reason: :rollback_floor}} =
             Migrator.rollback(scoped, modules, to: 1)

    assert {:error, %Error{reason: :rollback_floor}} =
             Migrator.preflight_rollback(scoped, modules, to: 1)

    assert {:error, %Error{reason: :rollback_floor}} =
             Migrator.rollback(scoped, modules, 1)

    assert {:error, %Error{reason: :rollback_floor}} =
             Migrator.preflight_rollback(scoped, modules, 1)

    assert {:error, %Error{reason: :rollback_floor}} = Migrator.reset(scoped, modules)
  end

  test "baseline verification runs under the lease and refuses all records on failure", %{
    conn: conn
  } do
    scoped = fresh_db(conn)

    verify = fn guarded ->
      assert {:ok, []} = Migrator.interrupted(scoped)
      assert {:error, %Error{reason: :migration_locked}} = Migrator.migrate(scoped, [Replayable])
      assert [] = sql!(guarded, "SELECT FROM schema:types WHERE name = 'ReplayableEffect'")
      {:error, :schema_mismatch}
    end

    assert {:error, :schema_mismatch} =
             Migrator.baseline(scoped, [Replayable], 11, verify: verify)

    assert [] = sql!(scoped, "SELECT FROM _arcadic_migrations")
  end

  test "a failed baseline insert rolls back earlier versions and the floor", %{conn: conn} do
    scoped = fresh_db(conn)
    assert {:ok, 0} = Migrator.migrate(scoped, [])
    sql!(scoped, "ALTER PROPERTY _arcadic_migrations.version MAX 1")

    assert {:error, %Error{}} = Migrator.baseline(scoped, Registry, 2, assert_applied: [1, 2])
    assert [] = sql!(scoped, "SELECT FROM _arcadic_migrations")
  end

  test "a failed guarded finalization cannot overwrite a changed ledger marker", %{conn: conn} do
    scoped = fresh_db(conn)
    {task, _guarded} = blocked_migration(scoped)
    sql!(scoped, "UPDATE _arcadic_migrations SET generation = generation + 1 WHERE version = 10")

    send(task.pid, :continue)
    assert {:error, %Error{reason: :invalid_state}} = Task.await(task)
    assert {:ok, [10]} = Migrator.interrupted(scoped)
  end

  defmodule InterruptedCallbacks do
    @behaviour Arcadic.Migration
    @impl true
    def version, do: 12
    @impl true
    def up(_conn), do: raise("up failed")
    @impl true
    def down(_conn), do: {:error, :down_failed}
  end

  test "fresh migration reads leave the ledger and lease types absent", %{conn: conn} do
    scoped = fresh_db(conn)
    assert {:ok, [{1, :down}, {2, :down}]} = Migrator.status(scoped, Registry)
    assert {:ok, []} = Migrator.interrupted(scoped)
    assert {:ok, %{floor: 0, entries: []}} = Migrator.history(scoped)
    assert :ok = Migrator.preflight_rollback(scoped, Registry)
    assert :ok = Migrator.preflight_drop_database(scoped)

    assert [] =
             sql!(
               scoped,
               "SELECT FROM schema:types WHERE name IN ['_arcadic_migrations', '_arcadic_migration_lock']"
             )

    assert :ok = Migrator.drop_database(scoped)
    assert {:ok, false} = Server.database_exists?(scoped, scoped.database)
  end

  test "an up exception and down error preserve their markers for reconciliation", %{conn: conn} do
    scoped = fresh_db(conn)
    modules = [InterruptedCallbacks]

    assert_raise RuntimeError, "up failed", fn -> Migrator.migrate(scoped, modules) end
    assert {:ok, [12]} = Migrator.interrupted(scoped)
    assert {:error, %Error{reason: :interrupted_migration}} = Migrator.status(scoped, modules)

    assert {:error, %Error{reason: :interrupted_migration}} =
             Migrator.preflight_rollback(scoped, modules)

    assert {:error, %Error{reason: :interrupted_migration}} = Migrator.rollback(scoped, modules)
    assert :ok = Migrator.resolve(scoped, 12, :applied)
    assert {:error, %Error{reason: :invalid_state}} = Migrator.resolve(scoped, 12, :not_applied)

    assert {:error, :down_failed} = Migrator.rollback(scoped, modules)

    assert [%{"status" => "down_started"}] =
             sql!(scoped, "SELECT status FROM _arcadic_migrations WHERE version = 12")

    assert :ok = Migrator.resolve(scoped, 12, :not_applied)
    assert {:ok, [{12, :down}]} = Migrator.status(scoped, modules)
    assert [] = sql!(scoped, "SELECT FROM _arcadic_migrations")
  end

  test "step rollback and reset recover a schema-only marker in its original direction", %{
    conn: conn
  } do
    scoped = fresh_db(conn)
    modules = [V1, Replayable]
    assert {:ok, 2} = Migrator.migrate(scoped, modules)
    sql!(scoped, "UPDATE _arcadic_migrations SET status = 'up_started' WHERE version = 11")
    :ok = Replayable.down(scoped)
    Process.put(Replayable, self())

    assert :ok = Migrator.preflight_rollback(scoped, modules, 1)
    refute_received {:replayed, _}
    assert {:ok, [11]} = Migrator.interrupted(scoped)

    assert {:ok, 1} = Migrator.rollback(scoped, modules, 1)
    assert_replayed_in_order([:up, :down])
    Process.delete(Replayable)
    assert {:ok, [{1, :up}, {11, :down}]} = Migrator.status(scoped, modules)
    assert [] = sql!(scoped, "SELECT FROM schema:types WHERE name = 'ReplayableEffect'")

    assert {:ok, 1} = Migrator.migrate(scoped, modules)
    sql!(scoped, "UPDATE _arcadic_migrations SET status = 'down_started' WHERE version = 11")
    :ok = Replayable.down(scoped)
    Process.put(Replayable, self())
    assert {:ok, 2} = Migrator.reset(scoped, modules)
    assert_replayed_in_order([:down, :up])
    assert {:ok, [{1, :up}, {11, :up}]} = Migrator.status(scoped, modules)
    assert [_] = sql!(scoped, "SELECT FROM schema:types WHERE name = 'ReplayableEffect'")
  end

  test "reset refuses a version missing from the registry before running any down", %{conn: conn} do
    scoped = fresh_db(conn)
    assert {:ok, 2} = Migrator.migrate(scoped, [V1, Replayable])

    assert {:error, %Error{reason: :invalid_state}} =
             Migrator.preflight_rollback(scoped, [Replayable], to: 0)

    assert {:error, %Error{reason: :invalid_state}} =
             Migrator.rollback(scoped, [Replayable], to: 0)

    assert {:error, %Error{reason: :invalid_state}} = Migrator.reset(scoped, [Replayable])
    assert {:ok, [{1, :up}, {11, :up}]} = Migrator.status(scoped, [V1, Replayable])
    assert [_] = sql!(scoped, "SELECT FROM schema:types WHERE name = 'ReplayableEffect'")
  end

  test "history returns the selected stream's floor and both marker directions", %{conn: conn} do
    scoped = fresh_db(conn)
    assert {:ok, 1} = Migrator.baseline(scoped, [V1], 1, namespace: "other", assert_applied: [1])
    assert {:ok, 2} = Migrator.migrate(scoped, [V1, V2, Replayable], namespace: "other")
    assert {:ok, 1} = Migrator.migrate(scoped, [Replayable])

    sql!(scoped, """
    UPDATE _arcadic_migrations SET status = 'up_started'
    WHERE namespace = 'other' AND version = 2
    """)

    sql!(scoped, """
    UPDATE _arcadic_migrations SET status = 'down_started'
    WHERE namespace = 'other' AND version = 11
    """)

    assert Migrator.history(scoped, namespace: "other") ==
             {:ok,
              %{
                floor: 1,
                entries: [
                  %{version: 1, status: :applied},
                  %{version: 2, status: :up_started},
                  %{version: 11, status: :down_started}
                ]
              }}

    assert {:ok, %{floor: 0, entries: [%{version: 11, status: :applied}]}} =
             Migrator.history(scoped)
  end

  test "database drop refuses a floor in any stream and releases the lease", %{conn: conn} do
    scoped = fresh_db(conn)
    assert {:ok, 1} = Migrator.baseline(scoped, [Replayable], 11, namespace: "other")

    assert {:error, %Error{reason: :rollback_floor}} = Migrator.preflight_drop_database(scoped)
    assert {:error, %Error{reason: :rollback_floor}} = Migrator.drop_database(scoped)
    assert {:ok, true} = Server.database_exists?(scoped, scoped.database)
    assert {:ok, 1} = Migrator.migrate(scoped, [V1])
  end

  test "database drop refuses any interrupted stream and succeeds after reconciliation", %{
    conn: conn
  } do
    scoped = fresh_db(conn)
    assert {:ok, 1} = Migrator.migrate(scoped, [Replayable], namespace: "other")

    sql!(scoped, """
    UPDATE _arcadic_migrations SET status = 'down_started'
    WHERE namespace = 'other' AND version = 11
    """)

    assert {:error, %Error{reason: :interrupted_migration}} =
             Migrator.preflight_drop_database(scoped)

    assert {:error, %Error{reason: :interrupted_migration}} = Migrator.drop_database(scoped)
    assert {:ok, true} = Server.database_exists?(scoped, scoped.database)
    assert :ok = Migrator.resolve(scoped, 11, :applied, namespace: "other")

    assert :ok = Migrator.preflight_drop_database(scoped)
    assert :ok = Migrator.drop_database(scoped)
    assert {:ok, false} = Server.database_exists?(scoped, scoped.database)
    assert :ok = Migrator.preflight_drop_database(scoped)
    assert :ok = Migrator.drop_database(scoped)
  end

  test "database drop cannot overtake a migration that holds the database lease", %{conn: conn} do
    scoped = fresh_db(conn)
    {task, _guarded} = blocked_migration(scoped, 60_000)

    assert {:error, %Error{reason: :migration_locked}} = Migrator.drop_database(scoped)
    assert {:ok, true} = Server.database_exists?(scoped, scoped.database)

    send(task.pid, :continue)
    assert {:ok, 1} = Task.await(task)
    assert :ok = Migrator.drop_database(scoped)
    assert {:ok, false} = Server.database_exists?(scoped, scoped.database)
  end

  test "migration connections refuse async, streaming, and database switching", %{conn: conn} do
    scoped = fresh_db(conn)
    {task, guarded} = blocked_migration(scoped)

    assert {:error, %Error{reason: :not_supported}} =
             Arcadic.command_async(guarded, "CREATE DOCUMENT TYPE AsyncEffect", %{},
               language: "sql"
             )

    assert {:error, %Error{reason: :not_supported}} = Arcadic.query_stream(guarded, "RETURN 1")

    assert {:error, %Error{reason: :not_supported}} =
             Server.create_database(guarded, scoped.database)

    assert_raise ArgumentError, ~r/cannot change databases/, fn ->
      Conn.with_database(guarded, "another_database")
    end

    send(task.pid, :continue)
    assert {:ok, 1} = Task.await(task)
    assert [] = sql!(scoped, "SELECT FROM schema:types WHERE name = 'AsyncEffect'")
  end

  test "an expired migration connection cannot dispatch direct transport operations", %{
    conn: conn
  } do
    scoped = fresh_db(conn)
    {task, guarded} = blocked_migration(scoped)
    send(task.pid, :continue)
    assert {:ok, 1} = Task.await(task)

    for operation <- [
          fn -> Admin.sql(guarded, "CREATE DOCUMENT TYPE StaleEffect") end,
          fn -> Server.check_database(guarded) end,
          fn -> Ingest.insert(guarded, "GuardedEffect", [%{"value" => 1}]) end,
          fn -> Bulk.ingest(guarded, [%{"@type" => "GuardedEffect", "value" => 1}]) end,
          fn -> Record.create(guarded, "GuardedEffect", %{"value" => 1}) end,
          fn -> TimeSeries.write_lines(guarded, "GuardedEffect value=1i") end
        ] do
      assert {:error, %Error{reason: :migration_lease_lost}} = operation.()
    end

    assert [] = sql!(scoped, "SELECT FROM schema:types WHERE name = 'StaleEffect'")
    assert [] = sql!(scoped, "SELECT FROM GuardedEffect")
  end

  test "concurrent first acquisitions and expired lease takeovers each have one winner", %{
    conn: conn
  } do
    scoped = fresh_db(conn)

    for generation <- [1, 2] do
      test = self()

      tasks =
        for _ <- 1..4 do
          Task.async(fn ->
            receive do
              :acquire -> send(test, {:acquired, Lease.start(scoped, 10_000)})
            end

            receive do
              :finish -> :ok
            end
          end)
        end

      Enum.each(tasks, fn task -> send(task.pid, :acquire) end)

      results =
        for _ <- tasks do
          assert_receive {:acquired, result}, 10_000
          result
        end

      assert [{:ok, winner}] = Enum.filter(results, &match?({:ok, _}, &1))

      assert 3 ==
               Enum.count(
                 results,
                 &match?({:error, {:shutdown, %Error{reason: :migration_locked}}}, &1)
               )

      assert [%{"generation" => ^generation}] =
               sql!(scoped, "SELECT generation FROM _arcadic_migration_lock")

      :ok = Lease.release(winner)
      Enum.each(tasks, fn task -> send(task.pid, :finish) end)
      Enum.each(tasks, &Task.await/1)
    end
  end

  defmodule FaultHTTP do
    import ExUnit.Assertions

    alias Arcadic.{Conn, TransportError}
    alias Arcadic.Transport.HTTP

    defdelegate commit(conn), to: HTTP
    defdelegate rollback(conn), to: HTTP

    def begin(conn, opts) do
      case :ets.take(faults(conn), :before_begin) do
        [{:before_begin, fault}] -> fault.()
        [] -> :ok
      end

      HTTP.begin(conn, opts)
    end

    def execute(conn, mode, request, opts) do
      send_request = fn -> HTTP.execute(conn, mode, request, opts) end

      with key when not is_nil(key) <- fault_key(conn, request),
           [{^key, fault}] <- :ets.take(faults(conn), key) do
        fault.(send_request)
      else
        _ -> send_request.()
      end
    end

    # Real HTTP transport failure: the socket accepts connections at the TCP
    # layer but never returns an HTTP response or receives live credentials.
    def unanswered_request do
      {:ok, listener} = :gen_tcp.listen(0, ip: {127, 0, 0, 1}, active: false)
      {:ok, port} = :inet.port(listener)

      try do
        conn =
          Conn.new("http://127.0.0.1:#{port}", "fault",
            auth: {"fixture", ""},
            timeout: 50,
            request_timeout: 250
          )

        result = Arcadic.query(conn, "SELECT 1", %{}, language: "sql")
        assert {:error, %TransportError{reason: :timeout}} = result
        result
      after
        :gen_tcp.close(listener)
      end
    end

    defp faults(conn), do: Keyword.fetch!(conn.transport_options, :migration_faults)

    defp fault_key(%Conn{session_id: nil}, %{
           statement: "UPDATE _arcadic_migration_lock SET expires_at = sysdate()" <> _
         }),
         do: :heartbeat

    defp fault_key(_conn, %{
           statement: "UPDATE _arcadic_migrations SET status = :status" <> _,
           params: %{"status" => "done"}
         }),
         do: :finalize

    defp fault_key(_conn, _request), do: nil
  end

  test "transient transport failure retries renewal while the callback is running", %{conn: conn} do
    scoped = fresh_db(conn)
    {faulty, faults} = fault_conn(scoped)
    {task, guarded} = blocked_migration(faulty, 2_000)
    test = self()

    :ets.insert(
      faults,
      {:heartbeat,
       fn _send_request ->
         failure = FaultHTTP.unanswered_request()

         :ets.insert(
           faults,
           {:heartbeat,
            fn send_request ->
              result = send_request.()
              send(test, {:retry_renewal, result})
              result
            end}
         )

         send(test, {:failed_renewal, failure})
         failure
       end}
    )

    assert_receive {:failed_renewal, {:error, %Arcadic.TransportError{}}}, 5_000
    assert_receive {:retry_renewal, {:ok, [%{"count" => 1}]}}, 5_000
    assert :ok = Lease.check(guarded)
    send(task.pid, :continue)
    assert {:ok, 1} = Task.await(task)
  end

  test "a lost finalization response before commit preserves the up_started row", %{conn: conn} do
    scoped = fresh_db(conn)
    {faulty, faults} = fault_conn(scoped)

    :ets.insert(
      faults,
      {:finalize,
       fn send_request ->
         assert {:ok, [%{"count" => 1}]} = send_request.()
         FaultHTTP.unanswered_request()
       end}
    )

    assert {:error, %Arcadic.TransportError{reason: :timeout}} = Migrator.migrate(faulty, [V1])
    assert {:ok, [1]} = Migrator.interrupted(scoped)
    assert [_] = sql!(scoped, "SELECT FROM schema:types WHERE name = 'Account'")
    assert :ok = Migrator.resolve(scoped, 1, :applied)
    assert {:ok, [{1, :up}]} = Migrator.status(scoped, [V1])
  end

  test "resolve refuses a zero-row transition when its marker changed after the read", %{
    conn: conn
  } do
    scoped = fresh_db(conn)

    assert_raise RuntimeError, "up failed", fn ->
      Migrator.migrate(scoped, [InterruptedCallbacks])
    end

    {faulty, faults} = fault_conn(scoped)

    :ets.insert(
      faults,
      {:before_begin,
       fn ->
         assert [%{"count" => 1}] =
                  sql!(scoped, "UPDATE _arcadic_migrations SET generation = generation + 1")
       end}
    )

    assert {:error, %Error{reason: :invalid_state}} = Migrator.resolve(faulty, 12, :not_applied)
    assert {:ok, [12]} = Migrator.interrupted(scoped)
    assert :ok = Migrator.resolve(scoped, 12, :not_applied)
  end

  test "rollback does not run down if the down_started claim matches zero rows", %{conn: conn} do
    scoped = fresh_db(conn)
    assert {:ok, 1} = Migrator.migrate(scoped, [V1])
    {faulty, faults} = fault_conn(scoped)

    :ets.insert(
      faults,
      {:before_begin,
       fn ->
         assert [%{"count" => 1}] =
                  sql!(scoped, "UPDATE _arcadic_migrations SET generation = generation + 1")
       end}
    )

    assert {:error, %Error{reason: :invalid_state}} = Migrator.rollback(faulty, [V1])
    assert {:ok, [{1, :up}]} = Migrator.status(scoped, [V1])
    assert [_] = sql!(scoped, "SELECT FROM schema:types WHERE name = 'Account'")
  end

  defp fault_conn(conn) do
    faults = :ets.new(FaultHTTP, [:public])
    options = Keyword.put(conn.transport_options, :migration_faults, faults)
    {%{conn | transport: FaultHTTP, transport_options: options}, faults}
  end

  defp assert_replayed_in_order(expected) do
    for expected_direction <- expected do
      assert_received {:replayed, direction}
      assert direction == expected_direction
    end

    refute_received {:replayed, _}
  end

  defp await_lease_loss(conn, attempts \\ 100)
  defp await_lease_loss(_conn, 0), do: flunk("migration lease did not expire")

  defp await_lease_loss(conn, attempts) do
    case Lease.check(conn) do
      :ok ->
        Process.sleep(20)
        await_lease_loss(conn, attempts - 1)

      {:error, %Error{reason: :migration_lease_lost}} ->
        :ok
    end
  end

  defp blocked_migration(conn, lease_ms \\ 1_000) do
    table = :ets.new(Guarded, [:named_table, :public])
    test = self()
    :ets.insert(table, {:test, test})
    task = Task.async(fn -> Migrator.migrate(conn, [Guarded], lease_ms: lease_ms) end)
    assert_receive {:inside_migration, _, guarded}, 10_000
    {task, guarded}
  end

  defp fresh_db(conn) do
    db = "arcadic_mig_" <> Base.encode16(:crypto.strong_rand_bytes(5), case: :lower)
    :ok = Server.create_database!(conn, db)
    on_exit(fn -> Server.drop_database(conn, db) end)
    %{conn | database: db}
  end

  defp sql!(conn, statement), do: Arcadic.command!(conn, statement, %{}, language: "sql")

  # An UNLINKED process runs the killer migration (a linked Task would take the TEST
  # process down with it); the monitor must observe exactly :killed — any other exit
  # reason means the crash simulation itself is broken and the test is vacuous.
  defp kill_during_migrate(conn, registry) do
    # spawn_monitor: a bare spawn-then-monitor races a child that dies before the monitor
    # lands (a :noproc DOWN would fail a valid kill scenario).
    {pid, ref} = spawn_monitor(fn -> Migrator.migrate(conn, registry, lease_ms: 1_000) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, :killed} ->
        {:ok, :killed}

      {:DOWN, ^ref, :process, ^pid, reason} ->
        flunk("killer migration exited #{inspect(reason)} instead of :killed")
    after
      30_000 -> flunk("killer migration task did not die")
    end
  end
end

if Code.ensure_loaded?(Arcadic.Transport.Grpc) do
  defmodule Arcadic.Integration.GrpcMigratorTest do
    use ExUnit.Case, async: false

    @moduletag :integration_grpc

    alias Arcadic.{Conn, Migrator, Server}
    alias Arcadic.Integration.MigratorTest.Replayable
    alias Arcadic.Transport.Grpc

    test "gRPC records and reverses a namespaced migration using guarded session writes" do
      grpc_url = System.get_env("ARCADIC_GRPC_TEST_URL") || flunk("set ARCADIC_GRPC_TEST_URL")

      http_url =
        System.get_env("ARCADIC_GRPC_TEST_HTTP_URL") || flunk("set ARCADIC_GRPC_TEST_HTTP_URL")

      pass =
        System.get_env("ARCADIC_GRPC_TEST_PASSWORD") || flunk("set ARCADIC_GRPC_TEST_PASSWORD")

      db = "arcadic_mig_grpc_" <> Base.encode16(:crypto.strong_rand_bytes(5), case: :lower)
      http = Conn.new(http_url, db, auth: {"root", pass})
      :ok = Server.create_database!(http, db)
      on_exit(fn -> Server.drop_database(http, db) end)

      grpc = Conn.new(grpc_url, db, auth: {"root", pass}, transport: Grpc)
      assert {:ok, 1} = Migrator.migrate(grpc, [Replayable], namespace: "grpc_history")
      assert {:ok, [{11, :up}]} = Migrator.status(grpc, [Replayable], namespace: "grpc_history")
      assert {:ok, 1} = Migrator.rollback(grpc, [Replayable], namespace: "grpc_history", to: 0)
      assert {:ok, [{11, :down}]} = Migrator.status(grpc, [Replayable], namespace: "grpc_history")
      assert :ok = Migrator.drop_database(grpc)
      assert {:ok, false} = Server.database_exists?(http, db)
    end
  end
end
