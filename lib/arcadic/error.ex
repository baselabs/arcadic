# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Error do
  @moduledoc """
  A server-returned ArcadeDB error, normalized to a typed `reason`.

  Exception messages and inspection omit the raw response's diagnostic
  fields. Read `error.detail` explicitly during controlled debugging and
  keep it out of logs.

  ## `reason` taxonomy

  Server-derived (mapped from the HTTP status and/or the ArcadeDB `exception` FQN
  in `from_response/2`):

  - `:not_idempotent` — a write reached the read-only `/query` endpoint
    (`QueryNotIdempotentException`).
  - `:parse_error` — the statement failed to parse (`Parsing`/`ParseException`).
  - `:unauthorized` for missing credentials, rejected credentials, or a request
    that the server forbids. ArcadeDB can also forbid an import or restore source.
  - `:database_not_found` for an absent database. Also covers the equivalent
    server classes `DatabaseOperationException`, `DatabaseNotAvailableException`,
    and `DatabaseNotFoundException`.
  - `:transaction_error` — a transaction-lifecycle failure, both server-derived
    (`TransactionException`) and client-raised (no active/already-open session;
    a Bolt commit failure).
  - `:concurrent_modification` — an optimistic-concurrency conflict
    (`ConcurrentModificationException`/`NeedRetryException`).
  - `:duplicate_key` — a unique-index violation (`DuplicatedKeyException`).
  - `:timeout` — the server reported a timeout (`TimeoutException`).
  - `:not_leader` — the target node is not the cluster leader and could not forward
    the write (`ServerIsNotTheLeaderException`, HTTP 400). A managed-retry
    `transaction/3` and multi-host failover treat it as retriable (the write was
    rejected, nothing applied).
  - `:http_redirect` — an HTTP 3xx response. The client declines to follow it
    and reports only the status.
  - `:invalid_begin_body` — a malformed `isolationLevel` in a transaction-begin body.
  - `:server_error` — the generic fallback: an unrecognized HTTP 400 body, or an
    `exception` FQN that matches none of the above.

  The client also produces errors while validating calls or interpreting
  responses.

  - `:use_explain` — `query`/`command` (either transport) or `query_stream` (HTTP)
    was called on a statement that already carries an `EXPLAIN`/`PROFILE` prefix,
    which returns a plan rather than rows; call `explain/4`/`profile/4` instead. The
    guard is response-layer: HTTP via `Arcadic.Result.normalize/1`, Bolt via the
    `execute/4` plan-presence check.
  - `:not_supported` — the active transport doesn't implement the called
    capability (e.g. `explain/4` against a transport without it, HTTP streaming
    inside a transaction, Bolt's admin-only calls, async writes without
    `execute_async/3`).
  - `:unexpected_response` — a 2xx response whose body is off the documented contract
    (client-raised by the time-series read paths and `list_databases`; the body is never echoed).
  - `:invalid_params` — a caller param or statement that cannot be encoded for the wire
    (an invalid-UTF-8 binary, a term with no JSON/gRPC representation). Raised by the
    boundary, never as a mid-encode exception echoing the value.
  - `:import_failed` — an import whose 2xx result row itself reported `"result" => "FAIL"`
    (current ArcadeDB reports import-setting failures in the row, not the HTTP status).
  - `:interrupted_migration` — `Arcadic.Migrator` found an `up_started`/`down_started`
    marker from an attempt whose outcome is unknown; reconcile via
    `Arcadic.Migrator.resolve/3` (versions via `Arcadic.Migrator.interrupted/1`).
  - `:invalid_state` — a `Migrator.resolve/3` transition was attempted against a
    non-interrupted version or matched no rows.
  - `:invalid_transport_options` — contradictory transport options (e.g. both
    `:cacertfile` and `:cacerts` on a gRPC conn).
  - `:transaction_unsupported` — the transport cannot include the operation
    in an open transaction.

  A separate, non-`Arcadic.Error` convention: several admin validators reject
  bad input as a **bare atom** tuple, never this struct, and never echoing the
  offending value — `{:error, :invalid_identifier}` (`Arcadic.Identifier.validate/1`,
  e.g. a bad database/type name), `{:error, :invalid_setting_key}` /
  `{:error, :invalid_setting_value}` (`Arcadic.Server.set_server_setting/3` and
  `set_database_setting/3`), `{:error, :invalid_url}`
  (`Arcadic.Backup.backup/2`'s `:to` target and `restore/3`'s source URL, via
  `Arcadic.Identifier.validate_url/1`), `{:error, :invalid_user_spec}`
  (`Arcadic.Security.create_user/2` — an unencodable user spec, e.g. a non-UTF-8 password),
  `{:error, :unencodable_body}` (`Arcadic.Function.define/4` and `Arcadic.Trigger.create/4` —
  a body containing the sole breakout byte, a backslash, or a control/line byte, none of which
  ArcadeDB's `"..."` DDL literal can escape), and, from `Arcadic.Changes`,
  `{:error, :mint_web_socket_not_available}` (`start_link/1`, when the optional
  `mint_web_socket` dependency is absent), `{:error, :subscriber_conflict}`
  (`subscribe/3`, a second subscriber pid on an already-bound process), and the
  `start_link/1` conn-shape rejections `{:error, :invalid_conn}` (no/invalid
  `:conn`), `{:error, :invalid_auth}` (an auth shape other than `{user, pass}` /
  `{:bearer, token}`), `{:error, :invalid_url_scheme}` (a `base_url` scheme
  outside `http`/`https`/`ws`/`wss` — guards against a silent plaintext
  downgrade), and `{:error, :invalid_max_buffer}` (a non-positive-integer
  `:max_buffer`).
  """

  defexception [:reason, :http_status, :exception, :message, :detail, :batch_progress]

  @typedoc """
  HTTP batch progress reported on failure. Counts are upper bounds on durable
  writes, since ArcadeDB can buffer records before committing them.
  """
  @type batch_progress :: %{
          partial_commit: boolean(),
          vertices_created: non_neg_integer(),
          edges_created: non_neg_integer()
        }

  @type t :: %__MODULE__{
          reason: atom(),
          http_status: pos_integer() | nil,
          exception: String.t() | nil,
          message: String.t() | nil,
          detail: String.t() | nil,
          batch_progress: batch_progress() | nil
        }

  # ArcadeDB exception-class substring → typed reason, in precedence order.
  @exception_reasons [
    {"QueryNotIdempotentException", :not_idempotent},
    {"ParsingException", :parse_error},
    {"ParseException", :parse_error},
    {"SecurityException", :unauthorized},
    # <=26.9 answers 500 DatabaseOperationException; the 26.10 line answers 404
    # DatabaseNotAvailableException (live-probed on 26.10.2); the 26.11 line
    # renamed the class to DatabaseNotFoundException (live-probed on
    # 26.11.1-SNAPSHOT, 2026-11-01) — all three mean the target database does
    # not exist.
    {"DatabaseOperationException", :database_not_found},
    {"DatabaseNotAvailableException", :database_not_found},
    {"DatabaseNotFoundException", :database_not_found},
    {"TransactionException", :transaction_error},
    {"ConcurrentModificationException", :concurrent_modification},
    {"NeedRetryException", :concurrent_modification},
    {"DuplicatedKeyException", :duplicate_key},
    {"TimeoutException", :timeout},
    {"ServerIsNotTheLeaderException", :not_leader}
  ]

  @doc "Build an `Arcadic.Error` from an HTTP status and a decoded ArcadeDB error body."
  @spec from_response(pos_integer(), map()) :: t()
  def from_response(status, body) when is_integer(status) and is_map(body) do
    %__MODULE__{
      reason: reason_for(status, body),
      http_status: status,
      exception: body["exception"],
      message: body["error"],
      detail: body["detail"],
      batch_progress: batch_progress(body)
    }
  end

  defp batch_progress(%{
         "partialCommit" => partial?,
         "verticesCreated" => vertices,
         "edgesCreated" => edges
       })
       when is_boolean(partial?) and is_integer(vertices) and vertices >= 0 and
              is_integer(edges) and edges >= 0 do
    %{partial_commit: partial?, vertices_created: vertices, edges_created: edges}
  end

  defp batch_progress(_body), do: nil

  # Only the begin-400 body is handled here — it has NO `exception` key. A 400 that
  # DOES carry an `exception` FQN (e.g. QueryNotIdempotentException when /query rejects
  # a write) must fall through to the exception-matching clause, else it is
  # misclassified as :server_error.
  defp reason_for(400, %{"error" => msg} = body)
       when is_binary(msg) and not is_map_key(body, "exception") do
    if msg =~ "isolationLevel", do: :invalid_begin_body, else: :server_error
  end

  defp reason_for(401, _body), do: :unauthorized

  defp reason_for(403, _body), do: :unauthorized

  defp reason_for(_status, %{"exception" => fqn}) when is_binary(fqn) do
    # First-match wins — order encodes precedence (was a top-to-bottom `cond`).
    case Enum.find(@exception_reasons, fn {substr, _reason} -> fqn =~ substr end) do
      {_substr, reason} -> reason
      nil -> :server_error
    end
  end

  defp reason_for(_status, _body), do: :server_error

  @impl true
  @spec message(t()) :: String.t()
  # Client-side reasons (:use_explain, :not_supported, :unexpected_response) are raised BY
  # arcadic, not the server; their :message is a static, developer-authored hint (no
  # statement/params — Rule 3 safe) and is the point of the error, so surface it. Server-origin
  # reasons keep the generic render (their :message holds server "error" text, quarantined from
  # message/1 and inspect/1).
  def message(%__MODULE__{reason: reason, message: msg})
      when reason in [:use_explain, :not_supported, :unexpected_response] and is_binary(msg),
      do: msg

  def message(%__MODULE__{reason: reason, http_status: status, exception: exception}) do
    "ArcadeDB error (#{inspect(reason)}, HTTP #{status}): #{exception || "unknown"}"
  end

  # Value-free fallback: a wrong-typed argument raises instead of echoing it via
  # FunctionClauseError blame.
  def message(other) when not is_struct(other, __MODULE__),
    do: raise(ArgumentError, "expected an Arcadic.Error")

  defimpl Inspect do
    import Inspect.Algebra

    def inspect(err, opts) do
      concat([
        "#Arcadic.Error<",
        to_doc(
          %{reason: err.reason, http_status: err.http_status, exception: err.exception},
          opts
        ),
        ">"
      ])
    end
  end
end
