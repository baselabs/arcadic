# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Transport.HTTPTest do
  use ExUnit.Case, async: true
  alias Arcadic.{Conn, Error, Transaction, TransportError}
  alias Arcadic.Transport.HTTP

  defp conn(overrides \\ %{}) do
    base =
      Conn.new("http://arcade.invalid", "mydb",
        auth: {"root", "sekret"},
        transport_options: [plug: {Req.Test, __MODULE__}]
      )

    Map.merge(base, overrides)
  end

  defp req(%Conn{} = c, mode, request, opts \\ []), do: HTTP.execute(c, mode, request, opts)

  defp cypher(stmt, params \\ %{}), do: %{statement: stmt, params: params, language: "cypher"}

  test ":read routes to /api/v1/query/<db>; :write routes to /api/v1/command/<db>" do
    Req.Test.stub(__MODULE__, fn conn ->
      send(self(), {:path, conn.request_path})
      Req.Test.json(conn, %{"result" => []})
    end)

    req(conn(), :read, cypher("MATCH (n) RETURN n"))
    assert_received {:path, "/api/v1/query/mydb"}

    req(conn(), :write, cypher("CREATE (n)"))
    assert_received {:path, "/api/v1/command/mydb"}
  end

  test "builds the body: language default, params only when present, opts passthrough" do
    Req.Test.stub(__MODULE__, fn conn ->
      raw = Req.Test.raw_body(conn)
      send(self(), {:body, Jason.decode!(raw)})
      Req.Test.json(conn, %{"result" => []})
    end)

    req(conn(), :write, cypher("CREATE (n {k:$k})", %{"k" => "v"}),
      limit: 10,
      serializer: "graph",
      retries: 3
    )

    assert_received {:body, body}
    assert body["language"] == "cypher"
    assert body["command"] == "CREATE (n {k:$k})"
    assert body["params"] == %{"k" => "v"}
    assert body["limit"] == 10
    assert body["serializer"] == "graph"
    assert body["retries"] == 3
  end

  test "omits params when empty" do
    Req.Test.stub(__MODULE__, fn conn ->
      raw = Req.Test.raw_body(conn)
      send(self(), {:body, Jason.decode!(raw)})
      Req.Test.json(conn, %{"result" => []})
    end)

    req(conn(), :read, cypher("MATCH (n) RETURN n"))
    assert_received {:body, body}
    refute Map.has_key?(body, "params")
  end

  test "sends basic auth; echoes the session header only when session_id is set" do
    Req.Test.stub(__MODULE__, fn conn ->
      send(self(), {:headers, conn.req_headers})
      Req.Test.json(conn, %{"result" => []})
    end)

    req(conn(), :read, cypher("MATCH (n) RETURN n"))
    assert_received {:headers, h1}
    assert {"authorization", "Basic " <> b64} = List.keyfind(h1, "authorization", 0)
    assert Base.decode64!(b64) == "root:sekret"
    refute List.keyfind(h1, "arcadedb-session-id", 0)

    req(conn(%{session_id: "AS-9"}), :read, cypher("MATCH (n) RETURN n"))
    assert_received {:headers, h2}
    assert {"arcadedb-session-id", "AS-9"} = List.keyfind(h2, "arcadedb-session-id", 0)
  end

  describe "redirect responses" do
    setup do
      Req.Test.stub(__MODULE__, fn plug ->
        send(self(), {:request, plug.method, plug.host, plug.request_path})

        case plug.request_path do
          "/redirected" ->
            Plug.Conn.send_resp(plug, 204, "")

          _ ->
            plug
            |> Plug.Conn.put_resp_header("location", "http://other.invalid/redirected")
            |> Plug.Conn.put_resp_header("arcadedb-session-id", "session-fixture")
            |> Plug.Conn.put_resp_content_type("application/json")
            |> Plug.Conn.send_resp(307, "session-fixture root:sekret")
        end
      end)

      %{session_conn: conn(%{session_id: "session-fixture"})}
    end

    test "a session begin refuses a redirect" do
      assert_redirect(Transaction.begin(conn()), "POST", "/api/v1/begin/mydb")
    end

    test "session commands and queries refuse redirects", %{session_conn: tx} do
      assert_redirect(Arcadic.command(tx, "CREATE (n)"), "POST", "/api/v1/command/mydb")
      assert_redirect(Arcadic.query(tx, "RETURN 1"), "POST", "/api/v1/query/mydb")
    end

    test "session commit and rollback refuse redirects", %{session_conn: tx} do
      assert_redirect(Transaction.commit(tx), "POST", "/api/v1/commit/mydb")
      assert_redirect(Transaction.rollback(tx), "POST", "/api/v1/rollback/mydb")
    end

    test "a non-session query refuses a redirect without failing over" do
      c = conn(%{hosts: ["http://backup.invalid"]})
      assert_redirect(Arcadic.query(c, "RETURN 1"), "POST", "/api/v1/query/mydb")
    end

    test "batch ingest and time-series writes refuse redirects", %{session_conn: tx} do
      assert_redirect(HTTP.batch_ingest(conn(), "{}\n", []), "POST", "/api/v1/batch/mydb")
      assert_redirect(HTTP.ts_write(tx, "metric value=1", []), "POST", "/api/v1/ts/mydb/write")
    end

    test "GET requests and probes refuse redirects", %{session_conn: tx} do
      assert_redirect(HTTP.server_get(tx, "/api/v1/server"), "GET", "/api/v1/server")
      assert_redirect(HTTP.ready?(tx), "GET", "/api/v1/ready")
      assert_redirect(HTTP.health?(tx), "GET", "/api/v1/health")
    end
  end

  defp assert_redirect(result, method, path) do
    assert_received {:request, ^method, "arcade.invalid", ^path}
    refute_received {:request, _, _, _}

    error = %Error{reason: :http_redirect, http_status: 307, message: "HTTP redirect refused"}
    assert result == {:error, error}
  end

  test "normalizes a success body (strips @props)" do
    Req.Test.stub(__MODULE__, fn conn ->
      Req.Test.json(conn, %{"result" => [%{"c" => 1, "@props" => "c:3"}]})
    end)

    assert {:ok, [%{"c" => 1}]} = req(conn(), :read, cypher("RETURN 1 AS c"))
  end

  test "a 2xx with an empty (non-map) body is a no-result success, not a crash" do
    # Req leaves an empty response body as "" — clause 1 of handle_result must not
    # hand a non-map to Result.normalize (FunctionClauseError); it degrades to {:ok, []}.
    Req.Test.stub(__MODULE__, fn conn -> Plug.Conn.send_resp(conn, 200, "") end)
    assert {:ok, []} = req(conn(), :write, cypher("CREATE (n)"))
  end

  test "maps a 500 error body to a typed Arcadic.Error" do
    Req.Test.stub(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_status(500)
      |> Req.Test.json(%{
        "error" => "boom",
        "detail" => "line 1",
        "exception" => "com.arcadedb.exception.CommandParsingException"
      })
    end)

    assert {:error, %Error{reason: :parse_error, http_status: 500}} =
             req(conn(), :write, cypher("MATCHX"))
  end

  test "maps a transport failure to Arcadic.TransportError" do
    Req.Test.stub(__MODULE__, fn conn -> Req.Test.transport_error(conn, :econnrefused) end)

    assert {:error, %TransportError{reason: :econnrefused}} =
             req(conn(), :read, cypher("RETURN 1"))
  end

  test "explain/3 posts to /command and returns the plan envelope" do
    Req.Test.stub(__MODULE__, fn c ->
      send(self(), {:path, c.request_path})

      Req.Test.json(c, %{
        "result" => [],
        "explain" => "+ FETCH FROM TYPE Person ()",
        "explainPlan" => %{"type" => "QueryExecutionPlan"}
      })
    end)

    req = %{statement: "EXPLAIN SELECT FROM Person", params: %{}, language: "sql"}

    assert {:ok,
            %{
              plan: "+ FETCH FROM TYPE Person ()",
              plan_tree: %{"type" => "QueryExecutionPlan"},
              rows: []
            }} =
             HTTP.explain(conn(), req, [])

    assert_received {:path, "/api/v1/command/mydb"}
  end

  test "explain/3 maps a server error to Arcadic.Error" do
    Req.Test.stub(__MODULE__, fn c ->
      c
      |> Plug.Conn.put_status(400)
      |> Req.Test.json(%{
        "error" => "boom",
        "exception" => "com.arcadedb.query.sql.parser.ParseException"
      })
    end)

    req = %{statement: "EXPLAIN nonsense", params: %{}, language: "sql"}

    assert {:error, %Error{reason: :parse_error}} =
             HTTP.explain(conn(), req, [])
  end

  describe "execute_with_index/4 (S10 G14a)" do
    setup do
      %{
        conn:
          Conn.new("http://arcade.invalid", "mydb",
            auth: {"root", "x"},
            transport_options: [plug: {Req.Test, __MODULE__}]
          )
      }
    end

    test "captures the X-ArcadeDB-Commit-Index response header as an integer", %{conn: conn} do
      Req.Test.stub(__MODULE__, fn c ->
        c
        |> Plug.Conn.put_resp_header("x-arcadedb-commit-index", "128")
        |> Req.Test.json(%{"result" => [%{"n" => 1}]})
      end)

      assert {:ok, [%{"n" => 1}], 128} =
               HTTP.execute_with_index(
                 conn,
                 :read,
                 %{statement: "SELECT 1", params: %{}, language: "sql"},
                 []
               )
    end

    test "returns index nil when the response header is absent (single-server)", %{conn: conn} do
      Req.Test.stub(__MODULE__, fn c -> Req.Test.json(c, %{"result" => []}) end)

      assert {:ok, [], nil} =
               HTTP.execute_with_index(
                 conn,
                 :read,
                 %{statement: "SELECT 1", params: %{}, language: "sql"},
                 []
               )
    end

    test "a malformed commit-index header is ignored value-free (nil), never raised", %{
      conn: conn
    } do
      Req.Test.stub(__MODULE__, fn c ->
        c
        |> Plug.Conn.put_resp_header("x-arcadedb-commit-index", "not-a-number")
        |> Req.Test.json(%{"result" => []})
      end)

      assert {:ok, [], nil} =
               HTTP.execute_with_index(
                 conn,
                 :read,
                 %{statement: "SELECT 1", params: %{}, language: "sql"},
                 []
               )
    end

    test "an error response propagates as {:error, _} (no index tuple)", %{conn: conn} do
      Req.Test.stub(__MODULE__, fn c ->
        c
        |> Plug.Conn.put_status(500)
        |> Req.Test.json(%{
          "error" => "boom",
          "exception" => "com.arcadedb.exception.TransactionException"
        })
      end)

      assert {:error, %Error{reason: :transaction_error}} =
               HTTP.execute_with_index(
                 conn,
                 :write,
                 %{statement: "CREATE (n)", params: %{}, language: "cypher"},
                 []
               )
    end
  end
end
