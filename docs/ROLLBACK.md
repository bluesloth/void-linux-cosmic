# Rolling back the served repository

The final repository snapshot of each COSMIC epoch is archived as a GitHub
Release attached to its existing git tag:

| Release | Tag | Notes |
| --- | --- | --- |
| [COSMIC epoch 1.10.0](https://github.com/bluesloth/void-linux-cosmic/releases/tag/epoch-1.10.0) | `epoch-1.10.0` | Initial 1.10 snapshot |
| [COSMIC epoch 1.11.0 (r12)](https://github.com/bluesloth/void-linux-cosmic/releases/tag/epoch-1.11.0-r12) | `epoch-1.11.0-r12` | Final 1.11 snapshot; use this tag, not the initial `epoch-1.11.0` tag, which had known gaps |
| [COSMIC epoch 1.12.0](https://github.com/bluesloth/void-linux-cosmic/releases/tag/epoch-1.12.0) | `epoch-1.12.0` | Current release |

Each release attaches:

- `x86_64-repodata` — the exact signed repository index from the tag.
- `x86_64-repodata.sha256` — checksum for the attached index.
- `SHA256SUMS` — checksum manifest for every `.x86_64.xbps`,
  `.x86_64.xbps.sig2`, and `x86_64-repodata` in that tag snapshot.
- `ROLLBACK.md` — release-specific verification and restore steps.

## Verify the attached index

```sh
sha256sum -c x86_64-repodata.sha256
```

## Verify a full snapshot

`SHA256SUMS` describes the files at the tag, not the small release-asset
bundle. Extract the tag into a temporary directory and check there:

```sh
git archive epoch-1.12.0 | tar -x -C /tmp/cosmic-epoch-1.12.0
cp SHA256SUMS /tmp/cosmic-epoch-1.12.0/
(cd /tmp/cosmic-epoch-1.12.0 && sha256sum -c SHA256SUMS)
```

## Archive folder

Superseded builds are stored under `archive/` in the current `main` tree and
are not referenced by the live root `x86_64-repodata`. They are kept for
reference and manual downloads only; XBPS ignores that directory. Since
2026-12-26 it also holds the four non-COSMIC leftovers removed from the served
index (`discover-6.7.5_12`, `gnome-software-50.2_8`,
`gnome-software-devel-50.2_8`, `just-1.58.0_1`). When restoring from a tag, the
`git checkout` below pulls the tag's package files back to the repository
root; any copies under `archive/` are left untouched. The `epoch-1.12.0` tag
predates this cleanup, so restoring it also brings back the tag's original
37-entry signed index (`cb87b03f…`).

## Restore the served repository

GitHub Pages serves `https://bluesloth.github.io/void-linux-cosmic/` from the
root of `main`. To roll the live repository back, restore the tag's signed
index and package files, commit, and push:

```sh
git fetch --tags origin
git checkout epoch-1.10.0 -- x86_64-repodata '*.x86_64.xbps' '*.x86_64.xbps.sig2'
git status
git commit -m "repo: rollback index to epoch-1.10.0"
git push origin main
```

Substitute the desired tag (`epoch-1.11.0-r12` or `epoch-1.12.0` as
appropriate). The checkout restores the exact tag files without deleting
newer files that remain in the tree. Keep `x86_64-repodata` byte-identical —
do not re-sign it unless deliberately recreating the repository.

The repository signing key SHA-256 fingerprint is unchanged:

```text
83ffd154d1dee504ea384a0c31b12e072d5884f7f75eb950e30ace852d7d2e7b
```

XBPS does not automatically downgrade already-installed newer packages.
Existing systems on a later epoch need an explicit downgrade or reinstall
after the older index is restored.
