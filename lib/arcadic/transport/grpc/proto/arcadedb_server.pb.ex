# GENERATED — do not edit by hand.
# Source: ArcadeDB 26.11.1 grpc/src/main/proto/arcadedb-server.proto.
# Regenerate the message modules with protoc --elixir_out=OUT -I DIR arcadedb-server.proto
# and wrap the generated modules in the Protobuf availability check below.
if Code.ensure_loaded?(Protobuf) do
defmodule Com.Arcadedb.Grpc.TransactionIsolation do
  @moduledoc false

  use Protobuf,
    enum: true,
    full_name: "com.arcadedb.grpc.TransactionIsolation",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :READ_UNCOMMITTED, 0
  field :READ_COMMITTED, 1
  field :REPEATABLE_READ, 2
  field :SERIALIZABLE, 3
end

defmodule Com.Arcadedb.Grpc.TimeSeriesPrecision do
  @moduledoc false

  use Protobuf,
    enum: true,
    full_name: "com.arcadedb.grpc.TimeSeriesPrecision",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :TS_PRECISION_MILLISECONDS, 0
  field :TS_PRECISION_NANOSECONDS, 1
  field :TS_PRECISION_MICROSECONDS, 2
  field :TS_PRECISION_SECONDS, 3
end

defmodule Com.Arcadedb.Grpc.TimeSeriesAggregationType do
  @moduledoc false

  use Protobuf,
    enum: true,
    full_name: "com.arcadedb.grpc.TimeSeriesAggregationType",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :TS_AGG_UNSPECIFIED, 0
  field :TS_AGG_SUM, 1
  field :TS_AGG_AVG, 2
  field :TS_AGG_MIN, 3
  field :TS_AGG_MAX, 4
  field :TS_AGG_COUNT, 5
end

defmodule Com.Arcadedb.Grpc.ProjectionSettings.ProjectionEncoding do
  @moduledoc false

  use Protobuf,
    enum: true,
    full_name: "com.arcadedb.grpc.ProjectionSettings.ProjectionEncoding",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :PROJECTION_AS_LINK, 0
  field :PROJECTION_AS_MAP, 1
  field :PROJECTION_AS_JSON, 2
end

defmodule Com.Arcadedb.Grpc.StreamQueryRequest.RetrievalMode do
  @moduledoc false

  use Protobuf,
    enum: true,
    full_name: "com.arcadedb.grpc.StreamQueryRequest.RetrievalMode",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :CURSOR, 0
  field :MATERIALIZE_ALL, 1
  field :PAGED, 2
end

defmodule Com.Arcadedb.Grpc.InsertOptions.ConflictMode do
  @moduledoc false

  use Protobuf,
    enum: true,
    full_name: "com.arcadedb.grpc.InsertOptions.ConflictMode",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :CONFLICT_ERROR, 0
  field :CONFLICT_UPDATE, 1
  field :CONFLICT_IGNORE, 2
  field :CONFLICT_ABORT, 3
end

defmodule Com.Arcadedb.Grpc.InsertOptions.TransactionMode do
  @moduledoc false

  use Protobuf,
    enum: true,
    full_name: "com.arcadedb.grpc.InsertOptions.TransactionMode",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :PER_REQUEST, 0
  field :PER_BATCH, 1
  field :PER_STREAM, 2
  field :PER_ROW, 3
  field :NONE, 4
end

defmodule Com.Arcadedb.Grpc.GraphBatchRecord.Kind do
  @moduledoc false

  use Protobuf,
    enum: true,
    full_name: "com.arcadedb.grpc.GraphBatchRecord.Kind",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :VERTEX, 0
  field :EDGE, 1
end

defmodule Com.Arcadedb.Grpc.DatabaseCredentials do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.DatabaseCredentials",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :username, 1, type: :string
  field :password, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.TransactionContext do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TransactionContext",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :transaction_id, 1, type: :string, json_name: "transactionId"
  field :database, 2, type: :string
  field :begin, 3, type: :bool
  field :commit, 4, type: :bool
  field :rollback, 5, type: :bool
  field :timeout_ms, 6, type: :int64, json_name: "timeoutMs"
  field :read_only, 7, type: :bool, json_name: "readOnly"
end

defmodule Com.Arcadedb.Grpc.RowError do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.RowError",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :row_index, 1, type: :uint64, json_name: "rowIndex"
  field :code, 2, type: :string
  field :message, 3, type: :string
  field :field, 4, type: :string
end

defmodule Com.Arcadedb.Grpc.GrpcRecord.PropertiesEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GrpcRecord.PropertiesEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: Com.Arcadedb.Grpc.GrpcValue
end

defmodule Com.Arcadedb.Grpc.GrpcRecord do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GrpcRecord",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :rid, 1, type: :string
  field :type, 2, type: :string

  field :properties, 3,
    repeated: true,
    type: Com.Arcadedb.Grpc.GrpcRecord.PropertiesEntry,
    map: true
end

defmodule Com.Arcadedb.Grpc.GrpcValue do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GrpcValue",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  oneof :kind, 0

  field :bool_value, 1, type: :bool, json_name: "boolValue", oneof: 0
  field :int32_value, 2, type: :int32, json_name: "int32Value", oneof: 0
  field :int64_value, 3, type: :int64, json_name: "int64Value", oneof: 0
  field :float_value, 4, type: :float, json_name: "floatValue", oneof: 0
  field :double_value, 5, type: :double, json_name: "doubleValue", oneof: 0
  field :string_value, 6, type: :string, json_name: "stringValue", oneof: 0
  field :bytes_value, 7, type: :bytes, json_name: "bytesValue", oneof: 0

  field :timestamp_value, 8,
    type: Google.Protobuf.Timestamp,
    json_name: "timestampValue",
    oneof: 0

  field :list_value, 9, type: Com.Arcadedb.Grpc.GrpcList, json_name: "listValue", oneof: 0
  field :map_value, 10, type: Com.Arcadedb.Grpc.GrpcMap, json_name: "mapValue", oneof: 0

  field :embedded_value, 11,
    type: Com.Arcadedb.Grpc.GrpcEmbedded,
    json_name: "embeddedValue",
    oneof: 0

  field :link_value, 12, type: Com.Arcadedb.Grpc.GrpcLink, json_name: "linkValue", oneof: 0

  field :decimal_value, 13,
    type: Com.Arcadedb.Grpc.GrpcDecimal,
    json_name: "decimalValue",
    oneof: 0

  field :logical_type, 14, type: :string, json_name: "logicalType"
end

defmodule Com.Arcadedb.Grpc.GrpcList do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GrpcList",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :values, 1, repeated: true, type: Com.Arcadedb.Grpc.GrpcValue
end

