# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Transport.HTTP.NDJSONTest do
  use ExUnit.Case, async: true

  alias Arcadic.Error
  alias Arcadic.Transport.{Bolt, Grpc}
  alias Arcadic.Transport.HTTP.{NDJSON, QueryReader}

  @headers [{"content-type", "application/x-ndjson"}]
  @row ~s({"record":{"text":"é雪","@rid":"#1:0","@props":"ignored"}})
  @stats ~s({"stats":{"limit":1,"returned":1,"truncated":false}})
  @hard_cap ~s({"error":{"status":413,"exception":"com.arcadedb.server.http.ResultSetTooLargeException","message":"private"}})

  test "every byte boundary preserves UTF-8 and LF framing, including CRLF and keepalives" do
    body = "\n\r\n" <> @row <> "\r\n\n" <> @stats <> "\n"

    for offset <- 0..byte_size(body) do
      <<left::binary-size(^offset), right::binary>> = body

      assert events([left, right]) == [
               {:row, %{"text" => "é雪", "@rid" => "#1:0"}},
               {:done, %{limit: 1, returned: 1, truncated: false}}
             ]
    end

    assert events(Enum.map(:binary.bin_to_list(body), &<<&1>>)) == events([body])
  end

  test "a success trailer requires clean HTTP completion" do
    state = NDJSON.new(1024, nil)
    state = NDJSON.headers(state, 200, @headers)
    state = NDJSON.data(state, @row <> "\n" <> @stats <> "\n")

    assert {{:row, _}, state} = NDJSON.next(state)
    assert {:more, state} = NDJSON.next(state)

    assert {{:done, %{returned: 1}}, _} = state |> NDJSON.end_of_body(:done) |> NDJSON.next()

    assert {{:error, %Error{reason: :stream_incomplete}}, _} =
             state |> NDJSON.end_of_body(:closed) |> NDJSON.next()
  end

  test "missing and malformed terminals each yield one error" do
    assert [{:row, _}, {:error, %Error{reason: :stream_incomplete}}] = events([@row <> "\n"])

    assert [{:row, _}, {:error, %Error{reason: :stream_incomplete}}] =
             events([@row <> "\n", @stats])

    for invalid <- [
          @stats <> "\n" <> @stats,
          @stats <> "\n" <> @row,
          @hard_cap <> "\n" <> @hard_cap,
          ~s({"stats":{"limit":1,"returned":2,"truncated":false}}),
          ~s({"stats":{"limit":3,"returned":1,"truncated":true}}),
          ~s({"record":[]}),
          ~s({"record":{},"stats":{}}),
          "{"
        ] do
      assert [{:row, _}, {:error, %Error{reason: :unexpected_response}}] =
               events([@row <> "\n", invalid <> "\n"])
    end
  end

  test "distinguishes buffered success, bad media type, and HTTP refusals" do
    assert [{:error, %Error{reason: :not_supported}}] =
             events(["{}"], 200, [{"content-type", "application/json; charset=UTF-8"}])

    for headers <- [
          [],
          [{"content-type", "application/x-ndjson-lookalike"}],
          @headers ++ @headers,
          [{"content-encoding", "gzip"} | @headers]
        ] do
      assert [{:error, %Error{reason: :unexpected_response}}] = events(["{}"], 200, headers)
    end

    assert [{:error, %Error{reason: :unauthorized, http_status: 401}}] =
             events([@hard_cap], 401, [{"content-type", "application/json"}])

    assert [{:error, %Error{reason: :http_redirect, http_status: 307}}] =
             events([], 307, [{"location", "/other"}])
  end

  test "maps embedded failures using the embedded status and exact classifier" do
    assert [{:row, _}, {:error, error}] = events([@row <> "\n" <> @hard_cap <> "\n"])
    assert error == %Error{reason: :resource_exhausted, http_status: 413}

    body =
      ~s({"exception":"com.arcadedb.exception.QueryNotIdempotentException","detail":"private"})

    assert [{:error, %Error{reason: :not_idempotent, http_status: 400, detail: nil}}] =
             events([body], 400, [{"content-type", "application/json"}])
  end

  test "bounds a whole batch of unread rows, fragmented lines and HTTP error bodies" do
    state = 64 |> NDJSON.new(nil) |> NDJSON.headers(200, @headers)

    assert {{:error, %Error{reason: :resource_exhausted}}, _} =
             state |> NDJSON.data(:binary.copy("{}\n", 32)) |> NDJSON.next()

    assert {:more, partial} = state |> NDJSON.data(:binary.copy("x", 48)) |> NDJSON.next()

    assert {{:error, %Error{reason: :resource_exhausted}}, _} =
             partial |> NDJSON.data(:binary.copy("x", 17)) |> NDJSON.next()

    assert {{:error, %Error{reason: :resource_exhausted}}, _} =
             64
             |> NDJSON.new(nil)
             |> NDJSON.headers(400, [])
             |> NDJSON.data(:binary.copy("x", 65))
             |> NDJSON.next()
  end

  test "rejects excess rows and a trailer that disagrees with the requested limit" do
    state = 1024 |> NDJSON.new(nil, 1) |> NDJSON.headers(200, @headers)
    assert {{:row, _}, state} = state |> NDJSON.data(@row <> "\n") |> NDJSON.next()

    for extra <- [@row, ~s({"stats":{"limit":2,"returned":1,"truncated":false}})] do
      assert {{:error, %Error{reason: :unexpected_response}}, _} =
               state |> NDJSON.data(extra <> "\n") |> NDJSON.next()
    end
  end

  test "an idle reader can expire or close before socket setup" do
    config = %{
      request_timeout: 30,
      timeout: 15,
      max_buffer_bytes: 128,
      progress: nil,
      request_id: nil,
      limit: nil
    }

    {pid, monitor} = QueryReader.start(config)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :deadline}, 1_000

    {pid, monitor} = reader = QueryReader.start(%{config | request_timeout: 1_000})
    assert :ok = QueryReader.stop(reader, :halted)
    refute Process.alive?(pid)
    refute_received {:DOWN, ^monitor, :process, ^pid, _}
  end

  test "requires exactly one matching response echo when a request ID was sent" do
    state = NDJSON.new(1024, "read-1")

    assert {:more, _} =
             state
             |> NDJSON.headers(200, [{"x-request-id", "read-1"} | @headers])
             |> NDJSON.next()

    for ids <- [[], ["other"], ["read-1", "read-1"]] do
      headers = @headers ++ Enum.map(ids, &{"x-request-id", &1})

      assert {{:error, %Error{reason: :unexpected_response}}, _} =
               state |> NDJSON.headers(200, headers) |> NDJSON.next()
    end
  end

  test "validates admission before starting the lazy reader" do
    conn = Arcadic.connect("http://127.0.0.1:1", "probe", auth: {"test", "unused"})

    for transport <- [Bolt, Grpc] do
      assert {:error, %Error{reason: :not_supported}} =
               Arcadic.query_events(%{conn | transport: transport}, "RETURN 1")
    end

    assert {:error, %Error{reason: :not_supported}} =
             Arcadic.query_events(%{conn | transport_options: [finch: CustomPool]}, "RETURN 1")

    assert {:error, %Error{reason: :invalid_params}} =
             Arcadic.query_events(conn, "RETURN $x", %{"x" => self()})

    for request_id <- ["", "space here", "line\nfeed", "é", String.duplicate("a", 129)] do
      assert_raise ArgumentError, "request_id must be an ASCII token of 1 to 128 bytes", fn ->
        Arcadic.query_events(conn, "RETURN 1", %{}, request_id: request_id)
      end
    end

    assert_raise ArgumentError, ~r/unknown option/, fn ->
      Arcadic.query_events(conn, "RETURN 1", %{}, query_tag: "test")
    end

    assert {:ok, events} = Arcadic.query_events(conn, "RETURN 1")
    assert Enum.take(events, 0) == []
  end

  defp events(chunks, status \\ 200, headers \\ @headers) do
    state = 1024 |> NDJSON.new(nil) |> NDJSON.headers(status, headers)
    read_events(state, chunks)
  end

  defp read_events(state, chunks) do
    case NDJSON.next(state) do
      {{:row, _} = row, state} -> [row | read_events(state, chunks)]
      {terminal, _state} when terminal != :more -> [terminal]
      {:more, state} -> read_chunk(state, chunks)
    end
  end

  defp read_chunk(state, [chunk | rest]), do: read_events(NDJSON.data(state, chunk), rest)
  defp read_chunk(state, []), do: read_events(NDJSON.end_of_body(state, :done), [])
end
