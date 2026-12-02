# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Migrator.Ledger do
  @moduledoc false

  alias Arcadic.{Conn, Error, TransportError}
  alias Arcadic.Migrator.Lease

  @type_name "_arcadic_migrations"
  @default_namespace "default"
  @started ["up_started", "down_started"]
  @statuses [nil, "done"] ++ @started
  @columns "version, status, holder, generation, floor, asserted_applied"
  @index "CREATE INDEX IF NOT EXISTS ON #{@type_name} (namespace, version) UNIQUE NULL_STRATEGY ERROR"

  @type row :: %{
          version: non_neg_integer(),
          status: String.t() | nil,
          holder: String.t() | nil,
          generation: non_neg_integer() | nil,
          floor: pos_integer() | nil,
          asserted?: boolean()
        }

  @spec default_namespace() :: String.t()
  def default_namespace, do: @default_namespace

  @spec prepare(Conn.t(), pid()) :: :ok | {:error, term()}
  def prepare(conn, lease) do
    with {:ok, _} <- sql(conn, "CREATE DOCUMENT TYPE #{@type_name} IF NOT EXISTS"),
         {:ok, _} <- sql(conn, "CREATE PROPERTY #{@type_name}.version IF NOT EXISTS LONG"),
         {:ok, _} <- sql(conn, "CREATE PROPERTY #{@type_name}.namespace IF NOT EXISTS STRING"),
         :ok <- backfill_namespaces(conn, lease),
         :ok <- refuse_duplicates(conn),
         {:ok, _} <- sql(conn, @index) do
      :ok
    end
  end

  @spec read(Conn.t(), String.t()) ::
          {:ok, [row()]}
          | {:error,
             Error.t() | TransportError.t() | {:duplicate_migration_versions, [integer()]}}
  def read(conn, namespace) do
    with_ledger(conn, fn -> read_rows(conn, namespace) end)
  end

  @spec read_drop_blocker(Conn.t()) :: {:ok, [row()]} | {:error, Error.t() | TransportError.t()}
  def read_drop_blocker(conn), do: with_ledger(conn, fn -> read_blocker(conn) end)

  defp read_blocker(conn) do
    # Filter before applying the limit, so unrelated history cannot hide a blocker.
    statement = """
    SELECT version, status, floor FROM #{@type_name}
    WHERE version IS NULL OR version <= :floor_version OR (status IS NOT NULL AND status <> :done)
    ORDER BY version LIMIT 1
    """

    with {:ok, rows} <- query(conn, statement, %{"floor_version" => 0, "done" => "done"}) do
      decode_rows(rows)
    end
  end

  defp with_ledger(conn, read) do
    with {:ok, types} <-
           query(conn, "SELECT name FROM schema:types WHERE name = :name", %{"name" => @type_name}) do
      case types do
        [] -> {:ok, []}
        [_] -> read.()
        _ -> {:error, %Error{reason: :unexpected_response, message: "invalid ledger type lookup"}}
      end
    end
  end

  defp read_rows(conn, namespace) do
    filter =
      if namespace == @default_namespace,
        do: "namespace = :namespace OR namespace IS NULL",
        else: "namespace = :namespace"

    with {:ok, rows} <-
           query(
             conn,
             """
             SELECT #{@columns}
             FROM #{@type_name} WHERE #{filter} ORDER BY version
             """,
             %{"namespace" => namespace}
           ),
         {:ok, decoded} <- decode_rows(rows),
         :ok <- report_duplicates(Enum.frequencies_by(decoded, & &1.version)) do
      {:ok, decoded}
    end
  end

  @spec started?(row()) :: boolean()
  def started?(%{status: status}), do: status in @started

  @spec version_row(non_neg_integer(), String.t()) :: row()
  def version_row(version, status) do
    %{
      version: version,
      status: status,
      holder: nil,
      generation: nil,
      floor: nil,
      asserted?: false
    }
  end

  @spec claim(Conn.t(), String.t(), row(), String.t(), map()) :: :ok | {:error, Exception.t()}
  def claim(tx, namespace, row, status, fence) do
    update(
      tx,
      namespace,
      row,
      "status = :status, holder = :holder, generation = :generation",
      Map.put(fence, "status", status)
    )
  end

  @spec insert(Conn.t(), String.t(), row(), map()) :: :ok | {:error, Exception.t()}
  def insert(tx, namespace, %{version: version} = row, fence) do
    params =
      Map.merge(fence, %{
        "namespace" => namespace,
        "version" => version,
        "status" => row.status,
        "floor" => row.floor,
        "asserted" => row.asserted?
      })

    case sql(
           tx,
           """
           INSERT INTO #{@type_name}
           SET namespace = :namespace, version = :version, status = :status,
             holder = :holder, generation = :generation, applied_at = sysdate(),
             floor = :floor, asserted_applied = :asserted
           """,
           params
         ) do
      {:ok, [%{"version" => ^version}]} -> :ok
      {:ok, _} -> transition_failed()
      {:error, error} -> {:error, error}
    end
  end

  @spec remove(Conn.t(), String.t(), row()) :: :ok | {:error, Exception.t()}
  def remove(tx, namespace, row) do
    {where, params} = expected(namespace, row)
    exact_count(sql(tx, "DELETE FROM #{@type_name} WHERE #{where}", params))
  end

  @spec assert_applied(Conn.t(), String.t(), row(), map()) :: :ok | {:error, Exception.t()}
  def assert_applied(tx, namespace, row, fence) do
    update(
      tx,
      namespace,
      row,
      "asserted_applied = true, holder = :holder, generation = :generation",
      fence
    )
  end

  @spec set_floor(Conn.t(), String.t(), row() | nil, pos_integer(), map()) ::
          :ok | {:error, Exception.t()}
  def set_floor(tx, namespace, nil, floor, fence) do
    row = %{version_row(0, "baseline") | floor: floor}
    insert(tx, namespace, row, fence)
  end

  def set_floor(tx, namespace, row, floor, fence) do
    update(
      tx,
      namespace,
      row,
      "floor = :floor, holder = :holder, generation = :generation",
      Map.put(fence, "floor", floor)
    )
  end

  @spec with_fence(row(), String.t(), map()) :: row()
  def with_fence(row, status, %{"holder" => holder, "generation" => generation}) do
    %{row | status: status, holder: holder, generation: generation}
  end

  defp backfill_namespaces(conn, lease) do
    case sql(conn, "SELECT count(*) AS count FROM #{@type_name} WHERE namespace IS NULL") do
      {:ok, [%{"count" => 0}]} ->
        :ok

      {:ok, [%{"count" => expected}]} when is_integer(expected) and expected > 0 ->
        Lease.fenced(lease, fn tx ->
          backfill(tx, expected)
        end)

      {:ok, _} ->
        transition_failed()

      {:error, error} ->
        {:error, error}
    end
  end

  defp backfill(tx, expected) do
    case sql(tx, "UPDATE #{@type_name} SET namespace = :namespace WHERE namespace IS NULL", %{
           "namespace" => @default_namespace
         }) do
      {:ok, [%{"count" => ^expected}]} -> :ok
      {:ok, _} -> transition_failed()
      {:error, error} -> {:error, error}
    end
  end

  defp refuse_duplicates(conn) do
    with {:ok, rows} <-
           sql(
             conn,
             "SELECT namespace, version, count(*) AS copies FROM #{@type_name} GROUP BY namespace, version"
           ) do
      duplicates =
        for %{"version" => version, "copies" => copies} <- rows,
            is_integer(version) and is_integer(copies) and copies > 1 do
          version
        end

      duplicate_versions(duplicates)
    end
  end

  defp report_duplicates(counts) do
    duplicates = for {version, copies} <- counts, copies > 1, do: version
    duplicate_versions(duplicates)
  end

  defp duplicate_versions([]), do: :ok

  defp duplicate_versions(versions),
    do: {:error, {:duplicate_migration_versions, Enum.sort(Enum.uniq(versions))}}

  defp decode_rows(rows) do
    Enum.reduce_while(rows, {:ok, []}, fn raw, {:ok, acc} ->
      case decode_row(raw) do
        {:ok, row} ->
          {:cont, {:ok, [row | acc]}}

        :error ->
          error = %Error{reason: :invalid_state, message: "invalid migration ledger row"}
          {:halt, {:error, error}}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      error -> error
    end
  end

  defp decode_row(%{"version" => 0, "status" => "baseline", "floor" => floor} = raw)
       when is_integer(floor) and floor > 0,
       do: {:ok, fields(raw)}

  defp decode_row(%{"version" => version} = raw) when is_integer(version) and version > 0 do
    case raw["status"] do
      status when status in @statuses -> {:ok, fields(raw)}
      _ -> :error
    end
  end

  defp decode_row(_), do: :error

  defp fields(raw) do
    %{
      version: raw["version"],
      status: raw["status"],
      holder: raw["holder"],
      generation: raw["generation"],
      floor: raw["floor"],
      asserted?: raw["asserted_applied"] == true
    }
  end

  defp update(conn, namespace, row, assignments, updates) do
    {where, params} = expected(namespace, row)
    params = Map.merge(params, updates)
    exact_count(sql(conn, "UPDATE #{@type_name} SET #{assignments} WHERE #{where}", params))
  end

  defp expected(namespace, row) do
    params = %{"namespace" => namespace, "version" => row.version}

    Enum.reduce(
      [status: row.status, holder: row.holder, generation: row.generation],
      {"namespace = :namespace AND version = :version", params},
      fn
        {field, nil}, {where, params} ->
          {where <> " AND #{field} IS NULL", params}

        {field, value}, {where, params} ->
          key = "old_#{field}"
          {where <> " AND #{field} = :#{key}", Map.put(params, key, value)}
      end
    )
  end

  defp exact_count({:ok, [%{"count" => 1}]}), do: :ok
  defp exact_count({:ok, _}), do: transition_failed()
  defp exact_count({:error, _} = error), do: error

  defp transition_failed do
    {:error,
     %Error{reason: :invalid_state, message: "ledger transition did not match exactly one row"}}
  end

  defp sql(conn, statement, params \\ %{}) do
    conn
    |> Arcadic.command(statement, params, language: "sql")
    |> redact_error()
  end

  defp query(conn, statement, params) do
    conn
    |> Arcadic.query(statement, params, language: "sql", limit: -1)
    |> redact_error()
  end

  defp redact_error({:error, %Error{http_status: status} = error}) when is_integer(status),
    do: {:error, %{error | detail: nil, message: nil}}

  defp redact_error(result), do: result
end