defmodule Com.Arcadedb.Grpc.GrpcMap.EntriesEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GrpcMap.EntriesEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: Com.Arcadedb.Grpc.GrpcValue
end

defmodule Com.Arcadedb.Grpc.GrpcMap do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GrpcMap",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :entries, 1, repeated: true, type: Com.Arcadedb.Grpc.GrpcMap.EntriesEntry, map: true
end

defmodule Com.Arcadedb.Grpc.GrpcEmbedded.FieldsEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GrpcEmbedded.FieldsEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: Com.Arcadedb.Grpc.GrpcValue
end

defmodule Com.Arcadedb.Grpc.GrpcEmbedded do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GrpcEmbedded",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :type, 1, type: :string
  field :fields, 2, repeated: true, type: Com.Arcadedb.Grpc.GrpcEmbedded.FieldsEntry, map: true
end

defmodule Com.Arcadedb.Grpc.GrpcLink do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GrpcLink",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :rid, 1, type: :string
  field :type, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.GrpcDecimal do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GrpcDecimal",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :unscaled, 1, type: :sint64
  field :scale, 2, type: :int32
  field :unscaled_bytes, 3, type: :bytes, json_name: "unscaledBytes"
end

defmodule Com.Arcadedb.Grpc.ProjectionSettings do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ProjectionSettings",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :include_projections, 1, type: :bool, json_name: "includeProjections"

  field :projection_encoding, 2,
    type: Com.Arcadedb.Grpc.ProjectionSettings.ProjectionEncoding,
    json_name: "projectionEncoding",
    enum: true

  field :soft_limit_bytes, 3,
    proto3_optional: true,
    type: Google.Protobuf.Int32Value,
    json_name: "softLimitBytes"
end

defmodule Com.Arcadedb.Grpc.StreamQueryRequest.ParametersEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.StreamQueryRequest.ParametersEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: Com.Arcadedb.Grpc.GrpcValue
end

defmodule Com.Arcadedb.Grpc.StreamQueryRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.StreamQueryRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :query, 2, type: :string

  field :parameters, 3,
    repeated: true,
    type: Com.Arcadedb.Grpc.StreamQueryRequest.ParametersEntry,
    map: true

  field :credentials, 4, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :batch_size, 5, type: :int32, json_name: "batchSize"

  field :retrieval_mode, 6,
    type: Com.Arcadedb.Grpc.StreamQueryRequest.RetrievalMode,
    json_name: "retrievalMode",
    enum: true

  field :language, 7, type: :string
  field :transaction, 8, type: Com.Arcadedb.Grpc.TransactionContext
  field :projectionSettings, 9, type: Com.Arcadedb.Grpc.ProjectionSettings
end

defmodule Com.Arcadedb.Grpc.QueryResult do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.QueryResult",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :records, 1, repeated: true, type: Com.Arcadedb.Grpc.GrpcRecord
  field :total_records_in_batch, 2, type: :int32, json_name: "totalRecordsInBatch"
  field :running_total_emitted, 3, type: :int64, json_name: "runningTotalEmitted"
  field :is_last_batch, 4, type: :bool, json_name: "isLastBatch"
end

defmodule Com.Arcadedb.Grpc.VectorSearchRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.VectorSearchRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :index_name, 3, type: :string, json_name: "indexName"
  field :query_vector, 4, repeated: true, type: :float, json_name: "queryVector"
  field :query_indices, 5, repeated: true, type: :int32, json_name: "queryIndices"
  field :k, 6, type: :int32
  field :ef_search, 7, proto3_optional: true, type: :int32, json_name: "efSearch"
  field :filter, 8, type: :string
  field :sparse, 9, type: :bool
  field :transaction, 15, type: Com.Arcadedb.Grpc.TransactionContext
end

defmodule Com.Arcadedb.Grpc.SearchHit do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.SearchHit",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :rid, 1, type: :string
  field :record, 2, type: Com.Arcadedb.Grpc.GrpcRecord
  field :distance, 3, proto3_optional: true, type: :double
  field :score, 4, proto3_optional: true, type: :double
  field :sources, 5, repeated: true, type: :string
  field :depth, 6, proto3_optional: true, type: :int32
  field :path, 7, repeated: true, type: :string
end

defmodule Com.Arcadedb.Grpc.VectorSearchResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.VectorSearchResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :index_name, 1, type: :string, json_name: "indexName"
  field :sparse, 2, type: :bool
  field :scoring, 3, type: :string
  field :candidate_limit, 4, type: :int32, json_name: "candidateLimit"
  field :truncated, 5, type: :bool
  field :count, 6, type: :int32
  field :results, 7, repeated: true, type: Com.Arcadedb.Grpc.SearchHit
end

defmodule Com.Arcadedb.Grpc.HybridExpand do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.HybridExpand",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :edge_types, 1, repeated: true, type: :string, json_name: "edgeTypes"
  field :direction, 2, type: :string
  field :max_depth, 3, type: :int32, json_name: "maxDepth"
end

defmodule Com.Arcadedb.Grpc.HybridSearchRequest.WeightsEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.HybridSearchRequest.WeightsEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: :float
end

defmodule Com.Arcadedb.Grpc.HybridSearchRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.HybridSearchRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :vector_index_name, 3, type: :string, json_name: "vectorIndexName"
  field :query_vector, 4, repeated: true, type: :float, json_name: "queryVector"
  field :query_indices, 5, repeated: true, type: :int32, json_name: "queryIndices"
  field :k, 6, type: :int32
  field :ef_search, 7, proto3_optional: true, type: :int32, json_name: "efSearch"
  field :sparse, 8, type: :bool
  field :filter, 9, type: :string
  field :fulltext_query, 10, type: :string, json_name: "fulltextQuery"
  field :fulltext_index_name, 11, type: :string, json_name: "fulltextIndexName"
  field :fusion_strategy, 12, type: :string, json_name: "fusionStrategy"

  field :weights, 13,
    repeated: true,
    type: Com.Arcadedb.Grpc.HybridSearchRequest.WeightsEntry,
    map: true

  field :expand, 14, type: Com.Arcadedb.Grpc.HybridExpand
  field :transaction, 15, type: Com.Arcadedb.Grpc.TransactionContext
end

defmodule Com.Arcadedb.Grpc.HybridSearchResponse.LegsEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.HybridSearchResponse.LegsEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: Com.Arcadedb.Grpc.GrpcValue
end

defmodule Com.Arcadedb.Grpc.HybridSearchResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.HybridSearchResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :vector_index_name, 1, type: :string, json_name: "vectorIndexName"
  field :fulltext_index_name, 2, type: :string, json_name: "fulltextIndexName"
  field :sparse, 3, type: :bool
  field :scoring, 4, type: :string
  field :fused, 5, type: :bool
  field :fusion_strategy, 6, type: :string, json_name: "fusionStrategy"
  field :truncated, 7, type: :bool
  field :count, 8, type: :int32
  field :results, 9, repeated: true, type: Com.Arcadedb.Grpc.SearchHit

  field :legs, 10,
    repeated: true,
    type: Com.Arcadedb.Grpc.HybridSearchResponse.LegsEntry,
    map: true
