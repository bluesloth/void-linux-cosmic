#!/bin/sh
# publish.sh - stage a signed xbps repository into this repo, commit it, tag it
# with the COSMIC epoch, and (optionally) push.
#
# This repository is both the packaging source and the served binary repo. The
# .xbps / .sig2 files and the <arch>-repodata index at the repo root are what
# GitHub Pages serves to the installer. This script automates the last mile:
#
#     build (optional) -> sign (optional) -> stage -> commit -> tag -> push
#
# Usage:
#     tools/publish.sh --from DIR [--push]
#     XBPS_DISTDIR=/path/to/void-packages tools/publish.sh --build [--push]
#
# `--from DIR` must be the complete, already-signed package set for the repo
# (all the *.x86_64.xbps you intend to serve, plus a fresh <arch>-repodata).
# Only packages defined by this repository's srcpkgs/*/template files are
# accepted; unrelated builds in a shared build directory are ignored with a
# warning.  Superseded builds of our own packages may stay in DIR, but only
# the newest build of each package is staged and advertised in the index (see
# "the index add list" below).  tools/check-repo.sh verifies the final root,
# signatures and index before anything is committed.
# `--build` runs tools/build-and-stage.sh first and stages what it produced.
#
# Options:
#     --from DIR        staging dir holding the built packages + index
#     --build            run tools/build-and-stage.sh first (needs XBPS_DISTDIR)
#     --arch ARCH        package architecture / index name (default: x86_64)
#     --resign           re-sign every package and the index (needs --privkey)
#     --privkey FILE     signing key for xbps-rindex (or $XBPS_SIGNING_KEY)
#     --signedby STR     signature identity (default below)
#     --message TEXT     extra commit-message text
#     --tag NAME         override the auto (epoch) tag
#     --dry-run          print the plan and exit without changing anything
#     --push             push the commit and tag (default: commit + tag locally)
#     -h, --help         this help
#
# The commit and tag are made with a fixed, non-PII identity (override with
# $PUBLISH_GIT_NAME / $PUBLISH_GIT_EMAIL), so a machine with no git identity
# configured cannot leak its local user@host.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
branch=main
arch=x86_64
from=""; build=0; resign=0; push=0; dry=0; tag_override=0
privkey=${XBPS_SIGNING_KEY:-}
signedby='bluesloth <bluesloth@users.noreply.github.com>'
message=""; tag=""
git_name=${PUBLISH_GIT_NAME:-Void Linux Cosmic}
git_email=${PUBLISH_GIT_EMAIL:-cosmic@localhost}

die() { printf 'publish: %s\n' "$1" >&2; exit "${2:-1}"; }

usage() {
    sed -n '2,/^set -eu/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --from)     [ $# -ge 2 ] || die "--from needs a directory"; from=$2; shift 2 ;;
        --build)    build=1; shift ;;
        --arch)     [ $# -ge 2 ] || die "--arch needs a value"; arch=$2; shift 2 ;;
        --resign)   resign=1; shift ;;
        --privkey)  [ $# -ge 2 ] || die "--privkey needs a path"; privkey=$2; shift 2 ;;
        --signedby) [ $# -ge 2 ] || die "--signedby needs a value"; signedby=$2; shift 2 ;;
        --message)  [ $# -ge 2 ] || die "--message needs text"; message=$2; shift 2 ;;
        --tag)      [ $# -ge 2 ] || die "--tag needs a name"; tag=$2; tag_override=1; shift 2 ;;
        --dry-run)  dry=1; shift ;;
        --push)     push=1; shift ;;
        -h|--help)  usage; exit 0 ;;
        *)          die "unknown option '$1' (try --help)" ;;
    esac
done

cd "$root"
[ -d .git ] || die "$root is not a git checkout"
[ -f PINS.md ] || die "PINS.md not found — wrong directory?"

