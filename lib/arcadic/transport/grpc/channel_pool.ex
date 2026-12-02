# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(Protobuf) do
  defmodule Arcadic.Transport.Grpc.ChannelPool do
    @moduledoc """
    Caller-supervised cache of multiplexed HTTP/2 connections for unary
    `Arcadic.Transport.Grpc` calls.

    Add `{Arcadic.Transport.Grpc.ChannelPool, []}` to your supervision tree.
    Connections are shared by endpoint and TLS trust settings. They carry no
    database identity or credentials between calls. Connects run outside the
    pool process, and a closed connection is replaced on the next checkout.

    Without a pool, each unary call has its own connection. Cursors and
    client-streamed ingest open dedicated demand-read connections.
    """

    use GenServer

    alias Arcadic.Transport.Grpc.Connection
    alias Arcadic.TransportError

    @unavailable %TransportError{reason: :unavailable}

    @spec start_link(keyword()) :: GenServer.on_start()
    def start_link(opts) do
      if opts[:name] not in [nil, __MODULE__] do
        raise ArgumentError,
              "ChannelPool does not support a custom :name (the transport resolves it by module name)"
      end

      GenServer.start_link(__MODULE__, opts, name: __MODULE__)
    end

    @doc false
    def checkout(pool, endpoint, deadline) do
      case GenServer.call(pool, {:lookup, endpoint}) do
        {:ok, pid} ->
          {:ok, pid}

        :connect ->
          with {:ok, pid} <- Connection.start(endpoint, deadline, self()),
               do: register(pool, endpoint, pid)
      end
    catch
      :exit, _ -> {:error, @unavailable}
    end

    @impl true
    def init(_opts), do: {:ok, %{}}

    @impl true
    def handle_call({:lookup, endpoint}, _from, connections),
      do: {:reply, lookup(connections, endpoint), connections}

    def handle_call({:register, endpoint, pid}, _from, connections) do
      case lookup(connections, endpoint) do
        {:ok, _winner} = result ->
          {:reply, result, connections}

        :connect ->
          case Connection.adopt(pid, self()) do
            :ok -> {:reply, {:ok, pid}, Map.put(connections, endpoint, pid)}
            {:error, _} = error -> {:reply, error, connections}
          end
      end
    end

    defp lookup(connections, endpoint) do
      with pid when is_pid(pid) <- Map.get(connections, endpoint),
           true <- Process.alive?(pid) do
        {:ok, pid}
      else
        _ -> :connect
      end
    end

    defp register(pool, endpoint, pid) do
      case GenServer.call(pool, {:register, endpoint, pid}, :infinity) do
        {:ok, ^pid} = result ->
          result

        result ->
          Connection.close(pid)
          result
      end
    catch
      :exit, _ ->
        Connection.close(pid)
        {:error, @unavailable}
    end
  end
end
