# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Integration.HTTPNDJSONTest do
  use ExUnit.Case, async: false
  @moduletag :integration

  alias Arcadic.{Error, Server, TransportError}
  alias Arcadic.Transport.HTTP

  @start [:arcadic, :query_stream, :start]
  @stop [:arcadic, :query_stream, :stop]
  @statement "SELECT i FROM Sample ORDER BY i"

  setup_all do
    url = System.get_env("ARCADIC_TEST_URL") || flunk("set ARCADIC_TEST_URL")
    pass = System.get_env("ARCADIC_TEST_PASSWORD") || flunk("set ARCADIC_TEST_PASSWORD")
    db = "http_ndjson_it_" <> Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)
    conn = Arcadic.connect(url, db, auth: {"root", pass})
    :ok = Server.create_database!(conn, db)
    on_exit(fn -> Server.drop_database(conn, db) end)

    Arcadic.command!(conn, "CREATE VERTEX TYPE Sample", %{}, language: "sql")

    for i <- 1..8 do
      Arcadic.command!(conn, "INSERT INTO Sample SET i = :value", %{"value" => i},
        language: "sql"
      )
    end

    {:ok, conn: conn}
  end

  test "SQL and Cypher preserve ordering and statement limits with bound params", %{conn: conn} do
    sql = "SELECT i FROM Sample WHERE i > :floor ORDER BY i DESC LIMIT 2"
    cypher = "MATCH (s:Sample) WHERE s.i > $floor RETURN s.i AS i ORDER BY i DESC LIMIT 2"

    for {statement, language} <- [{sql, "sql"}, {cypher, "cypher"}] do
      assert {:ok, events} =
               Arcadic.query_events(conn, statement, %{"floor" => 3},
                 language: language,
                 request_id: "query-events-read"
               )

      assert [
               {:row, %{"i" => 8}},
               {:row, %{"i" => 7}},
               {:done, %{returned: 2, truncated: false}}
             ] = Enum.to_list(events)
    end
  end

  test "reports zero rows and explicit response truncation", %{conn: conn} do
    watch_stream()

    assert [{:done, %{limit: 2, returned: 0, truncated: false}}] =
             conn
             |> stream("SELECT i FROM Sample WHERE i < 0", limit: 2)
             |> Enum.to_list()

    assert_stopped(:ok, 0)

    assert [
             {:row, %{"i" => 1}},
             {:row, %{"i" => 2}},
             {:done, %{limit: 2, returned: 2, truncated: true}}
           ] = conn |> stream(@statement, limit: 2) |> Enum.to_list()

    assert_stopped(:ok, 2)
  end

  # ArcadeDB 26.11.1 refuses a streamed write with its generic pre-execution refusal, the
  # same class it uses for malformed parameters, so the client reports the 400 unclassified.
  test "the read endpoint rejects a write before it takes effect", %{conn: conn} do
    assert [{:error, %Error{reason: :server_error, http_status: 400}}] =
             conn |> stream("INSERT INTO Sample SET i = 100") |> Enum.to_list()

    assert [] == Arcadic.query!(conn, "SELECT i FROM Sample WHERE i = 100", %{}, language: "sql")
  end

  test "the server's hard result ceiling reports an error after rows", %{conn: conn} do
    key = "arcadedb.server.httpQueryMaxResultRows"

    previous =
      Enum.find_value(Server.info!(conn, mode: :default)["settings"], fn
        %{"key" => ^key, "value" => value} -> value
        _ -> nil
      end) || flunk("server result ceiling setting is absent")

    Server.set_server_setting!(conn, key, "2")

    try do
      assert [
               {:row, %{"i" => 1}},
               {:row, %{"i" => 2}},
               {:error, %Error{reason: :resource_exhausted, http_status: 413, detail: nil}}
             ] = conn |> stream(@statement, limit: 8) |> Enum.to_list()
    after
      Server.set_server_setting!(conn, key, to_string(previous))
    end
  end

  test "reads its own session writes and refuses foreign and expired enumeration", %{conn: conn} do
    # Its own type: the committed row must not reach the shared Sample reads.
    Arcadic.command!(conn, "CREATE VERTEX TYPE SessionSample IF NOT EXISTS", %{}, language: "sql")

    assert {:ok, events} =
             Arcadic.transaction(conn, fn tx ->
               Arcadic.command!(tx, "INSERT INTO SessionSample SET i = 101", %{}, language: "sql")
               events = stream(tx, "SELECT i FROM SessionSample WHERE i = 101")

               assert [
                        {:error, %Error{reason: :transaction_unsupported}}
                      ] = Task.await(Task.async(fn -> Enum.to_list(events) end))

               assert [{:row, %{"i" => 101}}, {:done, %{returned: 1}}] = Enum.to_list(events)
               events
             end)

    assert [{:error, %Error{reason: :transaction_unsupported}}] = Enum.to_list(events)
  end

  test "a server-expired session fails instead of reading outside the transaction", %{conn: conn} do
    assert {:error, :expired_session} =
             Arcadic.transaction(conn, fn tx ->
               assert :ok = HTTP.rollback(tx)

               assert [
                        {:error,
                         %Error{reason: :transaction_error, http_status: 404, detail: nil}}
                      ] =
                        tx |> stream(@statement) |> Enum.to_list()

               Arcadic.rollback(tx, :expired_session)
             end)
  end

  test "halt and reducer failure close the reader and count only delivered rows", %{conn: conn} do
    watch_stream()

    assert [{:row, _}] = conn |> stream(@statement) |> Enum.take(1)
    assert_stopped(:halted)

    assert_raise RuntimeError, "reducer failed", fn ->
      conn |> stream(@statement) |> Enum.each(fn _ -> raise "reducer failed" end)
    end

    assert_stopped(:consumer_failed)
  end

  test "a killed enumerator closes its reader without waiting for a pull", %{conn: conn} do
    watch_stream()
    test = self()

    owner =
      spawn(fn ->
        conn
        |> stream(@statement)
        |> Enum.each(fn event ->
          send(test, {:delivered, event})

          receive do
            :resume -> :ok
          end
        end)
      end)

    try do
      assert_receive {:delivered, {:row, _}}, 5_000
      Process.exit(owner, :kill)
      assert_stopped(:halted)
    after
      Process.exit(owner, :kill)
    end
  end

  test "wall time closes a suspended reader and returns one timeout on resume", %{conn: conn} do
    watch_stream()
    events = stream(conn, @statement, request_timeout: 2_000)
    assert {:suspended, [{:row, _}], resume} = suspend_after_row(events)

    assert_receive {@start, worker, _, _}, 5_000
    assert_receive {@stop, ^worker, %{row_count: 1}, %{reason: :timeout}}, 5_000

    assert {:done, [{:error, %TransportError{reason: :timeout}}]} = resume.({:cont, []})
    refute_received {@stop, ^worker, _, _}
  end

  test "leaving a transaction closes a suspended reader before commit", %{conn: conn} do
    watch_stream()

    assert {:ok, resume} =
             Arcadic.transaction(conn, fn tx ->
               assert {:suspended, [{:row, _}], resume} =
                        suspend_after_row(stream(tx, @statement))

               resume
             end)

    assert_stopped(:halted)

    assert {:done, [{:error, %Error{reason: :transaction_unsupported}}]} = resume.({:cont, []})
  end

  defp stream(conn, statement, opts \\ []) do
    {:ok, stream} =
      Arcadic.query_events(conn, statement, %{}, Keyword.put(opts, :language, "sql"))

    stream
  end

  defp suspend_after_row(events) do
    Enumerable.reduce(events, {:cont, []}, fn
      {:row, _} = event, acc -> {:suspend, [event | acc]}
      terminal, acc -> {:cont, [terminal | acc]}
    end)
  end

  defp watch_stream do
    test = self()
    handler = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach_many(
        handler,
        [@start, @stop],
        fn event, measurements, metadata, pid ->
          send(pid, {event, self(), measurements, metadata})
        end,
        test
      )

    on_exit(fn -> :telemetry.detach(handler) end)
  end

  defp assert_stopped(reason, count \\ 1) do
    assert_receive {@start, worker, _, %{operation: :query_events, mode: :read}}, 5_000

    assert_receive {@stop, ^worker, %{row_count: ^count, duration: duration}, %{reason: ^reason}},
                   5_000

    assert duration >= 0
    monitor = Process.monitor(worker)
    assert_receive {:DOWN, ^monitor, :process, ^worker, _}, 5_000
    refute_received {@stop, ^worker, _, _}
  end
end
