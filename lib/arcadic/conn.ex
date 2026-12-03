# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Conn do
  @moduledoc """
  Connection handle for ArcadeDB — pure data, no process.

  HTTP has no per-connection state; Finch owns the socket pool and the ArcadeDB
  session (when inside a transaction) rides `session_id`. Build one with
  `Arcadic.connect/3`; derive a same-pool handle on another database with
  `with_database/2`.
  """

  alias Arcadic.{Identifier, Opts}
  alias Arcadic.Transport.{Bolt, Grpc, HTTP}

  @type consistency :: :eventual | :read_your_writes | :linearizable

  @type t :: %__MODULE__{
          base_url: String.t(),
          database: String.t(),
          auth: {String.t(), String.t()} | {:bearer, String.t()},
          session_id: String.t() | nil,
          transaction_progress: :atomics.atomics_ref() | nil,
          transaction_scope: reference() | nil,
          migration_lease: :ets.tid() | nil,
          transport: module(),
          transport_options: keyword(),
          timeout: pos_integer() | nil,
          request_timeout: pos_integer() | nil,
          consistency: consistency(),
          read_after: integer() | nil,
          hosts: [String.t()]
        }

  @enforce_keys [:base_url, :database, :auth]
  defstruct [
    :base_url,
    :database,
    :auth,
    :session_id,
    :transaction_progress,
    :transaction_scope,
    :migration_lease,
    :timeout,
    :request_timeout,
    :read_after,
    transport: HTTP,
    transport_options: [],
    consistency: :eventual,
    hosts: []
  ]

  @consistency_levels [:eventual, :read_your_writes, :linearizable]

  # Value-free opt-key allowlist (mirrors the query/command surface via Arcadic.Opts.validate_keys!/2).
  # An unknown key is a caller TYPO (e.g. `consistancy:`/`hosts` mis-spelled) that would otherwise be
  # silently ignored — for a connection-control opt that means the wrong default silently applies.
  @connect_opts [
    :auth,
    :transport,
    :transport_options,
    :timeout,
    :request_timeout,
    :consistency,
    :hosts
  ]

  @doc """
  Build a connection handle.

  ## Options
    * `:auth` — `{user, pass}`. REQUIRED (no default credential).
    * `:transport` — transport module (default `Arcadic.Transport.HTTP`).
    * `:transport_options` — keyword passed to the transport (`:finch`, `:plug`, `:timeout`, pool knobs).
    * `:timeout` — default per-call receive timeout (ms; max wait per received CHUNK).
    * `:request_timeout` — default per-call whole-response timeout (ms). Bounds the full
      response, defeating a peer that trickles chunks forever; `nil` (the default) leaves
      Finch's own default (`:infinity`) in place.
    * `:consistency` - read-consistency level: `:eventual` (default) | `:read_your_writes` |
      `:linearizable`. HTTP-only; a non-default level on a Bolt or gRPC conn raises.
    * `:hosts` - additional `http(s)` base URLs for multi-host availability failover
      (default `[]`). HTTP-only; a non-empty list on a Bolt or gRPC conn raises.

  A `base_url` carrying USERINFO (e.g. `http://user:pass@host`) together with an explicit
  `:auth` raises — the HTTP layer resolves that conflict silently (the URL credentials win
  over the header), which would defeat a caller deliberately overriding credentials.

  ## Examples

      iex> Arcadic.connect("http://localhost:2480", "mydb", auth: {"root", "x"}).database
      "mydb"

  """
  @spec new(String.t(), String.t(), keyword()) :: t()
  def new(base_url, database, opts \\ []) when is_binary(base_url) and is_binary(database) do
    Opts.validate_keys!(opts, @connect_opts)
    auth = opts[:auth] || raise ArgumentError, "Arcadic.connect/3 requires :auth {user, pass}"
    reject_userinfo_conflict!(base_url)
    transport = Keyword.get(opts, :transport, HTTP)
    validate_identifier!(database)
    validate_auth!(auth, transport)

    consistency = Keyword.get(opts, :consistency, :eventual)
    hosts = Keyword.get(opts, :hosts, [])
    validate_consistency!(consistency, transport)
    validate_hosts!(hosts, transport)

    %__MODULE__{
      base_url: String.trim_trailing(base_url, "/"),
      database: database,
      auth: auth,
      session_id: nil,
      transport: transport,
      transport_options: Keyword.get(opts, :transport_options, []),
      timeout: Keyword.get(opts, :timeout),
      request_timeout: Keyword.get(opts, :request_timeout),
      consistency: consistency,
      read_after: nil,
      hosts: Enum.map(hosts, &String.trim_trailing(&1, "/"))
    }
  end

  # A URL userinfo + an explicit :auth is a SILENT conflict at the HTTP layer: the URL
  # credentials override the Authorization header, so a caller overriding credentials via
  # :auth would silently send the URL's instead. Reject value-free at construction (never
  # echo the URL or the credentials).
  # Parsed with the LENIENT URI.parse (a total function), never URI.new — URI.new
  # rejects URLs Req still accepts (e.g. an unencoded `@` in a password), and a
  # parse-error fallthrough to :ok would fail this guard OPEN on exactly those URLs
  # (Req's own lenient URI.parse still extracts their userinfo and applies it as
  # overriding basic auth). Reject value-free (never echo the URL or credentials).
  defp reject_userinfo_conflict!(base_url) do
    case URI.parse(base_url) do
      %URI{userinfo: userinfo} when is_binary(userinfo) and userinfo != "" ->
        raise ArgumentError, "base_url userinfo conflicts with :auth — remove one"

      _ ->
        :ok
    end
  end

  def with_database(conn, _) when not is_struct(conn, __MODULE__),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Derive a same-pool handle on another database; validates and clears the session."
  @spec with_database(t(), String.t()) :: t()
  def with_database(%__MODULE__{migration_lease: lease}, _database) when not is_nil(lease),
    do: raise(ArgumentError, "a migration connection cannot change databases")

  def with_database(%__MODULE__{} = conn, database) when is_binary(database) do
    validate_identifier!(database)

    %{
      conn
      | database: database,
        session_id: nil,
        transaction_progress: nil,
        transaction_scope: nil
    }
  end

  def with_bearer(conn, _) when not is_struct(conn, __MODULE__),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Derive a Bearer-auth handle from a Basic one (typically after `Arcadic.Security.login/1`)."
  @spec with_bearer(t(), String.t()) :: t()
  def with_bearer(%__MODULE__{transport: Bolt}, _token),
    do: raise(ArgumentError, "bearer auth requires the HTTP transport")

  def with_bearer(%__MODULE__{transport: Grpc}, _token),
    do: raise(ArgumentError, "bearer auth requires the HTTP transport")

  def with_bearer(%__MODULE__{} = conn, token) when is_binary(token),
    do: %{
      conn
      | auth: {:bearer, token},
        session_id: nil,
        transaction_progress: nil,
        transaction_scope: nil
    }

  # A non-binary token would otherwise FunctionClauseError, echoing the token in the blame (Rule 3).
  def with_bearer(%__MODULE__{}, _token),
    do: raise(ArgumentError, "bearer token must be a string")

  def with_consistency(conn, _) when not is_struct(conn, __MODULE__),
    do: raise(ArgumentError, "expected an Arcadic.Conn as the first argument")

  @doc "Derive a handle with a read-consistency level; validates and clears the session. HTTP-only."
  @spec with_consistency(t(), consistency()) :: t()
  def with_consistency(%__MODULE__{transport: transport}, level)
      when transport in [Bolt, Grpc] and level != :eventual,
      do: raise(ArgumentError, "read-consistency requires the HTTP transport")

  def with_consistency(%__MODULE__{} = conn, level) do
    validate_consistency!(level, conn.transport)

    %{
      conn
      | consistency: level,
        session_id: nil,
        transaction_progress: nil,
        transaction_scope: nil
    }
  end

  defp validate_identifier!(database) do
    case Identifier.validate(database) do
      :ok -> :ok
      {:error, :invalid_identifier} -> raise ArgumentError, "invalid database identifier"
    end
  end

  # Bolt and gRPC authenticate from their own credential channels (Bolt: transport_options
  # :username/:password; gRPC: {user, pass} → x-arcade-* metadata), never a bearer token, so a
  # {:bearer, _} conn on either would SILENTLY drop the token and send blank/no creds — a fail-open.
  # Reject value-free at construction.
  defp validate_auth!({:bearer, _}, Bolt),
    do: raise(ArgumentError, "bearer auth requires the HTTP transport")

  defp validate_auth!({:bearer, _}, Grpc),
    do: raise(ArgumentError, "bearer auth requires the HTTP transport")

  defp validate_auth!(_auth, _transport), do: :ok

  # Consistency is an HTTP request header; a non-default level on Bolt would be a silent
  # no-op, so reject it value-free (mirrors with_bearer/2's Bolt rejection). Echo the
  # allowed set, never the offending value (Rule 3).
  defp validate_consistency!(:eventual, _transport), do: :ok

  defp validate_consistency!(level, transport)
       when transport in [Bolt, Grpc] and level in @consistency_levels and level != :eventual,
       do: raise(ArgumentError, "read-consistency requires the HTTP transport")

  defp validate_consistency!(level, _transport) when level in @consistency_levels, do: :ok

  defp validate_consistency!(_level, _transport),
    do:
      raise(
        ArgumentError,
        "unknown consistency; allowed: #{inspect(@consistency_levels)}"
      )

  # hosts are additional base URLs the failover fold replays the conn's credential to,
  # so they must be same-trust http(s) replicas — validate the SHAPE value-free at
  # construction (never echo the value). Multi-host is HTTP-only.
  defp validate_hosts!([], _transport), do: :ok

  defp validate_hosts!(_hosts, transport) when transport in [Bolt, Grpc],
    do: raise(ArgumentError, "multi-host failover requires the HTTP transport")

  defp validate_hosts!(hosts, _transport) when is_list(hosts) do
    Enum.each(hosts, &validate_host_url!/1)
  end

  defp validate_hosts!(_hosts, _transport),
    do: raise(ArgumentError, "hosts must be a list of http(s) base URLs")

  # Hosts are replayed with the conn's own credentials, so a userinfo-carrying host URL is the
  # same silent credential-override conflict as a userinfo base_url (the HTTP layer lets URL
  # creds win over the Authorization header) — reject userinfo here too, value-free.
  defp validate_host_url!(url) when is_binary(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: s, host: h, userinfo: ui}}
      when s in ["http", "https"] and is_binary(h) and h != "" and (is_nil(ui) or ui == "") ->
        :ok

      _ ->
        raise ArgumentError, "each host must be a userinfo-free http(s) base URL"
    end
  end

  defp validate_host_url!(_),
    do: raise(ArgumentError, "each host must be a userinfo-free http(s) base URL")

  defimpl Inspect do
    import Inspect.Algebra
    import Kernel, except: [inspect: 2]

    def inspect(conn, opts) do
      concat([
        "#Arcadic.Conn<",
        to_doc(
          %{
            base_url: conn.base_url,
            database: conn.database,
            auth: "[REDACTED]",
            session_id: if(conn.session_id, do: "[REDACTED]", else: nil),
            transport: conn.transport
          },
          opts
        ),
        ">"
      ])
    end
  end
end
