<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Verify release archives

Use this guide when you download an Arcadic package or documentation archive
outside the package manager and want to check its provenance.

1. Download the package and documentation archives and `SHA256SUMS` from the
   [GitHub release](https://github.com/baselabs/arcadic/releases).
2. Run `sha256sum --check SHA256SUMS` from the download directory.
3. Compare the package SHA-256 with the checksum for the same version on
   [Hex](https://hex.pm/packages/arcadic). Compare the commit in the
   documentation archive's `release.json` with the GitHub release tag.
