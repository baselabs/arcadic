# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

ExUnit.start(
  exclude: [
    :integration,
    :integration_ws,
    :integration_bolt,
    :integration_bolt_tls,
    :integration_shutdown,
    :integration_ts,
    :integration_grpc,
    :integration_grpc_tls
  ]
)