# --- pre-flight: carried templates must be publishable ----------------------
[ -f tools/check-maintainer.sh ] || die "tools/check-maintainer.sh not found"
sh tools/check-maintainer.sh >/dev/null || die "check-maintainer.sh failed"

# --- the tracked epoch ------------------------------------------------------
epoch=$(sed -n 's/^Tracked epoch: `\([0-9][0-9.]*\)`.*/\1/p' PINS.md | head -n1)
[ -n "$epoch" ] || epoch=$(sed -n 's/^version=//p' srcpkgs/cosmic-session/template 2>/dev/null | head -n1)
[ -n "$epoch" ] || die "cannot determine the tracked epoch (PINS.md / cosmic-session template)"

# --- optional build ---------------------------------------------------------
if [ "$build" = 1 ]; then
    [ -n "${XBPS_DISTDIR:-}" ] || die "--build needs XBPS_DISTDIR set"
    [ "$dry" = 1 ] || tools/build-and-stage.sh
    if [ -z "$from" ]; then
        from=$(dirname "$(find "${XBPS_DISTDIR:-/nonexistent}/hostdir/binpkgs" \
            -maxdepth 2 -name "*.$arch.xbps" -print 2>/dev/null | head -n1)")
    fi
fi
[ -n "$from" ] || die "nothing to stage: pass --from DIR or --build"
[ -d "$from" ] || die "--from '$from' is not a directory"

pkgs=$(find "$from" -maxdepth 1 -name "*.$arch.xbps" -print 2>/dev/null | sort)
[ -n "$pkgs" ] || die "no *.$arch.xbps in $from"

# --- template package allowlist ---------------------------------------------
# The served repo is exactly this repository's own packages.  A shared
# void-packages hostdir/binpkgs can contain builds from other projects (the
# Discover/GNOME store repos, build tools such as just, ...).  Those must never
# be signed, indexed, or copied into this repository's root.
tpl_list=$(sh tools/template-packages.sh) || die "could not list packages from srcpkgs/*/template"
[ -n "$tpl_list" ] || die "no packages found in srcpkgs/*/template"
allowed_names=" $(printf '%s\n' "$tpl_list" | awk '{print $1}' | tr '\n' ' ')"
allowed_pkgs=""
unknown=""
for f in $pkgs; do
    b=${f##*/}
    b=${b%."$arch".xbps}
    n=${b%-*}
    case "$allowed_names" in
        *" $n "*) allowed_pkgs="$allowed_pkgs $f" ;;
        *)        unknown="$unknown $b" ;;
    esac
done
if [ -n "$unknown" ]; then
    printf 'publish: ignoring non-template package(s) in %s:%s\n' "$from" "$unknown" >&2
fi
[ -n "$allowed_pkgs" ] || die "no packages from srcpkgs/*/template found in $from"

# --- the index add list -----------------------------------------------------
# xbps-rindex -a is LAST-WINS for a given pkgname and the list is lexically
# sorted, so a stage holding both cosmic-store-1.11.0_9 and -1.11.0_10 adds
# _10 first and _9 last: the index then advertises _9 while the repo serves
# _10. epoch-1.11.0-r5 published exactly that (single-digit revisions had
# always happened to sort in build order, so the trap only appeared at _10).
# The index is keyed by pkgname and only ever advertises ONE build per name,
# so add the NEWEST build of each allowed name.  Root staging below copies
# only that advertised/newest set; superseded builds stay in DIR.
idx_names=""
for f in $allowed_pkgs; do
    b=${f##*/}
    b=${b%."$arch".xbps}
    n=${b%-*}
    case " $idx_names " in *" $n "*) ;; *) idx_names="$idx_names $n" ;; esac
