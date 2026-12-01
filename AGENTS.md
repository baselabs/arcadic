<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Arcadic contributor agent guide

Use these rules when changing the Arcadic repository. The published
[usage rules](usage-rules.md) cover application code.

## Invariants

- Bind dynamic values as parameters. Validate any identifier or grammar token
  that enters statement text against a positive allowlist.
- Keep credentials, raw parameter values, response rows, database names,
  and caller data out of errors, logs, and telemetry. Report only structure
  such as status and normalized error class.
- Keep transport tenant-blind and framework-agnostic. The caller owns
  multitenancy, authorization, and data classification.
- Use ArcadeDB's native OpenCypher `MERGE` for upserts. Its server semantics
  and replay considerations are in [Load data](documentation/how-to/load-data.md).
- Maintain the verified HTTP wire behavior in `Arcadic.Transport.HTTP`.
  Read `lib/arcadic/transport/http.ex` and the integration tests before
  changing that behavior.

## Build and test

Use the GitHub-hosted workflows described in
[CONTRIBUTING.md](CONTRIBUTING.md). Builds, tests, and documentation generation
run on GitHub-hosted runners. Check the branch's completed quick run once.
Ask for landing only after the latest quick run is green. Land the exact
commit through the `kci/<full sha>` qualification run. Never push `main`.
Fix a red qualification forward in a new commit.

Stage named paths. Remove any landing branches and derived artifacts according
to the landing tool's cleanup report. Use `.tool-versions` for runtime
versions. CI jobs restore caches and the cache warmer writes them. Keep any
cache key or path change aligned across the warmer and its consumers. Leave
both the moving-server canary and the pinned qualification lane intact.

Use `mix deps.get --check-locked` in CI. Commit lock updates with dependency
edits. Keep workflow steps on `bash -eo pipefail` and called shell scripts
on `set -euo pipefail`. Propagate a failed check to the job. Fix or quarantine
a deterministic failing test in the change that finds it.

## Infrastructure and release

Read the organization's CI requirements before editing `.github/`, a
Dockerfile, a release script, or a secret. Obtain infrastructure review on
the branch and head commit before landing any such change. Send CI,
runner, or credential problems to the infrastructure maintainer.

Contributor work ends at `main`. The infrastructure maintainer handles
publication, tags, and release assets. For a release, provide the full
release commit, version, and green qualification run. Preserve the original
qualification run when retrying publication so it uses the same archives.
Keep credentials out of commands, messages, and logs. Never list process
arguments.

## Documentation

Follow the repository's documentation layout under `documentation/`. Keep
package entries aligned with `.github/hex-packages.json`. Install snippets
describe the advertised version and CI compares them to Hex requirements.
Keep charters, designs, and reviews in ignored `docs/` and public-repository
roadmaps in the ignored `.kimosabe/ROADMAP.md` path.
