# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.MigratorTest do
  use ExUnit.Case, async: true

  alias Arcadic.{Conn, Error, Migrator}
  alias Arcadic.Migrator.Lease
  alias Arcadic.Transport.Bolt

  defmodule V1 do
    def version, do: 1
  end

  defmodule V2 do
    def version, do: 2
  end

  defmodule Registry do
    use Arcadic.MigrationRegistry
    migrations([V1, V2])
  end

  test "pending migrations exclude applied versions and sort ascending" do
    assert Migrator.pending_migrations([V2, V1], []) == [V1, V2]
    assert Migrator.pending_migrations([V1, V2], [1]) == [V2]
  end

  test "lease checks use the local deadline and fail closed when its table disappears" do
    conn = Conn.new("http://arcade.invalid", "mydb", auth: {"root", "x"})
    table = :ets.new(__MODULE__, [:protected])
    guarded = %{conn | migration_lease: table}
    now = System.monotonic_time(:millisecond)

    :ets.insert(table, {:deadline, now + 10_000})
    assert :ok = Lease.check(guarded)

    :ets.insert(table, {:deadline, now - 1})
    assert {:error, %Error{reason: :migration_lease_lost}} = Lease.check(guarded)

    :ets.delete(table)
    assert {:error, %Error{reason: :migration_lease_lost}} = Lease.check(guarded)
  end

  test "every entry point rejects a session-scoped conn" do
    conn = Conn.new("http://arcade.invalid", "mydb", auth: {"root", "x"})
    tx = %{conn | session_id: "AS-x"}

    assert_raise ArgumentError, ~r/session/, fn -> Migrator.migrate(tx, Registry) end
    assert_raise ArgumentError, ~r/session/, fn -> Migrator.rollback(tx, Registry) end
    assert_raise ArgumentError, ~r/session/, fn -> Migrator.reset(tx, Registry) end
    assert_raise ArgumentError, ~r/session/, fn -> Migrator.status(tx, Registry) end
    assert_raise ArgumentError, ~r/session/, fn -> Migrator.history(tx) end
    assert_raise ArgumentError, ~r/session/, fn -> Migrator.interrupted(tx) end
    assert_raise ArgumentError, ~r/session/, fn -> Migrator.preflight_rollback(tx, Registry) end
    assert_raise ArgumentError, ~r/session/, fn -> Migrator.preflight_drop_database(tx) end
    assert_raise ArgumentError, ~r/session/, fn -> Migrator.drop_database(tx) end
    assert_raise ArgumentError, ~r/session/, fn -> Migrator.resolve(tx, 1, :applied) end
    assert_raise ArgumentError, ~r/session/, fn -> Migrator.baseline(tx, Registry, 1, []) end
  end

  test "database drop requires an admin-capable transport" do
    conn = Conn.new("http://arcade.invalid", "mydb", auth: {"root", "x"})
    bolt = %{conn | transport: Bolt}

    assert {:error, %Error{reason: :not_supported}} = Migrator.preflight_drop_database(bolt)
    assert {:error, %Error{reason: :not_supported}} = Migrator.drop_database(bolt)
  end
end
