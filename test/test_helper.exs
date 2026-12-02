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

# GitHub Actions sets CI=true. Print each test as it starts without --trace, which would run
# one test case at a time and ignore test timeouts.
if System.get_env("CI") == "true" do
  ExUnit.configure(formatters: [Arcadic.Test.CIFormatter, ExUnit.CLIFormatter])
end
