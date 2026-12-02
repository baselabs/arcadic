# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Server do
  @moduledoc """
  Server-level admin: create/drop/list databases, existence, readiness. Every
  identifier is allowlist-validated BEFORE any request reaches the wire (fixes the
  interpolation surface a hand-written `create database <name>` would open). Returns
  are tagged tuples — a transport failure is never swallowed into a bare boolean.
  Not delegated from the `Arcadic` facade: destructive admin stays namespaced.
  """

  alias Arcadic.{Admin, Conn, Identifier, Opts}
  alias Arcadic.Migrator.Lease

  def create_database(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Create a database. Validates `name`."
  @spec create_database(Conn.t(), String.t()) :: :ok | {:error, atom() | Exception.t()}
  def create_database(%Conn{} = conn, name),
    do:
      with_valid(name, fn ->
        Admin.span(:create_database, fn ->
          Admin.to_ok(Admin.command(conn, "create database #{name}"))
        end)
      end)

  def create_database!(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Create a database, raising on error."
  @spec create_database!(Conn.t(), String.t()) :: :ok
  def create_database!(%Conn{} = conn, name), do: bang(create_database(conn, name))

  def drop_database(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Drop a database. Validates `name`."
  @spec drop_database(Conn.t(), String.t()) :: :ok | {:error, atom() | Exception.t()}
  def drop_database(%Conn{} = conn, name),
    do:
      with_valid(name, fn ->
        Admin.span(:drop_database, fn ->
          Admin.to_ok(Admin.command(conn, "drop database #{name}"))
        end)
      end)

  def drop_database!(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Drop a database, raising on error."
  @spec drop_database!(Conn.t(), String.t()) :: :ok
  def drop_database!(%Conn{} = conn, name), do: bang(drop_database(conn, name))

  @doc "Whether a database exists."
  @spec database_exists?(Conn.t(), String.t()) ::
          {:ok, boolean()} | {:error, atom() | Exception.t()}
  def database_exists?(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def database_exists?(%Conn{} = conn, name),
    do:
      with_valid(name, fn ->
        Admin.span(:database_exists?, fn -> guarded_database_exists?(conn, name) end)
      end)

  def list_databases(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "List all databases."
  @spec list_databases(Conn.t()) :: {:ok, [String.t()]} | {:error, Exception.t()}
  def list_databases(%Conn{} = conn),
    do:
      Admin.span(:list_databases, fn ->
        with :ok <- Lease.check(conn), do: conn.transport.list_databases(conn)
      end)

  def ready?(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Server readiness."
  @spec ready?(Conn.t()) :: {:ok, boolean()} | {:error, Exception.t()}
  def ready?(%Conn{} = conn) do
    Admin.span(:ready?, fn ->
      with :ok <- Lease.check(conn), do: conn.transport.ready?(conn)
    end)
  end

  def database_info(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc """
  Database-level info for `conn.database` — `%{database, type, records, classes, size_bytes}`. Fields a
  transport can't cheaply provide are `nil` (HTTP gives name/size; gRPC gives all). `:not_supported` on
  a transport without the callback (e.g. Bolt).
  """
  @spec database_info(Conn.t()) :: {:ok, map()} | {:error, atom() | Exception.t()}
  def database_info(%Conn{} = conn),
    do: Admin.span(:database_info, fn -> Admin.call(conn, :database_info) end)

  def info(conn, opts \\ [])

  def info(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @modes ~w(basic default cluster)a

  @doc "Server info map. `:mode` ∈ #{inspect(@modes)} (default `:basic`); `:default`/`:cluster` add metrics/settings."
  @spec info(Conn.t(), keyword()) :: {:ok, map()} | {:error, Exception.t()}
  def info(%Conn{} = conn, opts) do
    mode = Keyword.get(opts, :mode, :basic)
    unless mode in @modes, do: raise(ArgumentError, "mode must be one of #{inspect(@modes)}")
    Admin.span(:info, fn -> Admin.get(conn, "/api/v1/server?mode=#{mode}") end)
  end

  def metrics(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "The server metrics map (`info(conn, mode: :default)[\"metrics\"]`)."
  @spec metrics(Conn.t()) :: {:ok, map()} | {:error, Exception.t()}
  def metrics(%Conn{} = conn) do
    with {:ok, info} <- info(conn, mode: :default), do: {:ok, Map.get(info, "metrics", %{})}
  end

  def health?(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Liveness probe (`GET /api/v1/health` → 204)."
  @spec health?(Conn.t()) :: {:ok, boolean()} | {:error, Exception.t()}
  def health?(%Conn{} = conn),
    do: Admin.span(:health?, fn -> Admin.call(conn, :health?) end)

  def events(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc ~S|Server event log map (`%{"events" => [...], "files" => [...]}`).|
  @spec events(Conn.t()) :: {:ok, map()} | {:error, Exception.t()}
  def events(%Conn{} = conn),
    do: Admin.span(:events, fn -> Admin.result(Admin.command(conn, "get server events")) end)

  @doc """
  Set a server-level setting (`` set server setting `k` `v` ``). `key` is allowlist-validated
  (dotted); `value` must not contain a backtick, backslash, or control character (the backtick-quoting
  and escape context) — non-ASCII printable values are allowed. Both are rejected value-free
  (`{:error, :invalid_setting_key | :invalid_setting_value}`).
  """
  @spec set_server_setting(Conn.t(), String.t(), String.t()) ::
          :ok | {:error, atom() | Exception.t()}
  def set_server_setting(conn, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def set_server_setting(%Conn{} = conn, key, value) do
    with :ok <- valid_setting_key(key), :ok <- valid_setting_value(value) do
      Admin.span(:set_server_setting, fn ->
        Admin.to_ok(Admin.command(conn, "set server setting `#{key}` `#{value}`"))
      end)
    end
  end

  @doc "Set a setting on `conn.database` (`` set database setting <db> `k` `v` ``). Guards as `set_server_setting/3`."
  @spec set_database_setting(Conn.t(), String.t(), String.t()) ::
          :ok | {:error, atom() | Exception.t()}
  def set_database_setting(conn, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  def set_database_setting(%Conn{} = conn, key, value) do
    with :ok <- valid_setting_key(key), :ok <- valid_setting_value(value) do
      Admin.span(:set_database_setting, fn ->
        Admin.to_ok(
          Admin.command(conn, "set database setting #{conn.database} `#{key}` `#{value}`")
        )
      end)
    end
  end

  def open_database(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Open a closed database on the server. Validates `name`."
  @spec open_database(Conn.t(), String.t()) :: :ok | {:error, atom() | Exception.t()}
  def open_database(%Conn{} = conn, name),
    do:
      with_valid(name, fn ->
        Admin.span(:open_database, fn ->
          Admin.to_ok(Admin.command(conn, "open database #{name}"))
        end)
      end)

  def close_database(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Close an open database on the server. Validates `name`."
  @spec close_database(Conn.t(), String.t()) :: :ok | {:error, atom() | Exception.t()}
  def close_database(%Conn{} = conn, name),
    do:
      with_valid(name, fn ->
        Admin.span(:close_database, fn ->
          Admin.to_ok(Admin.command(conn, "close database #{name}"))
        end)
      end)

  def align_database(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc """
  Cluster-realign a database. **CLUSTER-ONLY** — a single-server node returns a server error
  (`java.lang.UnsupportedOperationException`, surfaced as `{:error, %Arcadic.Error{reason: :server_error}}`).
  Validates `name`.
  """
  @spec align_database(Conn.t(), String.t()) :: {:ok, map()} | {:error, atom() | Exception.t()}
  def align_database(%Conn{} = conn, name),
    do:
      with_valid(name, fn ->
        Admin.span(:align_database, fn -> Admin.command(conn, "align database #{name}") end)
      end)

  def check_database(conn, opts \\ [])

  def check_database(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Run `CHECK DATABASE [FIX]` on `conn.database`. `fix: true` repairs. Returns the integrity map."
  @spec check_database(Conn.t(), keyword()) :: {:ok, map()} | {:error, Exception.t()}
  def check_database(%Conn{} = conn, opts) do
    Opts.validate_keys!(opts, [:fix])
    # A truthy-but-not-true :fix (e.g. "true", 1) must not silently downgrade the REPAIR to a
    # report — reject value-free so the caller learns their option was ignored-shaped.
    case opts[:fix] do
      f when is_boolean(f) or is_nil(f) -> :ok
      _ -> raise(ArgumentError, "fix must be a boolean")
    end

    statement = if opts[:fix] == true, do: "CHECK DATABASE FIX", else: "CHECK DATABASE"

    Admin.span(:check_database, fn ->
      with {:ok, rows} <- Admin.sql(conn, statement), do: {:ok, List.first(rows, %{})}
    end)
  end

  def profiler(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @profiler_actions ~w(results start stop reset)a

  @doc "Control the server profiler. `action` ∈ #{inspect(@profiler_actions)}."
  @spec profiler(Conn.t(), atom()) :: {:ok, map()} | {:error, Exception.t()}
  def profiler(%Conn{} = conn, action) when action in @profiler_actions,
    do: Admin.span(:profiler, fn -> Admin.command(conn, "profiler #{action}") end)

  def profiler(%Conn{} = _conn, _action),
    do: raise(ArgumentError, "profiler action must be one of #{inspect(@profiler_actions)}")

  def shutdown(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc """
  Stops the server. A successful shutdown can close the connection before
  Arcadic receives a confirmation. If the call returns a transport error
  with reason `:closed`, verify the server state before retrying.
  """
  @spec shutdown(Conn.t()) :: :ok | {:error, Exception.t()}
  def shutdown(%Conn{} = conn),
    do: Admin.span(:shutdown, fn -> Admin.to_ok(Admin.command(conn, "shutdown")) end)

  def info!(conn, opts \\ [])

  def info!(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  # Bang variants for the new admin functions (raise on error; mirror create_database!/drop_database!).
  # `health?`/`database_exists?`/`ready?` are predicates — an Elixir name cannot be `health?!`, and
  # their existing convention carries no bang, so they are excluded.
  @spec info!(Conn.t(), keyword()) :: map()
  def info!(%Conn{} = conn, opts), do: bang(info(conn, opts))

  def metrics!(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @spec metrics!(Conn.t()) :: map()
  def metrics!(%Conn{} = conn), do: bang(metrics(conn))

  def events!(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @spec events!(Conn.t()) :: map()
  def events!(%Conn{} = conn), do: bang(events(conn))

  def set_server_setting!(conn, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @spec set_server_setting!(Conn.t(), String.t(), String.t()) :: :ok
  def set_server_setting!(%Conn{} = conn, key, value),
    do: bang(set_server_setting(conn, key, value))

  def set_database_setting!(conn, _, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @spec set_database_setting!(Conn.t(), String.t(), String.t()) :: :ok
  def set_database_setting!(%Conn{} = conn, key, value),
    do: bang(set_database_setting(conn, key, value))

  def open_database!(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @spec open_database!(Conn.t(), String.t()) :: :ok
  def open_database!(%Conn{} = conn, name), do: bang(open_database(conn, name))

  def close_database!(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @spec close_database!(Conn.t(), String.t()) :: :ok
  def close_database!(%Conn{} = conn, name), do: bang(close_database(conn, name))

  def align_database!(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @spec align_database!(Conn.t(), String.t()) :: map()
  def align_database!(%Conn{} = conn, name), do: bang(align_database(conn, name))

  def check_database!(conn, opts \\ [])

  def check_database!(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @spec check_database!(Conn.t(), keyword()) :: map()
  def check_database!(%Conn{} = conn, opts), do: bang(check_database(conn, opts))

  def profiler!(conn, _) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @spec profiler!(Conn.t(), atom()) :: map()
  def profiler!(%Conn{} = conn, action), do: bang(profiler(conn, action))

  def shutdown!(conn) when not is_struct(conn, Conn),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @spec shutdown!(Conn.t()) :: :ok
  def shutdown!(%Conn{} = conn), do: bang(shutdown(conn))

  defp guarded_database_exists?(conn, name) do
    with :ok <- Lease.check(conn), do: conn.transport.database_exists?(conn, name)
  end

  defp with_valid(name, fun) do
    case Identifier.validate(name) do
      :ok -> fun.()
      {:error, :invalid_identifier} = err -> err
    end
  end

  defp valid_setting_key(key) do
    case Identifier.validate_setting_key(key) do
      :ok -> :ok
      {:error, _} -> {:error, :invalid_setting_key}
    end
  end

  # Reject a backtick (breakout of the `k` `v` quoting), a backslash (ArcadeDB honors backslash-
  # escapes inside a quoted literal, so it could escape the closing backtick), and any control
  # character (C0 0x00-0x1F, DEL 0x7F, C1 0x80-0x9F) — the second-statement/newline vector. Non-ASCII
  # PRINTABLE (UTF-8) is inert inside the backtick quoting and is allowed: spec Decision 24 requires
  # rejecting only backtick + control, so a printable-ASCII-only guard was an unauthorized narrowing.
  defp valid_setting_value(v) when is_binary(v) do
    cond do
      not String.valid?(v) -> {:error, :invalid_setting_value}
      Regex.match?(~r/[\x00-\x1f\x7f-\x9f]/u, v) -> {:error, :invalid_setting_value}
      String.contains?(v, "`") or String.contains?(v, "\\") -> {:error, :invalid_setting_value}
      true -> :ok
    end
  end

  defp valid_setting_value(_), do: {:error, :invalid_setting_value}

  defp bang(:ok), do: :ok
  defp bang({:ok, value}), do: value
  defp bang({:error, %{__exception__: true} = error}), do: raise(error)

  defp bang({:error, reason}),
    do: raise(ArgumentError, "server operation failed: #{inspect(reason)}")
end
