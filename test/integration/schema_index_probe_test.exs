# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Integration.SchemaIndexProbeTest do
  use ExUnit.Case, async: false

  @moduletag :integration

  alias Arcadic.{Conn, Error, Server}

  setup_all do
    url = System.get_env("ARCADIC_TEST_URL") || flunk("set ARCADIC_TEST_URL")
    pass = System.get_env("ARCADIC_TEST_PASSWORD") || flunk("set ARCADIC_TEST_PASSWORD")
    db = "arcadic_index_probe_" <> Base.encode16(:crypto.strong_rand_bytes(3), case: :lower)
    conn = Conn.new(url, db, auth: {"root", pass})
    :ok = Server.create_database!(conn, db)
    on_exit(fn -> Server.drop_database(conn, db) end)
    {:ok, conn: conn}
  end

  # ArcadeDB 26.11.1 Issue9237UniqueIsNullTest permits repeated nulls in a UNIQUE index.
  test "probe 10: UNIQUE INDEX and SKIP both allow repeated nulls", %{conn: conn} do
    for {type, strategy} <- [{"ProbeNullIndex", "INDEX"}, {"ProbeNullSkip", "SKIP"}] do
      assert {:ok, _} = sql(conn, "CREATE VERTEX TYPE #{type}")
      assert {:ok, _} = sql(conn, "CREATE PROPERTY #{type}.key_value STRING")

      assert {:ok, _} =
               sql(conn, "CREATE INDEX ON #{type} (key_value) UNIQUE NULL_STRATEGY #{strategy}")

      assert {:ok, [_]} = sql(conn, "INSERT INTO #{type} SET key_value = NULL")
      assert {:ok, [_]} = sql(conn, "INSERT INTO #{type} SET key_value = NULL")
      assert {:ok, [%{"total" => 2}]} = sql(conn, "SELECT count(*) AS total FROM #{type}")

      assert {:ok, [_]} = sql(conn, "INSERT INTO #{type} SET key_value = :key", %{"key" => "one"})

      assert {:error, %Error{reason: :duplicate_key}} =
               sql(conn, "INSERT INTO #{type} SET key_value = :key", %{"key" => "one"})
    end
  end

  # BucketIndexBuilder resolves each @out/@in key as LINK for edge types.
  test "probe 11: a composite UNIQUE edge index combines endpoints and properties", %{conn: conn} do
    assert {:ok, _} = sql(conn, "CREATE VERTEX TYPE ProbeEndpoint")
    assert {:ok, _} = sql(conn, "CREATE PROPERTY ProbeEndpoint.number LONG")

    for number <- 1..3 do
      assert {:ok, [_]} = sql(conn, "INSERT INTO ProbeEndpoint SET number = :n", %{"n" => number})
    end

    for {type, fields, discriminator?} <- [
          {"ProbeKeyed", "`@out`, `@in`, edge_key", false},
          {"ProbeScoped", "`@out`, `@in`, edge_key, discriminator", true}
        ] do
      assert {:ok, _} = sql(conn, "CREATE EDGE TYPE #{type}")
      assert {:ok, _} = sql(conn, "CREATE PROPERTY #{type}.edge_key STRING")
      assert {:ok, _} = sql(conn, "CREATE PROPERTY #{type}.discriminator STRING")

      ddl = sql(conn, "CREATE INDEX ON #{type} (#{fields}) UNIQUE")
      assert match?({:ok, _}, ddl), "edge index DDL result: #{inspect(ddl)}"

      assert {:ok, [_]} = edge(conn, type, 2, "first", "scope")
      duplicate = edge(conn, type, 2, "first", "scope")

      assert match?({:error, %Error{reason: :duplicate_key}}, duplicate),
             "duplicate keyed edge result: #{inspect(duplicate)}"

      assert {:ok, [_]} = edge(conn, type, 3, "first", "scope")
      assert {:ok, [_]} = edge(conn, type, 2, "second", "scope")

      if discriminator? do
        assert {:ok, [_]} = edge(conn, type, 2, "first", "other")
      else
        assert {:error, %Error{reason: :duplicate_key}} =
                 edge(conn, type, 2, "first", "other")
      end
    end
  end

  defp edge(conn, type, to, key, scope) do
    sql(
      conn,
      """
      CREATE EDGE #{type}
      FROM (SELECT FROM ProbeEndpoint WHERE number = 1)
      TO (SELECT FROM ProbeEndpoint WHERE number = :to)
      SET edge_key = :key, discriminator = :scope
      """,
      %{"to" => to, "key" => key, "scope" => scope}
    )
  end

  defp sql(conn, statement, params \\ %{}),
    do: Arcadic.command(conn, statement, params, language: "sql")
end
