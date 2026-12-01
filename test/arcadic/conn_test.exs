# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.ConnTest do
  use ExUnit.Case, async: true
  doctest Arcadic.Conn
  alias Arcadic.{Conn, Transport}
  alias Arcadic.Test.Opaque

  describe "new/3" do
    test "builds a conn with defaults and a trimmed base_url" do
      conn = Conn.new("http://localhost:2480/", "mydb", auth: {"root", "sekret"})
      assert conn.base_url == "http://localhost:2480"
      assert conn.database == "mydb"
      assert conn.auth == {"root", "sekret"}
      assert conn.session_id == nil
      assert conn.transport == Arcadic.Transport.HTTP
      assert conn.transport_options == []
    end

    test "requires auth — raises with a value-free message when missing" do
      err = assert_raise ArgumentError, fn -> Conn.new("http://localhost:2480", "mydb") end
      refute String.contains?(Exception.message(err), "root")
    end

    test "validates the database identifier" do
      assert_raise ArgumentError, fn ->
        Conn.new("http://localhost:2480", "bad.name", auth: {"root", "x"})
      end
    end

    test "carries transport_options and timeout" do
      conn =
        Conn.new("http://localhost:2480", "mydb",
          auth: {"root", "x"},
          transport_options: [finch: MyFinch],
          timeout: 30_000
        )

      assert conn.transport_options == [finch: MyFinch]
      assert conn.timeout == 30_000
    end

    test "carries request_timeout; default nil (Finch's whole-response default stands)" do
      conn = Conn.new("http://localhost:2480", "mydb", auth: {"root", "x"})
      assert conn.request_timeout == nil

      conn =
        Conn.new("http://localhost:2480", "mydb",
          auth: {"root", "x"},
          request_timeout: 5_000
        )

      assert conn.request_timeout == 5_000
    end

    test "base_url userinfo + explicit :auth raises value-free (the URL creds would silently win)" do
      err =
        assert_raise ArgumentError, fn ->
          Conn.new("http://root:sekret@localhost:2480", "mydb", auth: {"root", "other"})
        end

      assert Exception.message(err) == "base_url userinfo conflicts with :auth — remove one"
    end

    test "a userinfo-free base_url with :auth is unaffected" do
      conn = Conn.new("http://localhost:2480", "mydb", auth: {"root", "x"})
      assert conn.base_url == "http://localhost:2480"
    end

    test "the userinfo guard does not fail open on URI.new-hostile URLs Req still parses" do
      # URI.new rejects this shape (unencoded @ in the password); URI.parse — what Req
      # uses — extracts its userinfo and would apply it as overriding auth. The guard
      # must reject it, not wave it through the parse-error path.
      assert_raise ArgumentError, ~r/userinfo conflicts/, fn ->
        Conn.new("http://root:p@ss@localhost:2480", "mydb", auth: {"root", "other"})
      end
    end

    test "a failover host carrying userinfo is rejected (same silent-override conflict)" do
      err =
        assert_raise ArgumentError, fn ->
          Conn.new("http://localhost:2480", "mydb",
            auth: {"root", "x"},
            hosts: ["http://other:pw@h2.invalid"]
          )
        end

      # value-free: no URL or credential echo
      refute Exception.message(err) =~ "other"
      assert Exception.message(err) =~ "userinfo-free"
    end
  end

  describe "with_database/2" do
    setup do
      %{conn: Conn.new("http://localhost:2480", "db1", auth: {"root", "x"})}
    end

    test "derives a conn on another database and clears the session", %{conn: conn} do
      tx = %{conn | session_id: "AS-123"}
      conn2 = Conn.with_database(tx, "db2")
      assert conn2.database == "db2"
      assert conn2.session_id == nil
    end

    test "validates the new identifier", %{conn: conn} do
      assert_raise ArgumentError, fn -> Conn.with_database(conn, "db 2") end
    end
  end

  describe "Inspect redaction" do
    test "never renders the password or a session id" do
      conn = %{
        Conn.new("http://localhost:2480", "mydb", auth: {"root", "sekret"})
        | session_id: "AS-secret"
      }

      rendered = inspect(conn)
      refute rendered =~ "sekret"
      refute rendered =~ "AS-secret"
      assert rendered =~ "[REDACTED]"
    end
  end

  describe "bearer auth (G7)" do
    test "auth {:bearer, token} + HTTP transport is accepted; with_bearer derives it" do
      conn = Conn.new("http://a.invalid", "db", auth: {"root", "x"})
      bearer = Conn.with_bearer(conn, "AU-tok")
      assert bearer.auth == {:bearer, "AU-tok"}
      assert bearer.session_id == nil
    end

    test "headers/1 emits Bearer for a bearer conn and Basic for a tuple conn (bearer-first)" do
      bearer = Conn.new("http://a.invalid", "db", auth: {:bearer, "AU-tok"})
      assert {"authorization", "Bearer AU-tok"} in Transport.HTTP.headers(bearer)
      basic = Conn.new("http://a.invalid", "db", auth: {"root", "x"})

      assert {"authorization", "Basic " <> _} =
               List.keyfind(Transport.HTTP.headers(basic), "authorization", 0)
    end

    test "Inspect redacts a bearer token" do
      refute inspect(Conn.new("http://a.invalid", "db", auth: {:bearer, "AU-secret"})) =~
               "AU-secret"
    end

    test "bearer auth is rejected value-free for the Bolt transport (new/3 and with_bearer/2)" do
      assert_raise ArgumentError, ~r/bearer auth requires the HTTP transport/, fn ->
        Conn.new("http://a.invalid", "db",
          auth: {:bearer, "AU-tok"},
          transport: Arcadic.Transport.Bolt
        )
      end

      bolt_conn =
        Conn.new("http://a.invalid", "db", auth: {"root", "x"}, transport: Arcadic.Transport.Bolt)

      assert_raise ArgumentError, ~r/bearer auth requires the HTTP transport/, fn ->
        Conn.with_bearer(bolt_conn, "AU-tok")
      end

      # Rule 3: the raised message never echoes the token
      e = assert_raise ArgumentError, fn -> Conn.with_bearer(bolt_conn, "AU-secret") end
      refute Exception.message(e) =~ "AU-secret"
    end

    test "with_bearer/2 rejects a non-binary token value-free (no FunctionClauseError blame echo)" do
      # The classic footgun: a charlist token instead of a binary. Without a fallback clause this
      # FunctionClauseErrors, echoing the token in the blame (a Rule-3 secret leak). Must raise a
      # value-free ArgumentError instead.
      conn = Conn.new("http://a.invalid", "db", auth: {"root", "x"})
      e = assert_raise ArgumentError, fn -> Conn.with_bearer(conn, ~c"AU-secret-tok") end
      refute Exception.message(e) =~ "AU-secret-tok"
      refute Exception.message(e) =~ "secret"
    end
  end

  describe "read-consistency + hosts (S10 G14)" do
    test "defaults: consistency :eventual, read_after nil, hosts []" do
      conn = Conn.new("http://a.invalid", "db", auth: {"root", "x"})
      assert conn.consistency == :eventual
      assert conn.read_after == nil
      assert conn.hosts == []
    end

    test "connect accepts :consistency and :hosts" do
      conn =
        Conn.new("http://a.invalid", "db",
          auth: {"root", "x"},
          consistency: :read_your_writes,
          hosts: ["http://b.invalid", "http://c.invalid/"]
        )

      assert conn.consistency == :read_your_writes
      assert conn.hosts == ["http://b.invalid", "http://c.invalid"]
    end

    test "with_consistency/2 derives a level and clears the session, value-free on a bad level" do
      conn = %{Conn.new("http://a.invalid", "db", auth: {"root", "x"}) | session_id: "AS-1"}
      lin = Conn.with_consistency(conn, :linearizable)
      assert lin.consistency == :linearizable
      assert lin.session_id == nil

      e = assert_raise ArgumentError, fn -> Conn.with_consistency(conn, :bogus) end
      # value-free: the offending level is never echoed, but the allowed set is
      refute Exception.message(e) =~ "bogus"
      assert Exception.message(e) =~ "read_your_writes"
    end

    test "invalid :consistency at connect raises value-free" do
      e =
        assert_raise ArgumentError, fn ->
          Conn.new("http://a.invalid", "db", auth: {"root", "x"}, consistency: :nope)
        end

      assert Exception.message(e) =~ "eventual"
    end

    test "malformed :hosts entries are rejected value-free at construction" do
      assert_raise ArgumentError, ~r/host/, fn ->
        Conn.new("http://a.invalid", "db", auth: {"root", "x"}, hosts: ["not-a-url"])
      end

      assert_raise ArgumentError, ~r/host/, fn ->
        Conn.new("http://a.invalid", "db", auth: {"root", "x"}, hosts: [:notabinary])
      end
    end

    test "Bolt rejects a non-default consistency and a non-empty hosts list value-free" do
      assert_raise ArgumentError, ~r/HTTP transport/, fn ->
        Conn.new("http://a.invalid", "db",
          auth: {"root", "x"},
          transport: Arcadic.Transport.Bolt,
          consistency: :linearizable
        )
      end

      assert_raise ArgumentError, ~r/HTTP transport/, fn ->
        Conn.new("http://a.invalid", "db",
          auth: {"root", "x"},
          transport: Arcadic.Transport.Bolt,
          hosts: ["http://b.invalid"]
        )
      end

      ok =
        Conn.new("http://a.invalid", "db", auth: {"root", "x"}, transport: Arcadic.Transport.Bolt)

      assert ok.consistency == :eventual

      bolt =
        Conn.new("http://a.invalid", "db", auth: {"root", "x"}, transport: Arcadic.Transport.Bolt)

      assert_raise ArgumentError, ~r/HTTP transport/, fn ->
        Conn.with_consistency(bolt, :linearizable)
      end
    end

    test "gRPC rejects a non-default consistency and a non-empty hosts list value-free" do
      # The gRPC transport ignores both knobs (no read-consistency metadata, no hosts failover),
      # so accepting them would be the same silent no-op fail-open Bolt already rejects.
      assert_raise ArgumentError, ~r/HTTP transport/, fn ->
        Conn.new("grpc://a.invalid:50051", "db",
          auth: {"root", "x"},
          transport: Arcadic.Transport.Grpc,
          consistency: :linearizable
        )
      end

      assert_raise ArgumentError, ~r/HTTP transport/, fn ->
        Conn.new("grpc://a.invalid:50051", "db",
          auth: {"root", "x"},
          transport: Arcadic.Transport.Grpc,
          hosts: ["http://b.invalid"]
        )
      end

      grpc =
        Conn.new("grpc://a.invalid:50051", "db",
          auth: {"root", "x"},
          transport: Arcadic.Transport.Grpc
        )

      assert grpc.consistency == :eventual

      assert_raise ArgumentError, ~r/HTTP transport/, fn ->
        Conn.with_consistency(grpc, :read_your_writes)
      end
    end
  end

  describe "option-key validation" do
    test "an unknown connect option key is rejected value-free (catches a typo like :consistancy)" do
      e =
        assert_raise ArgumentError, ~r/unknown option/, fn ->
          Conn.new("http://a.invalid", "db", auth: {"root", "x"}, consistancy: "SEKRET-VALUE")
        end

      # value-free: the offending VALUE never leaks (the key NAME is echoed, like query/command opts)
      refute Exception.message(e) =~ "SEKRET-VALUE"
      # the allowed set is surfaced to guide the caller to the real key
      assert Exception.message(e) =~ "consistency"
    end

    test "every documented connect opt key is accepted (allowlist is complete)" do
      conn =
        Conn.new("http://a.invalid", "db",
          auth: {"root", "x"},
          transport: Arcadic.Transport.HTTP,
          transport_options: [],
          timeout: 5_000,
          consistency: :read_your_writes,
          hosts: ["http://b.invalid"]
        )

      assert conn.timeout == 5_000
      assert conn.consistency == :read_your_writes
    end

    test "non-keyword connect opts are rejected value-free" do
      assert_raise ArgumentError, ~r/keyword list/, fn ->
        Conn.new("http://a.invalid", "db", Opaque.value(%{auth: {"root", "x"}}))
      end
    end
  end
end
