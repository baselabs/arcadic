<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Run and recover migrations

Use `Arcadic.Migrator` to apply ordered schema changes and recover a migration
whose execution stopped before its outcome was recorded. Run one migrator per
database at deploy time, using a connection outside an existing transaction.

```elixir
defmodule MyApp.Migrations.V1 do
  @behaviour Arcadic.Migration

  @impl true
  def version, do: 1

  @impl true
  def up(conn) do
    Arcadic.command!(conn, "CREATE VERTEX TYPE User IF NOT EXISTS", %{}, language: "sql")
    :ok
  end

  @impl true
  def down(conn) do
    Arcadic.command!(conn, "DROP TYPE User IF EXISTS", %{}, language: "sql")
    :ok
  end
end

defmodule MyApp.Migrations do
  use Arcadic.MigrationRegistry
  migrations [MyApp.Migrations.V1]
end

{:ok, _count} = Arcadic.Migrator.migrate(conn, MyApp.Migrations)
```

ArcadeDB session rollback discards transactional writes and preserves DDL.
The migrator records `up_started` or `down_started` before each attempt in
`_arcadic_migrations`. Only `:ok` from the migration finalizes the attempt.
An error or process exit leaves the marker for recovery.

If an operation returns `:interrupted_migration`, list the marked versions and
inspect the actual schema and data. Record `:applied` if the migration is in
effect or `:not_applied` if it is absent. Reconcile a partial state before
recording either outcome.

```elixir
{:ok, versions} = Arcadic.Migrator.interrupted(conn)
:ok = Arcadic.Migrator.resolve(conn, version, :applied)
```

Use `Arcadic.Migrator.status/2` to inspect recorded state and see the module
reference for rollback and reset.
