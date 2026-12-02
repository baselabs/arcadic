# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.MigrationSourceTest do
  use ExUnit.Case, async: true

  alias Arcadic.MigrationSource

  @tag :tmp_dir
  test "loads .exs files ordered by version, including on a second load", %{tmp_dir: dir} do
    write_migration(dir, "a.exs", SourceTwenty, 20)
    write_migration(dir, "z.exs", SourceTen, 10)
    File.write!(Path.join(dir, "ignore.txt"), "not Elixir")

    assert {:ok, [SourceTen, SourceTwenty]} = MigrationSource.load(dir)
    assert {:ok, [SourceTen, SourceTwenty]} = MigrationSource.load(dir)
  end

  @tag :tmp_dir
  test "refuses two files declaring the same version", %{tmp_dir: dir} do
    write_migration(dir, "a.exs", SourceDuplicateA, 9)
    write_migration(dir, "b.exs", SourceDuplicateB, 9)

    assert {:error, {:duplicate_migration_versions, [9]}} = MigrationSource.load(dir)
  end

  defp write_migration(dir, file, mod, version) do
    File.write!(Path.join(dir, file), """
    defmodule #{inspect(mod)} do
      @behaviour Arcadic.Migration
      @impl true
      def version, do: #{version}
      @impl true
      def up(_conn), do: :ok
      @impl true
      def down(_conn), do: :ok
    end
    """)
  end
end
