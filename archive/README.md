# Superseded package archive

This directory holds `.x86_64.xbps` builds and their `.sig2` signatures that
were moved out of the repository root after newer builds replaced them in the
served `x86_64-repodata` index.

They are kept for reference and manual download only:

- XBPS does **not** read this directory; it only uses the signed
  `x86_64-repodata` at the repository root.
- The files are still served by GitHub Pages at
  <https://bluesloth.github.io/void-linux-cosmic/archive/> for direct manual
  download.
- Full epoch snapshots remain available from the git tags and the rollback
  GitHub Releases; see [`../docs/ROLLBACK.md`](../docs/ROLLBACK.md).

The initial archive move on 2026-12-26 relocated the 92 superseded builds and
92 signatures (184 files) displaced by the `epoch-1.12.0` publish. The live
index and package set at the repository root were unchanged.
