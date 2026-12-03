<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Stream query results

Process large ArcadeDB query results incrementally with native HTTP events,
HTTP paging, or a Bolt or gRPC cursor. Choose the interface that matches
the transport and transaction scope of the read.

## Read native HTTP events

Use `Arcadic.query_events/4` for one HTTP read with your statement's
own ordering, limits, and bound parameters.

```elixir
{:ok, events} =
  Arcadic.query_events(
    conn,
    "SELECT FROM User WHERE active = :active ORDER BY @rid",
    %{"active" => true},
    language: "sql",
    limit: 500
  )

Enum.each(events, fn
  {:row, row} -> process_row(row)
  {:done, stats} -> record_completion(stats)
  {:error, error} -> record_failure(error)
end)
```

The first pull opens the connection. Use the terminal event to tell a
complete read from a partial read. `:truncated` in the completion stats
indicates that the server stopped at its response limit. A server hard
ceiling can yield an error after some rows. A broken stream without a
complete trailer yields `:stream_incomplete`.

Use ArcadeDB 26.11.1 or later for this path. A server that responds with
buffered JSON yields `:not_supported`. The client makes one request to
the primary URL. It closes the reader on halt, reducer failure, timeout,
or caller exit. Closing the socket lets the server detect a disconnect.

To see uncommitted writes, consume the events in the callback that owns
the HTTP transaction. Drain or halt the reader before sending another
statement on that session. See `Arcadic.query_events/4` for timeout,
buffer, and correlation options.

## Page over HTTP

```elixir
{:ok, rows} =
  Arcadic.query_stream(conn, "SELECT FROM User", %{}, language: "sql", chunk_size: 500)

Enum.each(rows, &process_row/1)
```

Keep `ORDER BY`, `SKIP`, `LIMIT`, and comments out of the statement. Arcadic
appends its own paging clauses. SQL without a `WHERE` clause uses an `@rid`
keyset when the result has a readable cursor. SQL with a `WHERE` clause or a
projection without a cursor on page one uses offset paging. A missing cursor
after keyset paging starts causes a stream error.

SQL aliases cannot rebind `@rid`. For Cypher, provide an `id(<identifier>)`
order key, for example `order_key: "id(v)"`. Cypher uses offset paging.
HTTP pages are separate reads. A concurrent delete can shift an offset, and
HTTP paging rejects session-scoped connections.

## Use a server cursor

Bolt pulls results in batches. To see uncommitted writes, start and consume
the Bolt stream inside the transaction callback. Finish or halt the stream
before running another command on the same transaction connection.

The gRPC cursor opens on the first enumeration pull. Halting a stream early
cancels it. A session-scoped connection passes its transaction ID to the
server cursor. Consume the stream before ending the transaction.

Bolt can lose an idle scan cursor if a pause between pulls exceeds the
server's `parallelScanAbandonedTimeout`. Keep per-row work off the pull path
if it can cause long pauses. Set explicit bounds as described in
[Connections and transports](../topics/client/connections.md#timeouts).
