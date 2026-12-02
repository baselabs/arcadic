# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.ErrorTest do
  use ExUnit.Case, async: true
  alias Arcadic.{Error, TransportError}

  describe "from_response/2 reason mapping" do
    test "maps known ArcadeDB exceptions to typed reasons" do
      cases = [
        {"com.arcadedb.exception.QueryNotIdempotentException", 500, :not_idempotent},
        {"com.arcadedb.exception.CommandParsingException", 500, :parse_error},
        {"com.arcadedb.server.security.ServerSecurityException", 403, :unauthorized},
        {"com.arcadedb.exception.DatabaseOperationException", 500, :database_not_found},
        # 26.10 answers a missing database 404 with this class (was 500
        # DatabaseOperationException — live-probed on 26.10.2, 2026-10-15).
        {"com.arcadedb.exception.DatabaseNotAvailableException", 404, :database_not_found},
        # 26.11 renamed the class (404, live-probed on 26.11.1-SNAPSHOT, 2026-11-01).
        {"com.arcadedb.exception.DatabaseNotFoundException", 404, :database_not_found},
        {"com.arcadedb.exception.TransactionException", 500, :transaction_error},
        {"com.arcadedb.exception.ConcurrentModificationException", 500, :concurrent_modification},
        {"com.arcadedb.exception.DuplicatedKeyException", 500, :duplicate_key},
        {"com.arcadedb.exception.TimeoutException", 500, :timeout},
        {"com.arcadedb.network.binary.ServerIsNotTheLeaderException", 400, :not_leader}
      ]

      for {fqn, status, reason} <- cases do
        body = %{"error" => "x", "detail" => "d", "exception" => fqn}

        assert %Error{reason: ^reason} = Error.from_response(status, body),
               "expected #{reason} for #{fqn}"
      end
    end

    test "classifies a taken schema name by exact exception class" do
      for class <- ["AlreadyExistsException", "TypeAlreadyExistsException"] do
        body = %{"exception" => "com.arcadedb.exception." <> class}
        assert %Error{reason: :already_exists} = Error.from_response(409, body)
      end

      for class <- [
            "com.example.DuplicatedKeyException",
            "com.arcadedb.exception.NotDuplicatedKeyException"
          ] do
        assert %Error{reason: :server_error} = Error.from_response(409, %{"exception" => class})
      end
    end

    test "maps the begin-400 body to :invalid_begin_body" do
      body = %{"error" => "Missing parameter 'isolationLevel'"}
      assert %Error{reason: :invalid_begin_body} = Error.from_response(400, body)
    end

    test "a 401 (invalid/expired bearer token — no exception FQN) maps to :unauthorized" do
      # Live-probed on 26.8.1: the 401 body carries only error/requestId — no
      # `exception` key — so without the explicit 401 clause it falls to the
      # generic :server_error catch-all, dressing a credential failure up as a
      # server fault.
      body = %{"error" => "Invalid or expired authentication token", "requestId" => "r"}

      assert %Error{reason: :unauthorized, http_status: 401} = Error.from_response(401, body)
    end

    test "maps a 400 carrying an exception FQN to the exception reason, not :server_error" do
      body = %{
        "error" => "boom",
        "exception" => "com.arcadedb.exception.QueryNotIdempotentException"
      }

      assert %Error{reason: :not_idempotent} = Error.from_response(400, body)
    end

    test "maps ServerIsNotTheLeaderException (400 with FQN) to :not_leader, not :server_error" do
      body = %{
        "error" => "Cannot execute command",
        "exception" => "com.arcadedb.network.binary.ServerIsNotTheLeaderException"
      }

      assert %Error{reason: :not_leader} = Error.from_response(400, body)
    end

    test "falls back to :server_error for an unmapped exception" do
      body = %{"error" => "x", "exception" => "com.arcadedb.exception.SomethingNew"}
      assert %Error{reason: :server_error} = Error.from_response(500, body)
    end

    test "captures http_status, exception, message, and detail" do
      body = %{
        "error" => "boom",
        "detail" => "at line 1",
        "exception" => "com.arcadedb.exception.CommandParsingException"
      }

      err = Error.from_response(500, body)
      assert err.http_status == 500
      assert err.exception == "com.arcadedb.exception.CommandParsingException"
      assert err.message == "boom"
      assert err.detail == "at line 1"
    end
  end

  describe "from_grpc_status/3" do
    @class "arcadedb-exception-class"
    @duplicate "com.arcadedb.exception.DuplicatedKeyException"

    test "only an exact, unambiguous duplicate-key class on status 6 confirms uniqueness" do
      trailer = {@class, @duplicate}

      assert %Error{reason: :duplicate_key, exception: nil, message: nil, detail: nil} =
               Error.from_grpc_status(6, [trailer, {"grpc-message", "key-value"}], nil)

      for trailers <- [
            [],
            [trailer, trailer],
            [trailer, {@class, "com.arcadedb.exception.SchemaException"}],
            [trailer, {"arcadedb-already-exists-kind", "TYPE"}],
            [trailer, {"arcadedb-name-taken", "DatabaseAlreadyExistsException"}],
            [{@class, "com.example.DuplicatedKeyException"}]
          ] do
        assert %Error{reason: :already_exists} = Error.from_grpc_status(6, trailers, nil)
      end

      assert %Error{reason: :server_error} = Error.from_grpc_status(13, [trailer], nil)
      assert %Error{reason: :grpc_rejected} = Error.from_grpc_status(13, [], nil)
    end

    test "database unavailability and unknown outcomes retain their transport reasons" do
      database = "com.arcadedb.exception.DatabaseNotAvailableException"

      assert %TransportError{reason: :unavailable} =
               Error.from_grpc_status(14, [{@class, database}], nil)

      assert %Error{reason: :database_not_found} =
               Error.from_grpc_status(5, [{@class, database}], nil)

      for class <- [
            "com.arcadedb.exception.TransactionOutcomeUnknownException",
            "com.arcadedb.server.ha.raft.ReplicationDispatchedTimeoutException"
          ] do
        assert %TransportError{reason: :outcome_unknown} =
                 Error.from_grpc_status(13, [{@class, class}], nil)

        assert %TransportError{reason: :outcome_unknown} =
                 Error.from_response(500, %{"exception" => class})
      end
    end

    test "partial commit takes precedence over a retryable class" do
      trailers = [{@class, "com.arcadedb.exception.ConcurrentModificationException"}]

      assert %Error{reason: :concurrent_modification} =
               Error.from_grpc_status(10, trailers, nil)

      assert %Error{reason: :partial_commit} =
               Error.from_grpc_status(
                 10,
                 [{"arcadedb-session-partial-commit", "true"} | trailers],
                 nil
               )

      progress = %{partial_commit: true, vertices_created: 1, edges_created: 0}

      assert %Error{reason: :partial_commit, batch_progress: ^progress} =
               Error.from_grpc_status(10, trailers, progress)
    end
  end

  describe "redaction (Critical Rule 3)" do
    setup do
      %{
        err:
          Error.from_response(500, %{
            "error" => "boom",
            "detail" => "SECRET-STATEMENT-SHAPE",
            "exception" => "com.arcadedb.exception.CommandParsingException"
          })
      }
    end

    test "message/1 renders reason/status/exception but NOT detail", %{err: err} do
      msg = Exception.message(err)
      assert msg =~ "parse_error"
      assert msg =~ "500"
      refute msg =~ "SECRET-STATEMENT-SHAPE"
    end

    test "inspect/1 never renders detail", %{err: err} do
      refute inspect(err) =~ "SECRET-STATEMENT-SHAPE"
    end

    test "detail is still reachable by explicit field access", %{err: err} do
      assert err.detail == "SECRET-STATEMENT-SHAPE"
    end
  end

  describe "message/1 client-side surfacing" do
    test "message/1 surfaces the client-side hint for :use_explain and :not_supported" do
      e = %Arcadic.Error{
        reason: :not_supported,
        message: "transport does not support explain/profile"
      }

      assert Exception.message(e) == "transport does not support explain/profile"

      u = %Arcadic.Error{
        reason: :use_explain,
        message: "use Arcadic.explain/4 or Arcadic.profile/4"
      }

      assert Exception.message(u) =~ "explain/4"
    end

    test "message/1 keeps the generic render for a server reason (:message stays quarantined — Rule 3)" do
      e = %Arcadic.Error{
        reason: :parse_error,
        http_status: 400,
        exception: "com.x.ParseException",
        message: "SECRET server text"
      }

      rendered = Exception.message(e)
      assert rendered == "ArcadeDB error (:parse_error, HTTP 400): com.x.ParseException"
      refute rendered =~ "SECRET"
    end
  end

  describe "TransportError" do
    test "carries a network reason atom and renders it" do
      err = %TransportError{reason: :econnrefused}
      assert Exception.message(err) =~ "econnrefused"
      assert inspect(err) =~ "econnrefused"
    end
  end
end