end

defmodule Com.Arcadedb.Grpc.FullTextSearchRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.FullTextSearchRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :query_text, 3, type: :string, json_name: "queryText"
  field :index_name, 4, type: :string, json_name: "indexName"
  field :type_name, 5, type: :string, json_name: "typeName"
  field :properties, 6, repeated: true, type: :string
  field :limit, 7, type: :int32
  field :transaction, 8, type: Com.Arcadedb.Grpc.TransactionContext
end

defmodule Com.Arcadedb.Grpc.FullTextSearchResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.FullTextSearchResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :index_name, 1, type: :string, json_name: "indexName"
  field :similarity, 2, type: :string
  field :count, 3, type: :int32
  field :results, 4, repeated: true, type: Com.Arcadedb.Grpc.SearchHit
end

defmodule Com.Arcadedb.Grpc.BeginTransactionRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.BeginTransactionRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :isolation, 3, type: Com.Arcadedb.Grpc.TransactionIsolation, enum: true
end

defmodule Com.Arcadedb.Grpc.BeginTransactionResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.BeginTransactionResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :transaction_id, 1, type: :string, json_name: "transactionId"
  field :timestamp, 2, type: :int64

  field :effective_isolation, 3,
    type: Com.Arcadedb.Grpc.TransactionIsolation,
    json_name: "effectiveIsolation",
    enum: true
end

defmodule Com.Arcadedb.Grpc.CommitTransactionRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.CommitTransactionRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :transaction, 1, type: Com.Arcadedb.Grpc.TransactionContext
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.CommitTransactionResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.CommitTransactionResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :success, 1, type: :bool
  field :committed, 2, type: :bool
  field :message, 3, type: :string
  field :timestamp, 4, type: :int64
end

defmodule Com.Arcadedb.Grpc.RollbackTransactionRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.RollbackTransactionRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :transaction, 1, type: Com.Arcadedb.Grpc.TransactionContext
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.RollbackTransactionResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.RollbackTransactionResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :success, 1, type: :bool
  field :rolled_back, 2, type: :bool, json_name: "rolledBack"
  field :message, 3, type: :string
end

defmodule Com.Arcadedb.Grpc.DeleteRecordRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.DeleteRecordRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :rid, 2, type: :string
  field :credentials, 3, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :transaction, 4, type: Com.Arcadedb.Grpc.TransactionContext
end

defmodule Com.Arcadedb.Grpc.DeleteRecordResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.DeleteRecordResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :success, 1, type: :bool
  field :deleted, 2, type: :bool
  field :message, 3, type: :string
end

defmodule Com.Arcadedb.Grpc.ExecuteCommandRequest.ParametersEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ExecuteCommandRequest.ParametersEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: Com.Arcadedb.Grpc.GrpcValue
end

defmodule Com.Arcadedb.Grpc.ExecuteCommandRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ExecuteCommandRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :command, 2, type: :string

  field :parameters, 3,
    repeated: true,
    type: Com.Arcadedb.Grpc.ExecuteCommandRequest.ParametersEntry,
    map: true

  field :credentials, 4, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :transaction, 5, type: Com.Arcadedb.Grpc.TransactionContext
  field :language, 6, type: :string
  field :return_rows, 7, type: :bool, json_name: "returnRows"
  field :max_rows, 8, type: :int32, json_name: "maxRows"
  field :projectionSettings, 9, type: Com.Arcadedb.Grpc.ProjectionSettings
end

defmodule Com.Arcadedb.Grpc.ExecuteCommandResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ExecuteCommandResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :success, 1, type: :bool
  field :message, 2, type: :string
  field :affected_records, 3, type: :int64, json_name: "affectedRecords"
  field :execution_time_ms, 4, type: :int64, json_name: "executionTimeMs"
  field :records, 5, repeated: true, type: Com.Arcadedb.Grpc.GrpcRecord
  field :stats, 6, type: Com.Arcadedb.Grpc.QueryUpdateStats
end

defmodule Com.Arcadedb.Grpc.QueryUpdateStats do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.QueryUpdateStats",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :nodes_created, 1, type: :int32, json_name: "nodesCreated"
  field :nodes_deleted, 2, type: :int32, json_name: "nodesDeleted"
  field :relationships_created, 3, type: :int32, json_name: "relationshipsCreated"
  field :relationships_deleted, 4, type: :int32, json_name: "relationshipsDeleted"
  field :properties_set, 5, type: :int32, json_name: "propertiesSet"
  field :labels_added, 6, type: :int32, json_name: "labelsAdded"
  field :labels_removed, 7, type: :int32, json_name: "labelsRemoved"
  field :indexes_added, 8, type: :int32, json_name: "indexesAdded"
  field :indexes_removed, 9, type: :int32, json_name: "indexesRemoved"
  field :constraints_added, 10, type: :int32, json_name: "constraintsAdded"
  field :constraints_removed, 11, type: :int32, json_name: "constraintsRemoved"
  field :contains_updates, 12, type: :bool, json_name: "containsUpdates"
end

defmodule Com.Arcadedb.Grpc.ExecuteQueryRequest.ParametersEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ExecuteQueryRequest.ParametersEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: Com.Arcadedb.Grpc.GrpcValue
end

defmodule Com.Arcadedb.Grpc.ExecuteQueryRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ExecuteQueryRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :query, 2, type: :string

  field :parameters, 3,
    repeated: true,
    type: Com.Arcadedb.Grpc.ExecuteQueryRequest.ParametersEntry,
    map: true

  field :credentials, 4, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :transaction, 5, type: Com.Arcadedb.Grpc.TransactionContext
  field :limit, 6, type: :int32
  field :timeout_ms, 7, type: :int32, json_name: "timeoutMs"
  field :projectionSettings, 8, type: Com.Arcadedb.Grpc.ProjectionSettings
  field :language, 9, type: :string
end

defmodule Com.Arcadedb.Grpc.ExecuteQueryResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ExecuteQueryResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :results, 1, repeated: true, type: Com.Arcadedb.Grpc.QueryResult
  field :execution_time_ms, 2, type: :int64, json_name: "executionTimeMs"
  field :query_plan, 3, type: :string, json_name: "queryPlan"
end

defmodule Com.Arcadedb.Grpc.CreateRecordRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.CreateRecordRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :type, 3, type: :string
  field :record, 4, type: Com.Arcadedb.Grpc.GrpcRecord
  field :transaction, 5, type: Com.Arcadedb.Grpc.TransactionContext
