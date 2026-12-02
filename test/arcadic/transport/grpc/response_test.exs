# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(Protobuf) do
  defmodule Arcadic.Transport.Grpc.ResponseTest do
    use ExUnit.Case, async: true

    alias Arcadic.{Error, TransportError}
    alias Arcadic.Transport.Grpc.Response
    alias Com.Arcadedb.Grpc.{GraphBatchResult, PingResponse}

    test "a unary response needs exactly one message and terminal status" do
      response = open(PingResponse)
      {:ok, <<prefix::binary-size(3), body::binary>>} = Response.frame(%PingResponse{ok: true})
      response = Response.consume(response, {:data, prefix})
      response = Response.consume(response, {:data, body})

      assert {:error, %TransportError{reason: :outcome_unknown}} =
               Response.consume(response, :done)

      response = Response.consume(response, {:headers, [{"grpc-status", "0"}]})

      assert {:done, %Response{replies: [%PingResponse{ok: true}]}} =
               Response.consume(response, :done)
    end

    test "trailers-only OK is a complete empty response" do
      response =
        PingResponse
        |> Response.new(:raw)
        |> Response.consume({:status, 200})
        |> Response.consume(
          {:headers, [{"content-type", "application/grpc"}, {"grpc-status", "0"}]}
        )

      assert {:done, %Response{replies: []}} = Response.consume(response, :done)
    end

    test "a raw unary reply is decoded only after the owner delivers it" do
      {:ok, frame} = Response.frame(%PingResponse{ok: true})
      response = %{open(PingResponse) | arity: :raw}
      assert %Response{replies: [raw]} = Response.consume(response, {:data, frame})
      assert {:ok, %PingResponse{ok: true}} = Response.decode_reply(PingResponse, raw)
    end

    test "gzip data is decoded without relaxing the message size limit" do
      response = open(PingResponse, [{"grpc-encoding", "gzip"}])
      compressed = :zlib.gzip(PingResponse.encode(%PingResponse{ok: true}))
      frame = <<1, byte_size(compressed)::32, compressed::binary>>

      assert %Response{replies: [%PingResponse{ok: true}]} =
               Response.consume(response, {:data, frame})

      too_large = :zlib.gzip(:binary.copy(<<0>>, 16 * 1024 * 1024 + 1))
      frame = <<1, byte_size(too_large)::32, too_large::binary>>

      assert {:error, %TransportError{reason: :outcome_unknown}} =
               Response.consume(response, {:data, frame})

      assert {:error, %TransportError{reason: :outcome_unknown}} =
               Response.consume(response, {:data, <<0, 16 * 1024 * 1024 + 1::32>>})
    end

    test "the graph batch trailer yields only its partial-commit counts" do
      progress =
        %GraphBatchResult{
          partial_commit: true,
          vertices_created: 2,
          edges_created: 1,
          id_mapping: %{"record-value" => "#3:5"}
        }
        |> GraphBatchResult.encode()
        |> Base.encode64(padding: false)

      trailers = [{"grpc-status", "10"}, {"arcadedb-graph-batch-result-bin", progress}]
      response = Response.consume(open(GraphBatchResult), {:headers, trailers})

      assert {:error, error} = Response.consume(response, :done)

      assert error == %Error{
               reason: :partial_commit,
               batch_progress: %{partial_commit: true, vertices_created: 2, edges_created: 1}
             }
    end

    defp open(module, extra_headers \\ []) do
      module
      |> Response.new(:one)
      |> Response.consume({:status, 200})
      |> Response.consume({:headers, [{"content-type", "application/grpc"} | extra_headers]})
    end
  end
end