done
idx_pkgs=""
idx_note=""
for n in $idx_names; do
    best=""; bestver=""; last=""
    for f in $allowed_pkgs; do
        b=${f##*/}
        b=${b%."$arch".xbps}
        [ "${b%-*}" = "$n" ] || continue
        last=$f
        v=${b##*-}
        if [ -z "$best" ]; then best=$f; bestver=$v; continue; fi
        rc=0
        xbps-uhelper cmpver "$v" "$bestver" >/dev/null 2>&1 || rc=$?
        if [ "$rc" -eq 1 ]; then best=$f; bestver=$v; fi
    done
    [ -n "$best" ] || continue
    idx_pkgs="$idx_pkgs $best"
    if [ "$best" != "$last" ]; then
        idx_note="$idx_note
   index: $n -> ${best##*/} (lexical order would have picked ${last##*/})"
    fi
done
[ -n "$idx_pkgs" ] || die "could not resolve any package for the index"

# The chosen newest build of every template package must match the template's
# version/revision, and every template must have a build in this stage.
selected=""
for f in $idx_pkgs; do
    b=${f##*/}
    b=${b%."$arch".xbps}
    selected="$selected $b"
done
mismatch=$(printf '%s\n' "$tpl_list" | awk -v sel=" $selected " '
    BEGIN { n = split(sel, a, " "); for (i = 1; i <= n; i++) if (a[i] != "") got[a[i]] = 1 }
    {
        want = $2
        if (!(want in got)) print "  missing build: " want
        seen[want] = 1
    }
    END {
        for (g in got) if (!(g in seen)) print "  not in templates: " g
    }
')
[ -z "$mismatch" ] || die "stage does not match srcpkgs/*/template versions:
$mismatch"
nsel=$(printf '%s\n' $selected | wc -l | tr -d ' ')

# --- resolve the next release tag (counting only tags on the remote) --------
if [ -z "$tag" ]; then
    base="epoch-$epoch"
    remote_tags=$(git ls-remote --tags --refs origin "refs/tags/$base" "refs/tags/$base-r*" 2>/dev/null \
        | sed 's#.*refs/tags/##' || true)
    if ! printf '%s\n' "$remote_tags" | grep -qx "$base"; then
        tag=$base
    else
        n=1
        for t in $remote_tags; do
            case "$t" in
                "$base"-r*)
                    r=${t#"$base"-r}
                    case "$r" in ''|*[!0-9]*) ;; *) [ "$r" -gt "$n" ] && n=$r ;; esac ;;
            esac
        done
        tag="$base-r$((n + 1))"
    fi
fi

printf 'publish: epoch %s -> tag %s (%s package(s) from %s)\n' \
    "$epoch" "$tag" "$nsel" "$from"

# --- sign (optional) --------------------------------------------------------
if [ -n "$privkey" ]; then
    [ "$dry" = 1 ] || printf 'signing %s package(s)\n' "$nsel"
    for f in $idx_pkgs; do
        if [ "$resign" = 1 ] || [ ! -f "$f.sig2" ]; then
            # NB: --sign-pkg -f is broken on some xbps builds (unlinks the
            # .sig2, then fails to recreate it). Remove any stale signature
            # ourselves, then sign without -f.
            [ "$dry" = 1 ] || { rm -f "$f.sig2"; xbps-rindex -S --privkey "$privkey" --signedby "$signedby" "$f" >/dev/null; }
        fi
    done
    if [ "$dry" = 1 ]; then
        printf '   would sign, regenerate and sign the %s index\n' "$arch"
    else
        printf 'regenerating the %s index from %s newest build(s)\n' \
            "$arch" "$nsel"
        # Rebuild from scratch: an old index in DIR must not keep entries for
        # packages that are no longer selected (or that never belonged here).
        rm -f "$from/$arch-repodata"
        xbps-rindex -f -a $idx_pkgs >/dev/null
        xbps-rindex -s --privkey "$privkey" --signedby "$signedby" "$from" >/dev/null
    fi
    [ -z "$idx_note" ] || printf '%s\n' "$idx_note"
else
    printf 'no --privkey: expecting pre-signed packages and a signed index\n'
fi

idx="$from/$arch-repodata"
[ "$dry" = 1 ] || [ -f "$idx" ] || die "no $arch-repodata in $from (build/sign first, or pass --privkey)"
[ "$dry" = 1 ] || sh tools/check-repo.sh --index "$idx" >/dev/null \
    || die "$arch-repodata does not match srcpkgs/*/template — refusing to stage it"

# --- stage ------------------------------------------------------------------
if [ "$dry" = 1 ]; then
    printf '   would copy the %s advertised package(s) + .sig2 and %s-repodata into %s/\n' "$nsel" "$arch" "$root"
    printf '   would commit with identity %s <%s> and tag %s\n' "$git_name" "$git_email" "$tag"
    if [ "$push" = 1 ]; then printf '   would push %s and the tag\n' "$branch"; fi
    exit 0
fi

# Stage only the newest build of each template package (the set the index
# advertises).  Superseded builds stay in DIR; archive/ is for old snapshots.
for f in $idx_pkgs; do
    b=${f##*/}
    cp -f "$f" "$root/$b" || die "copy of $b into the repo root failed"
    [ -f "$f.sig2" ] || die "missing $b.sig2 (sign first, or pass --privkey)"
    cp -f "$f.sig2" "$root/$b.sig2" || die "copy of $b.sig2 into the repo root failed"
done
cp -f "$idx" "$root/$arch-repodata" || die "copy of the index failed"

tools/check-repo.sh || die "served repository failed tools/check-repo.sh — nothing committed"

git add -A -- "*.$arch.xbps" "*.$arch.xbps.sig2" "$arch-repodata"

if git diff --cached --quiet -- "*.$arch.xbps" "*.$arch.xbps.sig2" "$arch-repodata"; then
    printf 'publish: served repository unchanged — nothing to commit\n'
    # a previous run may already have tagged this exact commit (e.g. the push
    # failed): reuse that tag instead of inventing a revision.
    if [ "$tag_override" = 0 ]; then
        lt=$(git tag --points-at HEAD 2>/dev/null \
            | grep -E "^epoch-${epoch}(-r[0-9]+)?$" | sort -V | tail -n1 || true)
        if [ -n "$lt" ]; then tag=$lt; fi
    fi
    if git rev-parse -q --verify "refs/tags/$tag" >/dev/null 2>&1; then
        printf 'publish: tag %s already exists\n' "$tag"
    else
        git -c user.name="$git_name" -c user.email="$git_email" \
            tag -a "$tag" -m "Release $tag" || die "tag failed"
        printf 'publish: tagged existing HEAD %s\n' "$tag"
    fi
else
    subject="repo: publish $arch repository (epoch $epoch)"
    names=$(git diff --cached --name-only -- "*.$arch.xbps" | sed 's#.*/##' | sort)
    body=$(printf 'Packages:\n%s' "$(printf '%s\n' "$names" | sed 's/^/- /')")
    if [ -n "$message" ]; then body=$(printf '%s\n\n%s' "$body" "$message"); fi
    msg=$(printf '%s\n\n%s' "$subject" "$body")
    git -c user.name="$git_name" -c user.email="$git_email" \
        commit -q -m "$msg" -- "*.$arch.xbps" "*.$arch.xbps.sig2" "$arch-repodata" \
        || die "commit failed"
    git -c user.name="$git_name" -c user.email="$git_email" \
        tag -a "$tag" -m "$subject" || die "tag failed"
    printf 'publish: committed %s, tagged %s\n' \
        "$(git rev-parse --short HEAD)" "$tag"
fi

# --- push -------------------------------------------------------------------
if [ "$push" = 1 ]; then
    git push origin "$branch" || die "push of $branch failed (not a fast-forward?)" 7
    git push origin "$tag" || die "push of tag $tag failed" 7
    printf 'OK: published %s to origin (%s, tag %s)\n' "$arch" "$branch" "$tag"
else
    printf 'OK: staged locally (NOT pushed; re-run with --push)\n'
    printf '   git push origin %s && git push origin %s\n' "$branch" "$tag"
fi
