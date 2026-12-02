# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(Protobuf) do
  defmodule Arcadic.Transport.Grpc.ChannelPoolTest do
    use ExUnit.Case, async: true

    alias Arcadic.Transport.Grpc.ChannelPool

    test "a custom name is rejected because the transport resolves the pool by module name" do
      error = assert_raise ArgumentError, fn -> ChannelPool.start_link(name: MyApp.Pool) end
      assert Exception.message(error) =~ ":name"
    end
  end
end
