# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.MigrationSource do
  @moduledoc """
  Loads trusted migration files from a directory at runtime, including in a release.

  Load files from the build's application assets, such as a directory under
  `:code.priv_dir/1`. Each `.exs` file must define at least one migration.
  Auxiliary modules in the same file are allowed. Files are loaded in filename
  order, then migrations are returned in version order. A loaded file is immutable
  for the lifetime of the VM. Deploy a new release to change loaded migrations.
  """

  @type duplicate_error :: {:duplicate_migration_versions, [pos_integer()]}

  @doc "Load immediate `.exs` children and return their migration modules."
  @spec load(Path.t()) ::
          {:ok, [module()]} | {:error, File.posix() | :invalid_migration_file | duplicate_error()}
  def load(dir) when is_binary(dir) do
    dir = Path.expand(dir)

    with {:ok, files} <- File.ls(dir),
         {:ok, modules} <- load_files(dir, files) do
      ordered(modules)
    end
  end

  @doc false
  @spec ordered([module()]) ::
          {:ok, [module()]} | {:error, :invalid_migration_file | duplicate_error()}
  def ordered(modules) do
    with {:ok, entries} <- entries(modules) do
      case duplicate_versions(entries) do
        [] -> {:ok, entries |> Enum.sort() |> Enum.map(&elem(&1, 1))}
        duplicates -> {:error, {:duplicate_migration_versions, duplicates}}
      end
    end
  end

  defp duplicate_versions(entries) do
    entries
    |> Enum.frequencies_by(&elem(&1, 0))
    |> Enum.flat_map(fn {version, count} -> if count > 1, do: [version], else: [] end)
    |> Enum.sort()
  end

  defp load_files(dir, files) do
    files
    |> Enum.filter(&String.ends_with?(&1, ".exs"))
    |> Enum.sort()
    |> Enum.reduce_while({:ok, []}, fn name, {:ok, acc} ->
      case load_file(Path.join(dir, name)) do
        {:ok, modules} -> {:cont, {:ok, modules ++ acc}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp load_file(file) do
    key = {__MODULE__, file}

    # Code.require_file/1 returns nil for already-required paths. Remember the
    # discovered modules so subsequent calls can return the same list.
    case :global.trans({key, self()}, fn -> cached_modules(file, key) end, [node()]) do
      :aborted -> {:error, :invalid_migration_file}
      result -> result
    end
  end

  defp cached_modules(file, key) do
    case :persistent_term.get(key, nil) do
      nil -> require_migrations(file, key)
      modules -> {:ok, modules}
    end
  end

  defp require_migrations(file, key) do
    modules =
      (Code.require_file(file) || [])
      |> Enum.map(&elem(&1, 0))
      |> Enum.filter(&migration?/1)

    case modules do
      [] ->
        {:error, :invalid_migration_file}

      modules ->
        :persistent_term.put(key, modules)
        {:ok, modules}
    end
  end

  defp entries(modules) do
    Enum.reduce_while(modules, {:ok, []}, fn mod, {:ok, acc} ->
      with true <- migration?(mod),
           version
           when is_integer(version) and version > 0 and version <= 9_223_372_036_854_775_807 <-
             mod.version() do
        {:cont, {:ok, [{version, mod} | acc]}}
      else
        _ -> {:halt, {:error, :invalid_migration_file}}
      end
    end)
  end

  defp migration?(mod) when is_atom(mod) do
    Code.ensure_loaded?(mod) and function_exported?(mod, :version, 0) and
      function_exported?(mod, :up, 1) and function_exported?(mod, :down, 1)
  end

  defp migration?(_), do: false
end
