# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Telemetry do
  @moduledoc """
  Defines the telemetry spans and events emitted by Arcadic. The wrapper
  checks metadata keys against `allowed_meta_keys/0`. Arcadic does not
  include statement text, parameters, row values, or database names.

  ## Spans

  All spans use `[:arcadic, operation, phase]`, with phases `:start`,
  `:stop`, and `:exception`. Span timing and exception fields come from
  `:telemetry.span/3`.

  | Operation | Calls |
  | --- | --- |
  | `:query` | Statement reads, including bookmarked reads. |
  | `:command` | Writes, bookmarked writes, and asynchronous submission. |
  | `:explain` | Plan inspection and profiling. |
  | `:transaction` | Managed transactions. |
  | `:admin` | Server, security, and backup operations that use the admin wrapper. |
  | `:bulk`, `:ingest`, `:record` | Batch ingest, document ingest, and record operations. |
  | `:timeseries` | Time-series wire operations. |

  Query, command, and plan start metadata includes language and mode.
  Synchronous writes and profiling also report `:in_transaction?`.
  Asynchronous submissions use `:async?` and have no row count. A successful
  synchronous statement stop adds HTTP status, reason, and row count.
  A failed statement stop adds the reason.

  Transaction spans include `:isolation`. Admin spans include `:operation`
  and a stop reason. Exception events include the metadata from the start
  plus the telemetry library's kind, reason, and stacktrace.

  ## Events

  | Event | Measurements and metadata |
  | --- | --- |
  | `[:arcadic, :query_stream, :start]` | HTTP and Bolt streams. Read mode metadata. |
  | `[:arcadic, :query_stream, :stop]` | HTTP and Bolt streams. Row count measurement and an `:ok` or `:halted` reason. |
  | `[:arcadic, :transaction, :retry]` | Attempt measurement and retry reason. |
  | `[:arcadic, :vector, :sparse_index_preexisting]` | Count of pre-existing rows reported by the server. |
  | `[:arcadic, :changes, :dropped]` | Count of dropped events and `:changes` operation metadata. |

  Native HTTP query events carry `:operation` set to `:query_events`.
  Their stop measurements include native-unit duration and the count of
  rows delivered to the reducer. The stop reason describes completion,
  halt, consumer failure, or the normalized stream error.

  See `Arcadic.Changes` for connection lifecycle events.
  """

  @allowed_meta_keys ~w(language mode http_status reason row_count in_transaction? isolation async? operation)a

  @doc "The permitted span metadata keys."
  @spec allowed_meta_keys() :: [atom()]
  def allowed_meta_keys, do: @allowed_meta_keys

  @doc """
  Runs `fun` inside `:telemetry.span([:arcadic, op], …)`. `fun` returns
  `{result, stop_meta}`; every start/stop metadata key MUST be in the allowlist or
  an `ArgumentError` is raised.
  """
  @spec span(atom(), map(), (-> {term(), map()})) :: term()
  def span(op, start_meta, fun) when is_atom(op) and is_map(start_meta) and is_function(fun, 0) do
    :telemetry.span([:arcadic, op], validate!(start_meta), fn ->
      {result, stop_meta} = fun.()
      {result, validate!(Map.merge(start_meta, stop_meta))}
    end)
  end

  @doc """
  Emit a manual `:telemetry.execute/3` event with allowlist-validated metadata, for
  lazy operations (streaming) whose lifetime does not fit `span/3`'s synchronous
  callback. Off-allowlist metadata keys raise (no statement/params/values/db name).
  """
  @spec event([atom(), ...], map(), map()) :: :ok
  def event(name, measurements, meta)
      when is_list(name) and is_map(measurements) and is_map(meta) do
    :telemetry.execute(name, measurements, validate!(meta))
  end

  @doc false
  @spec validate!(map()) :: map()
  def validate!(meta) when is_map(meta) do
    case Map.keys(meta) -- @allowed_meta_keys do
      [] ->
        meta

      bad ->
        raise ArgumentError,
              "telemetry metadata keys #{inspect(bad)} are not in the value-free allowlist " <>
                "#{inspect(@allowed_meta_keys)} (no statement/params/values/database name)"
    end
  end
end