end

defmodule Com.Arcadedb.Grpc.CreateRecordResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.CreateRecordResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :rid, 1, type: :string
end

defmodule Com.Arcadedb.Grpc.PropertiesUpdate.PropertiesEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.PropertiesUpdate.PropertiesEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: Com.Arcadedb.Grpc.GrpcValue
end

defmodule Com.Arcadedb.Grpc.PropertiesUpdate do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.PropertiesUpdate",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :properties, 1,
    repeated: true,
    type: Com.Arcadedb.Grpc.PropertiesUpdate.PropertiesEntry,
    map: true
end

defmodule Com.Arcadedb.Grpc.UpdateRecordRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.UpdateRecordRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  oneof :payload, 0

  field :database, 1, type: :string
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :rid, 3, type: :string
  field :record, 4, type: Com.Arcadedb.Grpc.GrpcRecord, oneof: 0
  field :partial, 5, type: Com.Arcadedb.Grpc.PropertiesUpdate, oneof: 0
  field :transaction, 6, type: Com.Arcadedb.Grpc.TransactionContext
end

defmodule Com.Arcadedb.Grpc.UpdateRecordResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.UpdateRecordResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :success, 1, type: :bool
  field :updated, 2, type: :bool
end

defmodule Com.Arcadedb.Grpc.LookupByRidRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.LookupByRidRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :rid, 3, type: :string
  field :transaction, 4, type: Com.Arcadedb.Grpc.TransactionContext
end

defmodule Com.Arcadedb.Grpc.LookupByRidResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.LookupByRidResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :found, 1, type: :bool
  field :record, 2, type: Com.Arcadedb.Grpc.GrpcRecord
end

defmodule Com.Arcadedb.Grpc.InsertError do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.InsertError",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :message, 1, type: :string
  field :row_index, 2, type: :int64, json_name: "rowIndex"
  field :code, 3, type: :string
  field :field, 4, type: :string
  field :leader_address, 5, type: :string, json_name: "leaderAddress"
end

defmodule Com.Arcadedb.Grpc.InsertSummary do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.InsertSummary",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :received, 1, type: :int64
  field :inserted, 2, type: :int64
  field :updated, 3, type: :int64
  field :ignored, 4, type: :int64
  field :failed, 5, type: :int64
  field :errors, 6, repeated: true, type: Com.Arcadedb.Grpc.InsertError
  field :execution_time_ms, 7, type: :int64, json_name: "executionTimeMs"
  field :started_at, 8, type: Google.Protobuf.Timestamp, json_name: "startedAt"
  field :finished_at, 9, type: Google.Protobuf.Timestamp, json_name: "finishedAt"
end

defmodule Com.Arcadedb.Grpc.InsertOptions do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.InsertOptions",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :target_class, 1, type: :string, json_name: "targetClass"
  field :key_columns, 2, repeated: true, type: :string, json_name: "keyColumns"

  field :conflict_mode, 3,
    type: Com.Arcadedb.Grpc.InsertOptions.ConflictMode,
    json_name: "conflictMode",
    enum: true

  field :update_columns_on_conflict, 4,
    repeated: true,
    type: :string,
    json_name: "updateColumnsOnConflict"

  field :transaction_mode, 5,
    type: Com.Arcadedb.Grpc.InsertOptions.TransactionMode,
    json_name: "transactionMode",
    enum: true

  field :server_batch_size, 6, type: :int32, json_name: "serverBatchSize"
  field :validate_only, 7, type: :bool, json_name: "validateOnly"
  field :database, 8, type: :string
  field :credentials, 9, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.BulkInsertRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.BulkInsertRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :options, 3, type: Com.Arcadedb.Grpc.InsertOptions
  field :rows, 4, repeated: true, type: Com.Arcadedb.Grpc.GrpcRecord
  field :transaction, 5, type: Com.Arcadedb.Grpc.TransactionContext
end

defmodule Com.Arcadedb.Grpc.InsertChunk do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.InsertChunk",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :options, 3, type: Com.Arcadedb.Grpc.InsertOptions
  field :transaction, 4, type: Com.Arcadedb.Grpc.TransactionContext
  field :session_id, 5, type: :string, json_name: "sessionId"
  field :chunk_seq, 6, type: :int64, json_name: "chunkSeq"
  field :rows, 7, repeated: true, type: Com.Arcadedb.Grpc.GrpcRecord
  field :last, 8, type: :bool
end

defmodule Com.Arcadedb.Grpc.InsertRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.InsertRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  oneof :msg, 0

  field :start, 1, type: Com.Arcadedb.Grpc.Start, oneof: 0
  field :chunk, 2, type: Com.Arcadedb.Grpc.InsertChunk, oneof: 0
  field :commit, 3, type: Com.Arcadedb.Grpc.Commit, oneof: 0
end

defmodule Com.Arcadedb.Grpc.Start do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.Start",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :options, 3, type: Com.Arcadedb.Grpc.InsertOptions
  field :transaction, 4, type: Com.Arcadedb.Grpc.TransactionContext
  field :session_id, 5, type: :string, json_name: "sessionId"
end

defmodule Com.Arcadedb.Grpc.Commit do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.Commit",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :session_id, 1, type: :string, json_name: "sessionId"
  field :commit, 2, type: :bool
  field :rollback, 3, type: :bool
end

defmodule Com.Arcadedb.Grpc.InsertResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.InsertResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  oneof :msg, 0

  field :started, 1, type: Com.Arcadedb.Grpc.Started, oneof: 0
  field :batch_ack, 2, type: Com.Arcadedb.Grpc.BatchAck, json_name: "batchAck", oneof: 0
  field :committed, 3, type: Com.Arcadedb.Grpc.Committed, oneof: 0
  field :error, 4, type: Com.Arcadedb.Grpc.InsertError, oneof: 0
end

defmodule Com.Arcadedb.Grpc.Started do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.Started",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :session_id, 1, type: :string, json_name: "sessionId"
end

defmodule Com.Arcadedb.Grpc.BatchAck do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.BatchAck",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :session_id, 1, type: :string, json_name: "sessionId"
  field :chunk_seq, 2, type: :int64, json_name: "chunkSeq"
  field :inserted, 3, type: :int64
  field :updated, 4, type: :int64
  field :ignored, 5, type: :int64
  field :failed, 6, type: :int64
  field :errors, 7, repeated: true, type: Com.Arcadedb.Grpc.InsertError
end

defmodule Com.Arcadedb.Grpc.Committed do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.Committed",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :summary, 1, type: Com.Arcadedb.Grpc.InsertSummary
end

