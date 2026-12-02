# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.Test.CIFormatter do
  @moduledoc false
  use GenServer

  @impl true
  def init(_options), do: {:ok, nil}

  @impl true
  def handle_cast({:test_started, test}, state) do
    IO.puts("\n#{inspect(test.module)}: #{test.name}")
    {:noreply, state}
  end

  def handle_cast(_event, state), do: {:noreply, state}
end
