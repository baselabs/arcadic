# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Integration.ClientTest do
  use ExUnit.Case, async: false
  @moduletag :integration

  alias Arcadic.{Conn, Error, Server}

  setup_all do
    url =
      System.get_env("ARCADIC_TEST_URL") ||
        flunk("set ARCADIC_TEST_URL to a live ArcadeDB base url")

    pass = System.get_env("ARCADIC_TEST_PASSWORD") || flunk("set ARCADIC_TEST_PASSWORD")
    admin = Conn.new(url, "arcadic_it", auth: {"root", pass})

    # Fresh database per run (zero-config: no transport_options, so Req's default pool).
    _ = Server.drop_database(admin, "arcadic_it")
    :ok = Server.create_database!(admin, "arcadic_it")
    on_exit(fn -> Server.drop_database(admin, "arcadic_it") end)

    {:ok, conn: admin}
  end

  test "zero-config pool: connect with only auth completes a request", %{conn: conn} do
    assert {:ok, [%{"one" => 1}]} = Arcadic.query(conn, "RETURN 1 AS one")
  end

  test "create → read a node with bound params", %{conn: conn} do
    {:ok, [row]} =
      Arcadic.command(conn, "CREATE (u:User {id:$id, name:$name}) RETURN u", %{
        "id" => "u1",
        "name" => "Jo"
      })

    assert row["@rid"]
    assert row["k"] == nil

    assert {:ok, [%{"n" => "Jo"}]} =
             Arcadic.query(conn, "MATCH (u:User {id:$id}) RETURN u.name AS n", %{"id" => "u1"})
  end

  test "the HTTP graph serializer returns vertices and edges through the query facade", %{
    conn: conn
  } do
    Arcadic.command!(conn, "CREATE VERTEX TYPE GraphNode", %{}, language: "sql")
    Arcadic.command!(conn, "CREATE EDGE TYPE GraphLink", %{}, language: "sql")

    Arcadic.command!(
      conn,
      "CREATE (a:GraphNode {name: 'start'})-[:GraphLink]->(b:GraphNode {name: 'end'})"
    )

    statement = "MATCH (a:GraphNode)-[e:GraphLink]->(b:GraphNode) RETURN a, e, b"

    assert {:ok, %{vertices: vertices, edges: [edge]}} =
             Arcadic.query(conn, statement, %{}, serializer: "graph")

    assert Enum.sort(Enum.map(vertices, & &1["p"]["name"])) == ["end", "start"]
    assert edge["t"] == "GraphLink"

    assert {:ok, %{vertices: [_, _], edges: [^edge]}, %Conn{}} =
             Arcadic.query_bookmarked(conn, statement, %{}, serializer: "graph")
  end

  test "MERGE is idempotent (replay yields one node)", %{conn: conn} do
    for _ <- 1..3, do: Arcadic.command!(conn, "MERGE (u:User {id:$id})", %{"id" => "m1"})

    assert {:ok, [%{"c" => 1}]} =
             Arcadic.query(conn, "MATCH (u:User {id:$id}) RETURN count(u) AS c", %{"id" => "m1"})
  end

  test "/query rejects a non-idempotent statement", %{conn: conn} do
    assert {:error, %Error{reason: :not_idempotent}} = Arcadic.query(conn, "CREATE (n:Nope)")
  end

  test "a read inside a transaction sees the transaction's uncommitted write", %{conn: conn} do
    {:ok, seen} =
      Arcadic.transaction(conn, fn tx ->
        Arcadic.command!(tx, "CREATE (u:TxUser {id:$id})", %{"id" => "tx1"})

        {:ok, [%{"c" => c}]} =
          Arcadic.query(tx, "MATCH (u:TxUser {id:$id}) RETURN count(u) AS c", %{"id" => "tx1"})

        c
      end)

    assert seen == 1
  end

  test "rollback discards the write", %{conn: conn} do
    {:error, :abort} =
      Arcadic.transaction(conn, fn tx ->
        Arcadic.command!(tx, "CREATE (u:RbUser {id:$id})", %{"id" => "rb1"})
        Arcadic.rollback(tx, :abort)
      end)

    assert {:ok, [%{"c" => 0}]} =
             Arcadic.query(conn, "MATCH (u:RbUser {id:$id}) RETURN count(u) AS c", %{
               "id" => "rb1"
             })
  end

  test "HTTP bulk ingest refuses a session and leaves no record after rollback", %{conn: conn} do
    Arcadic.command!(conn, "CREATE VERTEX TYPE SessionBatch", %{}, language: "sql")

    result =
      Arcadic.transaction(conn, fn tx ->
        ingest =
          Arcadic.Bulk.ingest(tx, [
            %{"@type" => "vertex", "@class" => "SessionBatch", "@id" => "a"}
          ])

        Arcadic.rollback(tx, ingest)
      end)

    assert {:ok, [%{"n" => 0}]} =
             Arcadic.query(conn, "SELECT count(*) AS n FROM SessionBatch", %{}, language: "sql")

    assert {:error, {:error, %Error{reason: :transaction_unsupported}}} = result
  end

  test "HTTP bulk ingest reports a persisted prefix when a later record fails", %{conn: conn} do
    Arcadic.command!(conn, "CREATE VERTEX TYPE PartialBatch", %{}, language: "sql")
    Arcadic.command!(conn, "CREATE EDGE TYPE PartialLink", %{}, language: "sql")

    assert {:error, %Error{http_status: 400} = error} =
             Arcadic.Bulk.ingest(
               conn,
               [
                 %{"@type" => "vertex", "@class" => "PartialBatch", "@id" => "a"},
                 %{"@type" => "vertex", "@class" => "PartialBatch", "@id" => "b"},
                 %{
                   "@type" => "edge",
                   "@class" => "PartialLink",
                   "@from" => "a",
                   "@to" => "missing"
                 }
               ],
               commit_every: 1
             )

    assert Map.get(error, :batch_progress) == %{
             partial_commit: true,
             vertices_created: 2,
             edges_created: 0
           }

    assert {:ok, [%{"n" => 2}]} =
             Arcadic.query(conn, "SELECT count(*) AS n FROM PartialBatch", %{}, language: "sql")
  end
end
