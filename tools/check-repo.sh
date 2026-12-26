#!/bin/sh
# check-repo.sh - verify the served repository root against srcpkgs/*/template.
#
# This repository's root must contain exactly the packages defined by its own
# templates: one newest build per package plus its .sig2 signature, and an
# <arch>-repodata index advertising exactly that same package set.  Files in
# archive/ are historical and are deliberately not checked.
#
# Catches leftovers from shared build directories (for example non-COSMIC
# packages from another store project) before they can be committed or served.
#
# Usage: tools/check-repo.sh [ROOT]
#        tools/check-repo.sh --index FILE
# With --index, only FILE's advertised package set is compared with templates
# (used by publish.sh before replacing the served root).  Otherwise the root
# files, signatures and <arch>-repodata index are all checked.
# Exit:  0 = match, 1 = mismatch or unreadable index, 2 = usage error.
set -u

mode=root
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
index=""
if [ "${1:-}" = "--index" ]; then
    [ $# -eq 2 ] || { printf 'Usage: %s --index FILE\n' "$0" >&2; exit 2; }
    mode=index
    index=$2
elif [ $# -gt 0 ]; then
    root=$1
fi
arch=x86_64
self_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

die() { printf 'check-repo: FAIL: %s\n' "$1" >&2; exit 1; }

# Decompress one member of the zstd-compressed index tar.  Prefer the zstd CLI;
# fall back to python3 + libzstd when the zstd binary is not installed.
zstd_cat() { # <archive> <member>
    if command -v zstd >/dev/null 2>&1; then
        zstd -d -c "$1" 2>/dev/null | tar -xOf - "$2" 2>/dev/null
        return $?
    fi
    command -v python3 >/dev/null 2>&1 || return 1
    python3 -c '
import ctypes, io, sys, tarfile
lib = ctypes.CDLL("libzstd.so.1")
lib.ZSTD_createDStream.restype = ctypes.c_void_p
lib.ZSTD_freeDStream.argtypes = [ctypes.c_void_p]
lib.ZSTD_initDStream.argtypes = [ctypes.c_void_p]
lib.ZSTD_decompressStream.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p]
lib.ZSTD_isError.argtypes = [ctypes.c_size_t]
lib.ZSTD_isError.restype = ctypes.c_uint
lib.ZSTD_CStreamOutSize.restype = ctypes.c_size_t
class Buf(ctypes.Structure):
    _fields_ = [("p", ctypes.c_void_p), ("size", ctypes.c_size_t), ("pos", ctypes.c_size_t)]
raw = open(sys.argv[1], "rb").read()
ds = lib.ZSTD_createDStream()
lib.ZSTD_initDStream(ds)
outsz = lib.ZSTD_CStreamOutSize()
buf = ctypes.create_string_buffer(outsz)
ib = Buf(ctypes.cast(ctypes.c_char_p(raw), ctypes.c_void_p), len(raw), 0)
chunks = []
while ib.pos < ib.size:
    ob = Buf(ctypes.cast(buf, ctypes.c_void_p), outsz, 0)
    rc = lib.ZSTD_decompressStream(ds, ctypes.byref(ob), ctypes.byref(ib))
    if lib.ZSTD_isError(rc):
        raise SystemExit(1)
    chunks.append(buf.raw[:ob.pos])
    if rc == 0 and ib.pos >= ib.size:
        break
lib.ZSTD_freeDStream(ds)
tf = tarfile.open(fileobj=io.BytesIO(b"".join(chunks)), mode="r:")
sys.stdout.buffer.write(tf.extractfile(sys.argv[2]).read())
' "$1" "$2" 2>/dev/null
}

[ -d "$root/srcpkgs" ] || die "$root/srcpkgs not found"
# Always read templates from the checkout containing this script (or ROOT when
# invoked from that checkout).  For a ROOT argument, use its own tools first.
if [ -f "$root/tools/template-packages.sh" ]; then
    tp="$root/tools/template-packages.sh"
else
    tp="$self_dir/template-packages.sh"
fi
[ -f "$tp" ] || die "tools/template-packages.sh missing"

tmp=$(mktemp -d) || die "cannot create temp directory"
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

sh "$tp" > "$tmp/expected.idx" || die "could not read srcpkgs/*/template"
[ -s "$tmp/expected.idx" ] || die "no packages found in srcpkgs/*/template"

# expected.idx: "<name> <name>-<pkgver>" (sorted by name).
report_list_diff() { # label expected actual
    if cmp -s "$2" "$3"; then
        return 0
    fi
    printf 'check-repo: FAIL: %s does not match srcpkgs/*/template\n' "$1" >&2
    LC_ALL=C comm -23 "$2" "$3" | sed 's/^/  missing:    /' >&2
    LC_ALL=C comm -13 "$2" "$3" | sed 's/^/  unexpected: /' >&2
    return 1
}

rc=0
if [ "$mode" = root ]; then
    awk -v a="$arch" '{ print $2 "." a ".xbps" }' "$tmp/expected.idx" | LC_ALL=C sort > "$tmp/expected.pkgs"
    awk -v a="$arch" '{ print $2 "." a ".xbps.sig2" }' "$tmp/expected.idx" | LC_ALL=C sort > "$tmp/expected.sigs"

    ( cd "$root" && find . -maxdepth 1 -type f -name "*.$arch.xbps" -print ) \
        | sed 's#^\./##' | LC_ALL=C sort > "$tmp/actual.pkgs"
    ( cd "$root" && find . -maxdepth 1 -type f -name "*.$arch.xbps.sig2" -print ) \
        | sed 's#^\./##' | LC_ALL=C sort > "$tmp/actual.sigs"

    report_list_diff "repository-root package set" "$tmp/expected.pkgs" "$tmp/actual.pkgs" || rc=1
    report_list_diff "repository-root signature set" "$tmp/expected.sigs" "$tmp/actual.sigs" || rc=1
fi

[ -n "$index" ] || index="$root/$arch-repodata"
if [ ! -f "$index" ]; then
    printf 'check-repo: FAIL: missing %s-repodata\n' "$arch" >&2
    rc=1
else
    if ! zstd_cat "$index" index.plist > "$tmp/index.plist"; then
        printf 'check-repo: FAIL: cannot read index.plist from %s-repodata\n' "$arch" >&2
        rc=1
    else
        awk '
            BEGIN { depth = 0; pkg = ""; pv = ""; want = 0 }
            /^<dict>$/ { depth = 1; next }
            /^\t<dict>$/ { depth = 2; next }
            /^\t<\/dict>$/ {
                if (depth == 2 && pkg != "") print pkg " " pv
                pkg = ""; pv = ""; want = 0; depth = 1
                next
            }
            depth == 1 && /^\t<key>.*<\/key>$/ {
                line = $0
                sub(/^\t<key>/, "", line)
                sub(/<\/key>$/, "", line)
                pkg = line; pv = ""; want = 0
                next
            }
            depth == 2 && /^\t\t<key>pkgver<\/key>$/ { want = 1; next }
            depth == 2 && want && /^\t\t<string>/ {
                line = $0
                sub(/^\t\t<string>/, "", line)
                sub(/<\/string>.*$/, "", line)
                pv = line; want = 0
                next
            }
        ' "$tmp/index.plist" | LC_ALL=C sort > "$tmp/actual.idx"
        report_list_diff "served index package set" "$tmp/expected.idx" "$tmp/actual.idx" || rc=1
    fi
fi

if [ "$rc" -ne 0 ]; then
    if [ "$mode" = index ]; then
        printf 'check-repo: index package set must match srcpkgs/*/template exactly\n' >&2
    else
        printf 'check-repo: repository root and index must match srcpkgs/*/template exactly\n' >&2
    fi
    exit 1
fi

n=$(wc -l < "$tmp/expected.idx" | tr -d ' ')
if [ "$mode" = index ]; then
    printf 'OK: index matches %s template package(s)\n' "$n"
else
    printf 'OK: %s template package(s) match root files, signatures and index\n' "$n"
fi