defmodule Com.Arcadedb.Grpc.GraphBatchOptions do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GraphBatchOptions",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :batch_size, 1, type: :int32, json_name: "batchSize"
  field :light_edges, 2, type: :bool, json_name: "lightEdges"
  field :wal, 3, type: :bool
  field :parallel_flush, 4, proto3_optional: true, type: :bool, json_name: "parallelFlush"

  field :pre_allocate_edge_chunks, 5,
    proto3_optional: true,
    type: :bool,
    json_name: "preAllocateEdgeChunks"

  field :edge_list_initial_size, 6, type: :int32, json_name: "edgeListInitialSize"
  field :bidirectional, 7, proto3_optional: true, type: :bool
  field :commit_every, 8, type: :int32, json_name: "commitEvery"
  field :expected_edge_count, 9, type: :int32, json_name: "expectedEdgeCount"
  field :vertex_batch_size, 10, type: :int32, json_name: "vertexBatchSize"
  field :commit_retries, 11, proto3_optional: true, type: :int32, json_name: "commitRetries"

  field :commit_retry_delay_ms, 12,
    proto3_optional: true,
    type: :int64,
    json_name: "commitRetryDelayMs"

  field :return_id_mapping, 13, proto3_optional: true, type: :bool, json_name: "returnIdMapping"
end

defmodule Com.Arcadedb.Grpc.GraphBatchRecord.PropertiesEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GraphBatchRecord.PropertiesEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: Com.Arcadedb.Grpc.GrpcValue
end

defmodule Com.Arcadedb.Grpc.GraphBatchRecord do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GraphBatchRecord",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :kind, 1, type: Com.Arcadedb.Grpc.GraphBatchRecord.Kind, enum: true
  field :type_name, 2, type: :string, json_name: "typeName"
  field :temp_id, 3, type: :string, json_name: "tempId"
  field :from_ref, 4, type: :string, json_name: "fromRef"
  field :to_ref, 5, type: :string, json_name: "toRef"

  field :properties, 6,
    repeated: true,
    type: Com.Arcadedb.Grpc.GraphBatchRecord.PropertiesEntry,
    map: true
end

defmodule Com.Arcadedb.Grpc.GraphBatchChunk do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GraphBatchChunk",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :options, 3, type: Com.Arcadedb.Grpc.GraphBatchOptions
  field :records, 4, repeated: true, type: Com.Arcadedb.Grpc.GraphBatchRecord
end

defmodule Com.Arcadedb.Grpc.GraphBatchResult.IdMappingEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GraphBatchResult.IdMappingEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.GraphBatchResult do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GraphBatchResult",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :vertices_created, 1, type: :int64, json_name: "verticesCreated"
  field :edges_created, 2, type: :int64, json_name: "edgesCreated"
  field :elapsed_ms, 3, type: :int64, json_name: "elapsedMs"

  field :id_mapping, 4,
    repeated: true,
    type: Com.Arcadedb.Grpc.GraphBatchResult.IdMappingEntry,
    json_name: "idMapping",
    map: true

  field :id_mapping_omitted, 5, type: :bool, json_name: "idMappingOmitted"
  field :id_mapping_size, 6, type: :int64, json_name: "idMappingSize"
  field :partial_commit, 7, type: :bool, json_name: "partialCommit"
end

defmodule Com.Arcadedb.Grpc.TimeSeriesPoint.TagsEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesPoint.TagsEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: Com.Arcadedb.Grpc.GrpcValue
end

defmodule Com.Arcadedb.Grpc.TimeSeriesPoint.FieldsEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesPoint.FieldsEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: Com.Arcadedb.Grpc.GrpcValue
end

defmodule Com.Arcadedb.Grpc.TimeSeriesPoint do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesPoint",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :type, 1, type: :string
  field :timestamp, 2, type: :int64
  field :tags, 3, repeated: true, type: Com.Arcadedb.Grpc.TimeSeriesPoint.TagsEntry, map: true
  field :fields, 4, repeated: true, type: Com.Arcadedb.Grpc.TimeSeriesPoint.FieldsEntry, map: true
end

defmodule Com.Arcadedb.Grpc.TimeSeriesWriteRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesWriteRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :type, 3, type: :string
  field :precision, 4, type: Com.Arcadedb.Grpc.TimeSeriesPrecision, enum: true
  field :points, 5, repeated: true, type: Com.Arcadedb.Grpc.TimeSeriesPoint
end

defmodule Com.Arcadedb.Grpc.TimeSeriesWriteChunk do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesWriteChunk",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :type, 3, type: :string
  field :precision, 4, type: Com.Arcadedb.Grpc.TimeSeriesPrecision, enum: true
  field :points, 5, repeated: true, type: Com.Arcadedb.Grpc.TimeSeriesPoint
end

defmodule Com.Arcadedb.Grpc.TimeSeriesWriteSummary do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesWriteSummary",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :received, 1, type: :int64
  field :written, 2, type: :int64
  field :dropped, 3, type: :int64
  field :unknown_types, 4, repeated: true, type: :string, json_name: "unknownTypes"
  field :non_time_series_types, 5, repeated: true, type: :string, json_name: "nonTimeSeriesTypes"
  field :unavailable_types, 6, repeated: true, type: :string, json_name: "unavailableTypes"
  field :execution_time_ms, 7, type: :int64, json_name: "executionTimeMs"
  field :undeclared_keys, 8, repeated: true, type: :string, json_name: "undeclaredKeys"
  field :unreadable_values, 9, repeated: true, type: :string, json_name: "unreadableValues"
end

defmodule Com.Arcadedb.Grpc.TimeSeriesTagFilter.EqualsEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesTagFilter.EqualsEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: Com.Arcadedb.Grpc.GrpcValue
end

defmodule Com.Arcadedb.Grpc.TimeSeriesTagFilter do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesTagFilter",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :equals, 1,
    repeated: true,
    type: Com.Arcadedb.Grpc.TimeSeriesTagFilter.EqualsEntry,
    map: true
end

defmodule Com.Arcadedb.Grpc.TimeSeriesAggregationRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesAggregationRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :field, 1, type: :string
  field :type, 2, type: Com.Arcadedb.Grpc.TimeSeriesAggregationType, enum: true
  field :alias, 3, type: :string
end

defmodule Com.Arcadedb.Grpc.TimeSeriesAggregation do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesAggregation",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :bucket_interval_ms, 1, type: :int64, json_name: "bucketIntervalMs"
  field :requests, 2, repeated: true, type: Com.Arcadedb.Grpc.TimeSeriesAggregationRequest
  field :bucket_origin_ms, 3, type: :int64, json_name: "bucketOriginMs"
end

