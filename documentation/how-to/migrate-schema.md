<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Run and recover migrations

Use `Arcadic.Migrator` to apply versioned changes, reverse a range, or adopt
a verified schema. Connect to the target database over HTTP or gRPC outside
an existing transaction.

## Apply a history

Define a migration for each version. Use the supplied connection for synchronous
queries and commands with eager results. Declare a migration schema-only if both
directions can safely replay after any partial attempt.

```elixir
defmodule MyApp.Migrations.V1 do
  @behaviour Arcadic.Migration

  @impl true
  def version, do: 1

  @impl true
  def schema_only?, do: true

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

{:ok, 1} = Arcadic.Migrator.migrate(conn, [MyApp.Migrations.V1])
```

A registry module also works. In a release, ship trusted `.exs` files in
`priv` and load them with `Arcadic.MigrationSource.load/1`.

```elixir
dir = Path.join(to_string(:code.priv_dir(:my_app)), "migrations")
{:ok, modules} = Arcadic.MigrationSource.load(dir)
{:ok, _} = Arcadic.Migrator.migrate(conn, modules, namespace: "accounts")
```

Use the same namespace for subsequent operations on that history. The
database-wide lease serializes operations across namespaces. See
`Arcadic.Migrator` for lease, ledger upgrade, and status behavior.

## Roll back or adopt a schema

Use `rollback/3` with `to: version` to reverse newer migrations. Use `to: 0`
to reverse the whole unbaselined history. Implement
`c:Arcadic.Migration.preflight_down/1` for any reversal that depends on
existing data or schema. All selected preflights run before any reversal.
For schema-only migrations, account for schema objects the interrupted
attempt may already have removed.

To adopt an existing schema, call `Arcadic.Migrator.baseline/4` with the
version that matches it. Run your live schema check in the `:verify` callback
so the check and recording use the same lease. Verify any data effects
separately and pass their versions in `:assert_applied`. The resulting
floor prevents reversing the adopted history.

## Recover an interrupted attempt

ArcadeDB preserves some effects, including DDL, across a failed or rolled-back
session. For a schema-only version the migrator replays the marked direction.
For other versions, use `Arcadic.Migrator.interrupted/1` to find the marker.
Inspect the actual schema and data and reconcile any partial effects. Record
`:applied` if the migration's effects are present, or `:not_applied` if absent.

```elixir
{:ok, [version]} = Arcadic.Migrator.interrupted(conn)
:ok = Arcadic.Migrator.resolve(conn, version, :applied)
```
