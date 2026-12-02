# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Integration.MigratorTest do
  use ExUnit.Case, async: false
  @moduletag :integration
  alias Arcadic.{Conn, Error, Migrator, Server}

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
      send(test, {:inside_migration, self()})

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
      Arcadic.command!(conn, "CREATE DOCUMENT TYPE ReplayableEffect IF NOT EXISTS", %{},
        language: "sql"
      )
      :ok
    end

    @impl true
    def down(conn) do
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
    task = blocked_migration(scoped)

    Process.sleep(1_200)

    assert {:error, %Error{reason: :migration_locked}} =
             Migrator.migrate(scoped, [V1], namespace: "another_stream")

    send(task.pid, :continue)
    assert {:ok, 1} = Task.await(task)
    assert {:ok, 1} = Migrator.migrate(scoped, [V1], namespace: "another_stream")
  end

  test "a lost fencing token stops the next callback statement and preserves the marker", %{
    conn: conn
  } do
    scoped = fresh_db(conn)
    task = blocked_migration(scoped)

    assert [%{"count" => 1}] =
             sql!(scoped, "UPDATE _arcadic_migration_lock SET generation = generation + 1")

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
    assert {:error, :has_data} = Migrator.rollback(scoped, modules, to: 0)
    assert {:ok, [{1, :up}, {2, :up}]} = Migrator.status(scoped, modules)
    assert [_] = sql!(scoped, "SELECT FROM schema:types WHERE name = 'Ledger'")

    assert {:ok, 1} = Migrator.rollback(scoped, modules, to: 1)
    assert {:ok, [{1, :up}, {2, :down}]} = Migrator.status(scoped, modules)
  end

  test "baseline requires data assertions and sets the rollback floor for its stream", %{conn: conn} do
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
             Migrator.rollback(scoped, modules, 1)

    assert {:error, %Error{reason: :rollback_floor}} = Migrator.reset(scoped, modules)
  end

  test "baseline verification runs under the lease and refuses all records on failure", %{conn: conn} do
    scoped = fresh_db(conn)

    verify = fn guarded ->
      assert {:error, %Error{reason: :migration_locked}} = Migrator.interrupted(scoped)
      assert [] = sql!(guarded, "SELECT FROM schema:types WHERE name = 'ReplayableEffect'")
      {:error, :schema_mismatch}
    end

    assert {:error, :schema_mismatch} =
             Migrator.baseline(scoped, [Replayable], 11, verify: verify)

    assert [] = sql!(scoped, "SELECT FROM _arcadic_migrations")
  end

  test "a failed baseline insert rolls back earlier versions and the floor", %{conn: conn} do
    scoped = fresh_db(conn)
    assert {:ok, [{1, :down}, {2, :down}]} = Migrator.status(scoped, Registry)
    sql!(scoped, "ALTER PROPERTY _arcadic_migrations.version MAX 1")

    assert {:error, %Error{}} = Migrator.baseline(scoped, Registry, 2, assert_applied: [1, 2])
    assert [] = sql!(scoped, "SELECT FROM _arcadic_migrations")
  end

  test "a failed guarded finalization cannot overwrite a changed ledger marker", %{conn: conn} do
    scoped = fresh_db(conn)
    task = blocked_migration(scoped)
    sql!(scoped, "UPDATE _arcadic_migrations SET generation = generation + 1 WHERE version = 10")

    send(task.pid, :continue)
    assert {:error, %Error{reason: :invalid_state}} = Task.await(task)
    assert {:ok, [10]} = Migrator.interrupted(scoped)
  end

  defp blocked_migration(conn) do
    table = :ets.new(Guarded, [:named_table, :public])
    test = self()
    :ets.insert(table, {:test, test})
    task = Task.async(fn -> Migrator.migrate(conn, [Guarded], lease_ms: 1_000) end)
    assert_receive {:inside_migration, _}, 10_000
    task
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
    end
  end
end