defmodule Com.Arcadedb.Grpc.TimeSeriesQueryRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesQueryRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :type, 3, type: :string
  field :from_timestamp, 4, proto3_optional: true, type: :int64, json_name: "fromTimestamp"
  field :to_timestamp, 5, proto3_optional: true, type: :int64, json_name: "toTimestamp"
  field :fields, 6, repeated: true, type: :string
  field :tags, 7, type: Com.Arcadedb.Grpc.TimeSeriesTagFilter
  field :limit, 8, type: :int32
  field :batch_size, 9, type: :int32, json_name: "batchSize"
  field :aggregation, 10, type: Com.Arcadedb.Grpc.TimeSeriesAggregation
  field :transaction, 11, type: Com.Arcadedb.Grpc.TransactionContext
end

defmodule Com.Arcadedb.Grpc.TimeSeriesRow do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesRow",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :values, 1, repeated: true, type: Com.Arcadedb.Grpc.GrpcValue
end

defmodule Com.Arcadedb.Grpc.TimeSeriesBucket do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesBucket",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :timestamp, 1, type: :int64
  field :values, 2, repeated: true, type: Com.Arcadedb.Grpc.GrpcValue
end

defmodule Com.Arcadedb.Grpc.TimeSeriesQueryResult do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesQueryResult",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :type, 1, type: :string
  field :columns, 2, repeated: true, type: :string
  field :aggregations, 3, repeated: true, type: :string
  field :rows, 4, repeated: true, type: Com.Arcadedb.Grpc.TimeSeriesRow
  field :buckets, 5, repeated: true, type: Com.Arcadedb.Grpc.TimeSeriesBucket
  field :running_total_emitted, 6, type: :int64, json_name: "runningTotalEmitted"
  field :last, 7, type: :bool
  field :truncated, 8, type: :bool
end

defmodule Com.Arcadedb.Grpc.TimeSeriesLatestRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesLatestRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :credentials, 2, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :type, 3, type: :string
  field :tags, 4, type: Com.Arcadedb.Grpc.TimeSeriesTagFilter
  field :transaction, 5, type: Com.Arcadedb.Grpc.TransactionContext
end

defmodule Com.Arcadedb.Grpc.TimeSeriesLatestResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TimeSeriesLatestResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :type, 1, type: :string
  field :columns, 2, repeated: true, type: :string
  field :found, 3, type: :bool
  field :latest, 4, type: Com.Arcadedb.Grpc.TimeSeriesRow
end

defmodule Com.Arcadedb.Grpc.PingRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.PingRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.PingResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.PingResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :ok, 1, type: :bool
  field :server_time_ms, 2, type: :int64, json_name: "serverTimeMs"
end

defmodule Com.Arcadedb.Grpc.GetServerInfoRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GetServerInfoRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.GetServerInfoResponse.FeaturesEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GetServerInfoResponse.FeaturesEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.GetServerInfoResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GetServerInfoResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :version, 1, type: :string
  field :edition, 2, type: :string
  field :start_time_ms, 3, type: :int64, json_name: "startTimeMs"
  field :uptime_ms, 4, type: :int64, json_name: "uptimeMs"
  field :http_port, 5, type: :int32, json_name: "httpPort"
  field :grpc_port, 6, type: :int32, json_name: "grpcPort"
  field :binary_port, 7, type: :int32, json_name: "binaryPort"
  field :databases_count, 8, type: :int32, json_name: "databasesCount"

  field :features, 9,
    repeated: true,
    type: Com.Arcadedb.Grpc.GetServerInfoResponse.FeaturesEntry,
    map: true
end

defmodule Com.Arcadedb.Grpc.ListDatabasesRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ListDatabasesRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.ListDatabasesResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ListDatabasesResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :databases, 1, repeated: true, type: :string
end

defmodule Com.Arcadedb.Grpc.ExistsDatabaseRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ExistsDatabaseRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :name, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.ExistsDatabaseResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ExistsDatabaseResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :exists, 1, type: :bool
end

defmodule Com.Arcadedb.Grpc.CreateDatabaseRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.CreateDatabaseRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :name, 2, type: :string
  field :type, 3, type: :string
  field :if_not_exists, 4, type: :bool, json_name: "ifNotExists"
end

defmodule Com.Arcadedb.Grpc.CreateDatabaseResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.CreateDatabaseResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :created, 1, type: :bool
end

defmodule Com.Arcadedb.Grpc.DropDatabaseRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.DropDatabaseRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :name, 2, type: :string
  field :if_exists, 3, type: :bool, json_name: "ifExists"
end

defmodule Com.Arcadedb.Grpc.DropDatabaseResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.DropDatabaseResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :dropped, 1, type: :bool
end

defmodule Com.Arcadedb.Grpc.GetDatabaseInfoRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GetDatabaseInfoRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :name, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.GetDatabaseInfoResponse.PropertiesEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GetDatabaseInfoResponse.PropertiesEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.GetDatabaseInfoResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GetDatabaseInfoResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :type, 2, type: :string
  field :records, 3, type: :int64
  field :classes, 4, type: :int32
  field :indexes, 5, type: :int32
  field :size_bytes, 6, type: :int64, json_name: "sizeBytes"

  field :properties, 7,
    repeated: true,
    type: Com.Arcadedb.Grpc.GetDatabaseInfoResponse.PropertiesEntry,
    map: true

  field :uncounted_types, 8, repeated: true, type: :string, json_name: "uncountedTypes"
end

defmodule Com.Arcadedb.Grpc.CreateUserRequest.DatabasesEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.CreateUserRequest.DatabasesEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: Com.Arcadedb.Grpc.UserGroups
end

defmodule Com.Arcadedb.Grpc.CreateUserRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.CreateUserRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :user, 2, type: :string
  field :password, 3, type: :string
  field :role, 4, type: :string, deprecated: true

  field :databases, 5,
    repeated: true,
    type: Com.Arcadedb.Grpc.CreateUserRequest.DatabasesEntry,
    map: true
end

defmodule Com.Arcadedb.Grpc.CreateUserResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.CreateUserResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :success, 1, type: :bool
  field :message, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.DeleteUserRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.DeleteUserRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :user, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.DeleteUserResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.DeleteUserResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :success, 1, type: :bool
  field :message, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.OpenDatabaseRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.OpenDatabaseRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :name, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.OpenDatabaseResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.OpenDatabaseResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3
end

defmodule Com.Arcadedb.Grpc.CloseDatabaseRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.CloseDatabaseRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :name, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.CloseDatabaseResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.CloseDatabaseResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3
end

defmodule Com.Arcadedb.Grpc.AlignDatabaseRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.AlignDatabaseRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :name, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.AlignDatabaseResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.AlignDatabaseResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3
end

defmodule Com.Arcadedb.Grpc.SetServerSettingRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.SetServerSettingRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :key, 2, type: :string
  field :value, 3, type: :string
