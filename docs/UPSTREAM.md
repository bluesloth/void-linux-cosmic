# Upstream tracking

## The epoch model

COSMIC is released as **epochs**. The aggregate repository
[`pop-os/cosmic-epoch`](https://github.com/pop-os/cosmic-epoch) is a
submodule umbrella for the components, and every component repository carries
the **same** `epoch-X.Y.Z` tag. Our templates therefore key the whole set off
one number:

```
version=1.12.0
distfiles="https://github.com/pop-os/cosmic-session/archive/refs/tags/epoch-${version}.tar.gz"
```

Upstream tags we currently follow: `epoch-1.12.0` (latest stable).

## What `sync-upstream.sh` does

`tools/sync-upstream.sh` reads the `epoch-*` tags from `pop-os/cosmic-epoch`
(its single source of truth) and compares them with the pinned `version=` in
`srcpkgs/*/template`.

- **`--check`** (default) prints any template that is behind and exits `2`.
  Wire this into CI / the coordination drift check.
- **`--apply`** repins each epoch-tracking template:
  - `version=` is set to the new epoch *only* for packages that followed the
    previous epoch;
  - any literal `epoch-X.Y.Z` token in `distfiles=` is rewritten;
  - `checksum=` is recomputed from the downloaded tarball (cached in
    `distfiles/`, which is git-ignored);
  - `revision=` is reset to `1` when the template changes.
- **`--pins`** regenerates `PINS.md` from the current templates (no network).

Each template also ships a Void `update` file, so the standard
`xbps-src update-check` workflow works alongside this script.

## Special cases

**`libcosmic` is commit-pinned.** Its `distfiles` is a commit archive
(`archive/<sha>.tar.gz`), not an epoch tag, because libcosmic's tagged
releases lag the epoch that ships it. `sync-upstream.sh` reports it as
`commit-pinned (manual)` and never rewrites it. To advance it with an epoch
bump, derive the libcosmic revision from the epoch's components: the
aggregate repository no longer carries libcosmic as a submodule, but the
components that depend on libcosmic lock it in `Cargo.lock` as a
`source = "git+https://github.com/pop-os/libcosmic#<sha>"` entry. (Some
components, such as `cosmic-session`, `cosmic-randr` and `cosmic-screenshot`,
no longer depend on libcosmic and have no such entry.) Search the epoch's
component `Cargo.lock` files (after checking out the tag with submodules, or
in the extracted tarballs) and use the revision shared by the components
(`epoch-1.12.0` records
`be7937d5c2495d002311709d0e68c3f8f845265a` in every component that links it
except `cosmic-comp`, whose lock still pins its ancestor
`dd108aa99d7306110eef06da43eafc109e1ab151`):

```sh
# in a checkout of pop-os/cosmic-epoch at epoch-X.Y.Z with submodules
# initialized, or in a directory of extracted epoch tarballs:
for f in */Cargo.lock; do
    rev=$(grep -m1 -oE 'git\+https://github.com/pop-os/libcosmic[^"]*#[0-9a-f]{40}' "$f" | sed 's/.*#//')
    printf '%-36s %s\n' "${f%/Cargo.lock}" "${rev:-(no libcosmic)}"
done
```

then update `distfiles=` to
`https://github.com/pop-os/libcosmic/archive/<sha>.tar.gz` and refresh
`checksum=` (the tarball is cached by `--apply` if the URL is already updated,
or fetch it yourself and run `sha256sum`).

`libcosmic` also uses `build_style=cargo-gitmodules`, which is why the
repository carries `common/build-style/cargo-gitmodules.sh`.

## `pop-launcher` keeps its own version

`pop-launcher` has `version=1.2.7` (its own upstream version, from
`pop-os/launcher`) but is built from the COSMIC epoch tarball. `sync-upstream.sh`
repins the `epoch-X.Y.Z` token in its `distfiles=` but does **not** touch
`version=`.

## Meta packages

`cosmic-desktop-full` and `cosmic-desktop-minimal` have no `distfiles=`; their
`version=` simply tracks the epoch. Builds of either pull the rest of the set in
as dependencies.

## Carried patches

A few templates carry local patches under `srcpkgs/<pkg>/patches/`. Each
patch file documents its rationale and whether it is confirmed against the
current epoch. When bumping to a new epoch:

1. a patch that no longer applies (or whose rationale is gone) usually means
   upstream shipped the fix - verify, then drop it;
2. otherwise re-validate it against the new tree and keep it.

Carried patches today (all re-checked against `epoch-1.12.0` on 2026-12-25):

| package | patch | rationale / upstream status |
| --- | --- | --- |
| cosmic-applets | `remove_cosmic_store.patch` | Upstream's default app-list favorites list `com.system76.CosmicStore`, but neither meta-package installs the store: `cosmic-store` is optional here (with `cosmic-store-flatpak` as its flatpak-dependency variant), and the applet fabricates a launcher entry for an absent app id. Upstream favorites are unchanged in 1.12.0. Drop if the store joins a meta-package. |
| cosmic-comp | `fix-corner-radius-redraw.patch` | Upstream's `set_corner_radius` / `unset_corner_radius` / `set_padding` / `unset_padding` handlers are still no-op stubs, so rounded-corner changes don't trigger a repaint. The patch forces a redraw on each handler. Confirmed still needed against 1.12.0. |
| cosmic-greeter | `01_fix_username_dbus.patch` | D-Bus policy grants group `cosmic-greeter`, but the Void template creates `_cosmicgreeter`; point the policy at the real group. |
| cosmic-greeter | `02_fix_username_greetd.patch` | Upstream greetd config launches the unshipped `cosmic-greeter-start` wrapper as `cosmic-greeter`; run `cosmic-comp cosmic-greeter` directly as `_cosmicgreeter`. |
| cosmic-greeter | `03_fix_pam.patch` | Upstream PAM file uses Debian `common-*` fragments and `pam_selinux.so`; rewrite against Void's `system-login` stack and add `pam_elogind.so`. |
| cosmic-greeter | `04_justfile-remove-systemd.patch` | Upstream `just install` ships Debian/systemd sysusers, tmpfiles and start-wrapper files; strip those targets for Void/runit. |
| cosmic-greeter | `05_fix_username_mode_detection.patch` | Binary picks greeter-vs-locker mode by hardcoded `cosmic-greeter` username; accept `_cosmicgreeter` too. |
| cosmic-greeter | `disable-journald-logging.patch` | Remove the unconditional journald connection attempt in the daemon and greeter; runit hosts have no journald socket. |
| cosmic-greeter | `fix-session-picker-reset.patch` | Upstream resets the chosen session whenever username changes (even re-confirming the same user); only fall back to last-used session when the username actually changed. |
| cosmic-session | `bootstrap-xdg-runtime-dir.patch` | Bootstrap `XDG_RUNTIME_DIR` when starting from a TTY shell profile without a greeter; cosmic-comp panics if the directory is missing. |
| cosmic-session | `disable-journald-logging.patch` | Remove the unconditional journald logging attempt; runit hosts have no journald socket. |
| cosmic-session | `wait-for-settings-daemon-dbus-name.patch` | Wait for `com.system76.CosmicSettingsDaemon` on the session bus before starting dependent components, avoiding watcher startup races. |
| cosmic-store | `add-update-notifier.patch` | No upstream update notifier for the carried xbps backend: adds `--notifier`/`--updates` to the CLI, the `notifier` module declaration and FTL strings; the module body is `srcpkgs/cosmic-store/files/notifier.rs`, copied in by the template's `do_patch()`. Everything is `#[cfg(feature = "notify")]`-gated and default-on. Drop both halves if upstream grows a native notifier or xbps backend. |
| cosmic-store | `system-flatpak-remote.patch` | Upstream's Manage repositories panel only understands user-scope Flatpak sources, so a system-wide Flathub keeps offering "Add". Detect system-scope caches via `FlatpakSystem`, mark matching recommended sources enabled and route Remove through that backend, which spawns the root-only `files/cosmic-store-flatpak-remote` through pkexec (`auth_admin`, `argv1="remove"`, allowlisted names). Drop if upstream learns about system-scope remotes. |
| cosmic-store | `zz-add-system-flatpak.patch` | Makes Add symmetric with Remove: the two recommended sources are system-scope, so their root-only helper gains an `add` verb reading the package-owned `/usr/share/cosmic-store/flatpakrepo/` `.flatpakrepo` files for an allowlisted name, never a user-chosen file. Sixth polkit action (`argv1="add"`, `auth_admin`). Custom imports stay user-scope/unprivileged. |

`cosmic-store-flatpak` mirrors all three store patches, the custom
`files/` sources, and the helper/policy/flatpakrepo install, since it builds
the same store sources with an explicit runtime `flatpak` dependency.

Dropped in the 1.12.0 audit:

- `cosmic-settings/fix-default-theme-schema-v2.patch` - upstream 1.12.0 ships
  the v2 `list_button` schema files and updated Dark/Light palette defaults.
- `cosmic-store/fix-system-appstream-refresh.patch` - upstream 1.12.0 passes
  the real remote name to `update_appstream_sync()` and skips disabled remotes.

## Release procedure

```sh
tools/check-maintainer.sh              # identity gate
tools/sync-upstream.sh                 # drift check (exit 2 when behind)
tools/sync-upstream.sh --apply         # repin + refresh checksums + PINS.md
# re-verify every patch in the "Carried patches" table above, then rebuild
git diff --stat                        # review
XBPS_DISTDIR=/path/to/void-packages tools/build-and-stage.sh
tools/publish.sh --from DIR --privkey KEY          # sign + commit + tag locally
tools/publish.sh --from DIR --privkey KEY --push   # ...and push
```

`tools/publish.sh` signs the packages and the index with `xbps-rindex`, copies
the newest build of each package defined by `srcpkgs/*/template` plus its
`.sig2` file and the `<arch>-repodata` index into the repository root, verifies
the result with `tools/check-repo.sh`, commits them, and tags the release from
the tracked epoch (`epoch-<X.Y.Z>`, or `-r2`, `-r3`, … within the same epoch).
Non-template packages in a shared build directory are ignored with a warning;
`tools/check-repo.sh` fails if the root files or index do not match the
templates exactly. Update `CHANGELOG.md` as part of the release. Run without
`--push` to commit and tag locally, or with `--dry-run` to preview.

## Where the pieces live

- **this repository** - templates + tracking + build method, and the served
  binary repository at its root (built `.xbps` packages, their `.sig2`
  signatures and the `<arch>-repodata` index the installer consumes), published
  via GitHub Pages at <https://bluesloth.github.io/void-linux-cosmic/>;
- **installer / live** - the consumers.
