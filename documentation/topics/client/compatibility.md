<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Compatibility

Use these requirements to choose an Elixir host, enable optional transports,
and select an ArcadeDB version for the features you use. Package ranges come
from the published Arcadic requirements. The compatibility jobs exercise the
dependency set each Elixir lane supports.

## Elixir and packages

| Dependency | Range | Floor | Reason |
| --- | --- | --- | --- |
| Elixir | `~> 1.16` | 1.16 | CI tests 1.16.3 on OTP 26 and 1.20.5 on OTP 29. The gRPC dependency chain through `grpc_core` and `googleapis` requires Elixir 1.18 or later. |
| `req` | `~> 0.7` | 0.7.0 | Default HTTP transport, with Finch as its connection pool. |
| `mint` | `~> 1.11` | 1.11.0 | Keeps the HTTP stack off releases affected by [CVE-2026-82728](https://cna.erlef.org/cves/CVE-2026-82728.html) and [CVE-2026-94194](https://cna.erlef.org/cves/CVE-2026-94194.html). |
| `jason` | `~> 1.4` | 1.4.0 | JSON encoding and decoding. |
| `telemetry` | `~> 1.0` | 1.0.0 | Spans and events. |
| `db_connection` (optional) | `>= 2.10.3 and < 3.0.0-0` | 2.10.3 | Native Bolt pooling. Includes the fix for [GHSA-gmmq-fw75-wq46](https://github.com/advisories/GHSA-gmmq-fw75-wq46). |
| `mint_web_socket` (optional) | `~> 1.0` | 1.0.0 | WebSocket change events. |
| `grpc` (optional) | `~> 1.1` | 1.1.0 | gRPC transport. Brings in `grpc_core` 1.1 or later with the fix for [CVE-2026-121808](https://cna.erlef.org/cves/CVE-2026-121808.html). |
| `protobuf` (optional) | `~> 0.17.1` | 0.17.1 | gRPC message encoding. Includes the fix for [CVE-2026-104635](https://cna.erlef.org/cves/CVE-2026-104635.html). |

## ArcadeDB

The integration suites exercise all three transports against ArcadeDB 26.11.1.
The daily canary exercises the moving `latest` image. Older versions have
feature-specific requirements.

| Feature | Range | Floor | Reason |
| --- | --- | --- | --- |
| HTTP, Bolt, and gRPC together | Qualified on 26.11.1 | No overall floor declared | The pinned image exercises the HTTP API, the Bolt and gRPC plugins, TLS lanes, and the shipped tutorials. |
| HTTP typed parameter wrappers | 26.5.1 and later | 26.5.1 | The server decodes the wrappers emitted by `Arcadic.Param`. |
| HTTP time-series API | 26.7.2 and later | 26.7.2 | Older servers return HTTP 404 for these routes. See [Time-series semantics](../server/time-series.md). |
| Bolt over TLS | 26.7.2 and later | 26.7.2 | Includes the server fix for a stalled handshake blocking the Bolt listener. [ArcadeDB issue 5106](https://github.com/ArcadeData/arcadedb/issues/5106) |
| Sparse vector index backfill | 26.10 and later | 26.10 | Older versions index new rows only. See [Search text and vectors](../../how-to/search-text-and-vectors.md). |
| Reject unknown time-series fields and tag keys | 26.10 and later | 26.10 | Earlier servers accept unknown fields as zero-filled rows or ignore an unknown tag key. |
| Local backup restore URL restriction | 26.10 and later | 26.10 | The server requires `arcadedb.server.restoreImportAllowLocalUrls=true` to allow a `file://` restore URL. See [Back up and restore a database](../../how-to/backup-restore.md). |