end

defmodule Com.Arcadedb.Grpc.SetServerSettingResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.SetServerSettingResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3
end

defmodule Com.Arcadedb.Grpc.SetDatabaseSettingRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.SetDatabaseSettingRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :database, 2, type: :string
  field :key, 3, type: :string
  field :value, 4, type: :string
end

defmodule Com.Arcadedb.Grpc.SetDatabaseSettingResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.SetDatabaseSettingResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3
end

defmodule Com.Arcadedb.Grpc.UserGroups do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.UserGroups",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :groups, 1, repeated: true, type: :string
end

defmodule Com.Arcadedb.Grpc.UserInfo.DatabasesEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.UserInfo.DatabasesEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: Com.Arcadedb.Grpc.UserGroups
end

defmodule Com.Arcadedb.Grpc.UserInfo do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.UserInfo",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :name, 1, type: :string
  field :databases, 2, repeated: true, type: Com.Arcadedb.Grpc.UserInfo.DatabasesEntry, map: true
end

defmodule Com.Arcadedb.Grpc.ListUsersRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ListUsersRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.ListUsersResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ListUsersResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :users, 1, repeated: true, type: Com.Arcadedb.Grpc.UserInfo
end

defmodule Com.Arcadedb.Grpc.UserDatabases.DatabasesEntry do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.UserDatabases.DatabasesEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: Com.Arcadedb.Grpc.UserGroups
end

defmodule Com.Arcadedb.Grpc.UserDatabases do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.UserDatabases",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :databases, 1,
    repeated: true,
    type: Com.Arcadedb.Grpc.UserDatabases.DatabasesEntry,
    map: true
end

defmodule Com.Arcadedb.Grpc.UpdateUserRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.UpdateUserRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :user, 2, type: :string
  field :password, 3, proto3_optional: true, type: :string
  field :databases, 4, proto3_optional: true, type: Com.Arcadedb.Grpc.UserDatabases
end

defmodule Com.Arcadedb.Grpc.UpdateUserResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.UpdateUserResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :success, 1, type: :bool
  field :message, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.ListGroupsRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ListGroupsRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.ListGroupsResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ListGroupsResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :groups_json, 1, type: :string, json_name: "groupsJson"
end

defmodule Com.Arcadedb.Grpc.SaveGroupRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.SaveGroupRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :database, 2, type: :string
  field :name, 3, type: :string
  field :group_json, 4, type: :string, json_name: "groupJson"
end

defmodule Com.Arcadedb.Grpc.SaveGroupResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.SaveGroupResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :success, 1, type: :bool
  field :message, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.DeleteGroupRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.DeleteGroupRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :database, 2, type: :string
  field :name, 3, type: :string
end

defmodule Com.Arcadedb.Grpc.DeleteGroupResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.DeleteGroupResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :success, 1, type: :bool
  field :message, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.ApiTokenInfo do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ApiTokenInfo",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :name, 1, type: :string
  field :database, 2, type: :string
  field :expires_at, 3, type: :int64, json_name: "expiresAt"
  field :created_at, 4, type: :int64, json_name: "createdAt"
  field :permissions_json, 5, type: :string, json_name: "permissionsJson"
  field :token_hash, 6, type: :string, json_name: "tokenHash"
  field :token_suffix, 7, type: :string, json_name: "tokenSuffix"
  field :expired, 8, type: :bool
end

defmodule Com.Arcadedb.Grpc.ListApiTokensRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ListApiTokensRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.ListApiTokensResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ListApiTokensResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :tokens, 1, repeated: true, type: Com.Arcadedb.Grpc.ApiTokenInfo
end

defmodule Com.Arcadedb.Grpc.CreateApiTokenRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.CreateApiTokenRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :name, 2, type: :string
  field :database, 3, type: :string
  field :expires_at, 4, type: :int64, json_name: "expiresAt"
  field :permissions_json, 5, type: :string, json_name: "permissionsJson"
end

defmodule Com.Arcadedb.Grpc.CreateApiTokenResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.CreateApiTokenResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :token, 1, type: :string
  field :info, 2, type: Com.Arcadedb.Grpc.ApiTokenInfo
end

defmodule Com.Arcadedb.Grpc.DeleteApiTokenRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.DeleteApiTokenRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :token_hash, 2, type: :string, json_name: "tokenHash"
end

defmodule Com.Arcadedb.Grpc.DeleteApiTokenResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.DeleteApiTokenResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :success, 1, type: :bool
  field :message, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.GetBackupConfigRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GetBackupConfigRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.GetBackupConfigResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GetBackupConfigResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :enabled, 1, type: :bool
  field :config_json, 2, type: :string, json_name: "configJson"
  field :message, 3, type: :string
end

defmodule Com.Arcadedb.Grpc.SetBackupConfigRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.SetBackupConfigRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :config_json, 2, type: :string, json_name: "configJson"
end

defmodule Com.Arcadedb.Grpc.SetBackupConfigResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.SetBackupConfigResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3
end

defmodule Com.Arcadedb.Grpc.BackupInfo do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.BackupInfo",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :file_name, 1, type: :string, json_name: "fileName"
  field :size_bytes, 2, type: :int64, json_name: "sizeBytes"
  field :last_modified_ms, 3, type: :int64, json_name: "lastModifiedMs"
  field :timestamp, 4, type: :string
end

defmodule Com.Arcadedb.Grpc.ListBackupsRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ListBackupsRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :database, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.ListBackupsResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ListBackupsResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :backups, 2, repeated: true, type: Com.Arcadedb.Grpc.BackupInfo
  field :total_size, 3, type: :int64, json_name: "totalSize"
  field :total_count, 4, type: :int64, json_name: "totalCount"
end

defmodule Com.Arcadedb.Grpc.TriggerBackupRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TriggerBackupRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :database, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.TriggerBackupResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.TriggerBackupResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :backup_file, 1, type: :string, json_name: "backupFile"
end

defmodule Com.Arcadedb.Grpc.DeleteBackupRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.DeleteBackupRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :database, 2, type: :string
  field :file_name, 3, type: :string, json_name: "fileName"
end

defmodule Com.Arcadedb.Grpc.DeleteBackupResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.DeleteBackupResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3
end

defmodule Com.Arcadedb.Grpc.ProfilerStartRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ProfilerStartRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :timeout_seconds, 2, type: :int32, json_name: "timeoutSeconds"
end

defmodule Com.Arcadedb.Grpc.ProfilerStopRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ProfilerStopRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.ProfilerResetRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ProfilerResetRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.ProfilerResultsRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ProfilerResultsRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.ProfilerListRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ProfilerListRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.ProfilerLoadRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ProfilerLoadRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :file_name, 2, type: :string, json_name: "fileName"
end

