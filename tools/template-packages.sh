#!/bin/sh
# template-packages.sh - list every package provided by srcpkgs/*/template.
#
# Output is one sorted line per package:
#     <package-name> <package-name>-<version>_<revision>
#
# Both pkgname and the words in subpackages are included.  This is the single
# source of truth for the package allowlist used by publish.sh and
# check-repo.sh.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

for t in "$root"/srcpkgs/*/template; do
    [ -f "$t" ] || continue
    dir=${t%/template}
    dir=${dir##*/}
    awk -v fallback="$dir" '
        function trim(s) {
            sub(/^[ \t]+/, "", s)
            sub(/[ \t]+$/, "", s)
            return s
        }
        function unquote(s,   a, b) {
            s = trim(s)
            if (length(s) >= 2) {
                a = substr(s, 1, 1); b = substr(s, length(s), 1)
                if ((a == "\"" && b == "\"") || (a == "\047" && b == "\047"))
                    s = substr(s, 2, length(s) - 2)
            }
            return s
        }
        /^[ \t]*pkgname=/ {
            line = $0; sub(/^[ \t]*pkgname=/, "", line); pkgname = unquote(line); next
        }
        /^[ \t]*version=/ {
            line = $0; sub(/^[ \t]*version=/, "", line); version = unquote(line); next
        }
        /^[ \t]*revision=/ {
            line = $0; sub(/^[ \t]*revision=/, "", line); revision = unquote(line); next
        }
        /^[ \t]*subpackages=/ {
            line = $0; sub(/^[ \t]*subpackages=/, "", line); subs = unquote(line); next
        }
        END {
            if (pkgname == "") pkgname = fallback
            if (version == "") {
                printf "template-packages: %s: missing version\n", fallback > "/dev/stderr"
                exit 1
            }
            if (revision == "") revision = 1
            pkgver = version "_" revision
            print pkgname " " pkgname "-" pkgver
            if (subs != "") {
                n = split(subs, a, /[ \t]+/)
                for (i = 1; i <= n; i++) {
                    s = trim(a[i])
                    if (s != "") print s " " s "-" pkgver
                }
            }
        }
    ' "$t"
done | LC_ALL=C sort -u