defmodule Com.Arcadedb.Grpc.ProfilerStateResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ProfilerStateResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :recording, 1, type: :bool
  field :timeout_seconds, 2, type: :int32, json_name: "timeoutSeconds"
end

defmodule Com.Arcadedb.Grpc.ProfilerDocumentResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ProfilerDocumentResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :results_json, 1, type: :string, json_name: "resultsJson"
end

defmodule Com.Arcadedb.Grpc.ProfilerRunInfo do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ProfilerRunInfo",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :file_name, 1, type: :string, json_name: "fileName"
  field :size_bytes, 2, type: :int64, json_name: "sizeBytes"
  field :last_modified_ms, 3, type: :int64, json_name: "lastModifiedMs"
end

defmodule Com.Arcadedb.Grpc.ProfilerListResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ProfilerListResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :runs, 1, repeated: true, type: Com.Arcadedb.Grpc.ProfilerRunInfo
end

defmodule Com.Arcadedb.Grpc.RestoreBackupRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.RestoreBackupRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :database, 2, type: :string
  field :file_name, 3, type: :string, json_name: "fileName"
  field :target_database, 4, type: :string, json_name: "targetDatabase"
  field :overwrite, 5, type: :bool
end

defmodule Com.Arcadedb.Grpc.RestoreDatabaseRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.RestoreDatabaseRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :database, 2, type: :string
  field :url, 3, type: :string
end

defmodule Com.Arcadedb.Grpc.ImportDatabaseRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ImportDatabaseRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :database, 2, type: :string
  field :url, 3, type: :string
end

defmodule Com.Arcadedb.Grpc.RestoreProgress do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.RestoreProgress",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :completed, 1, type: :bool
  field :message, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.ImportProgress do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ImportProgress",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :completed, 1, type: :bool
  field :message, 2, type: :string
  field :parsed, 3, type: :int64
  field :vertices, 4, type: :int64
  field :edges, 5, type: :int64
  field :result_json, 6, type: :string, json_name: "resultJson"
end

defmodule Com.Arcadedb.Grpc.GetServerEventsRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GetServerEventsRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :file_name, 2, type: :string, json_name: "fileName"
end

defmodule Com.Arcadedb.Grpc.GetServerEventsResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GetServerEventsResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :events_json, 1, type: :string, json_name: "eventsJson"
  field :files, 2, repeated: true, type: :string
end

defmodule Com.Arcadedb.Grpc.ShutdownRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ShutdownRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :server_name, 2, type: :string, json_name: "serverName"
end

defmodule Com.Arcadedb.Grpc.ShutdownResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ShutdownResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3
end

defmodule Com.Arcadedb.Grpc.DisconnectClusterRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.DisconnectClusterRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.DisconnectClusterResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.DisconnectClusterResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3
end

defmodule Com.Arcadedb.Grpc.ConnectClusterRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ConnectClusterRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :server_address, 2, type: :string, json_name: "serverAddress"
end

defmodule Com.Arcadedb.Grpc.ConnectClusterResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ConnectClusterResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3
end

defmodule Com.Arcadedb.Grpc.AcceptDivergedDatabaseRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.AcceptDivergedDatabaseRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :database, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.AcceptDivergedDatabaseResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.AcceptDivergedDatabaseResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :database, 1, type: :string
  field :local_server, 2, type: :string, json_name: "localServer"
  field :applied_index, 3, type: :int64, json_name: "appliedIndex"
  field :divergence_cause, 4, type: :string, json_name: "divergenceCause"
  field :read_floor, 5, type: :int64, json_name: "readFloor"
end

defmodule Com.Arcadedb.Grpc.AcceptStaleSnapshotRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.AcceptStaleSnapshotRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.AcceptStaleSnapshotResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.AcceptStaleSnapshotResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :local_server, 1, type: :string, json_name: "localServer"
  field :read_floor, 2, type: :int64, json_name: "readFloor"
  field :snapshot_index, 3, type: :int64, json_name: "snapshotIndex"
  field :applied_index, 4, type: :int64, json_name: "appliedIndex"
end

defmodule Com.Arcadedb.Grpc.OperationProgressInfo do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.OperationProgressInfo",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :id, 1, type: :int64
  field :database, 2, type: :string
  field :operation, 3, type: :string
  field :step_name, 4, type: :string, json_name: "stepName"
  field :step_index, 5, type: :int32, json_name: "stepIndex"
  field :total_steps, 6, type: :int32, json_name: "totalSteps"
  field :done, 7, type: :int64
  field :total, 8, type: :int64
  field :percentage, 9, type: :int32
  field :started_on, 10, type: :int64, json_name: "startedOn"
  field :elapsed_ms, 11, type: :int64, json_name: "elapsedMs"
end

defmodule Com.Arcadedb.Grpc.GetProgressRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GetProgressRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
  field :database, 2, type: :string
end

defmodule Com.Arcadedb.Grpc.GetProgressResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.GetProgressResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :operations, 1, repeated: true, type: Com.Arcadedb.Grpc.OperationProgressInfo
end

defmodule Com.Arcadedb.Grpc.SessionInfo do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.SessionInfo",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :token, 1, type: :string
  field :user, 2, type: :string
  field :created_at, 3, type: :int64, json_name: "createdAt"
  field :last_update, 4, type: :int64, json_name: "lastUpdate"
  field :elapsed_ms, 5, type: :int64, json_name: "elapsedMs"
  field :source_ip, 6, type: :string, json_name: "sourceIp"
  field :user_agent, 7, type: :string, json_name: "userAgent"
  field :country, 8, type: :string
  field :city, 9, type: :string
end

defmodule Com.Arcadedb.Grpc.ListSessionsRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ListSessionsRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :credentials, 1, type: Com.Arcadedb.Grpc.DatabaseCredentials
end

defmodule Com.Arcadedb.Grpc.ListSessionsResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ListSessionsResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :sessions, 1, repeated: true, type: Com.Arcadedb.Grpc.SessionInfo
  field :count, 2, type: :int32
end

defmodule Com.Arcadedb.Grpc.HealthRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.HealthRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3
end

defmodule Com.Arcadedb.Grpc.HealthResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.HealthResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :ok, 1, type: :bool
end

defmodule Com.Arcadedb.Grpc.ReadyRequest do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ReadyRequest",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3
end

defmodule Com.Arcadedb.Grpc.ReadyResponse do
  @moduledoc false

  use Protobuf,
    full_name: "com.arcadedb.grpc.ReadyResponse",
    protoc_gen_elixir_version: "0.17.0",
    syntax: :proto3

  field :ready, 1, type: :bool
  field :reason, 2, type: :string
end
end
