#!/bin/sh
# tools/smoke-fetched-app.sh - compile an app that fetches its packages, for every desktop system.
#
#   tools/smoke-fetched-app.sh <blood> [app-dir] [target...]
#
# In this workspace every package is a local one, and a local package may call anything in `std`.
# A package that somebody else's app fetches is held to what its `Dep` grants. This check takes an
# app of this workspace (default: apps/bterm, which has `ui`, `ui.terminal`, `vt`, `pty`, `http` and
# `tls`), replaces each of its dependencies by the same package from a Git repository made of this
# checkout, with the same grants, and compiles it to LLVM IR for each target (default: Windows, macOS
# and Linux). Nothing is linked or run, so one computer can check all three.
#
# The packages come from this checkout and `std` from <blood>'s own std-store, so build both from it
# (a freshly built compiler needs BLOOD_STD_STORE, as for tools/smoke-real-pkg.sh).
#
# Exit status: 0 every target compiled, 1 one was refused, 2 bad usage.
set -eu
LC_ALL=C
export LC_ALL

die() {
    printf 'smoke-fetched-app: %s\n' "$*" >&2
    exit 2
}

[ $# -ge 1 ] || die "usage: $0 <blood> [app-dir] [target...]"
root=$(CDPATH='' cd -P -- "$(dirname -- "$0")/.." && pwd -P)
[ -f "$1" ] && [ -x "$1" ] || die "not an executable: $1"
blood=$(CDPATH='' cd -- "$(dirname -- "$1")" && pwd)/$(basename -- "$1")
shift
app=apps/bterm
[ $# -eq 0 ] || { app=$1; shift; }
[ -f "$root/$app/package.blood" ] || die "no package.blood in $root/$app"
[ $# -gt 0 ] || set -- x86_64-pc-windows-msvc aarch64-apple-darwin x86_64-unknown-linux-gnu

work=$(mktemp -d "${TMPDIR:-/tmp}/blood-fetched-app.XXXXXX")
trap 'chmod -R u+rwX "$work" 2>/dev/null || :; rm -rf "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
work=$(CDPATH='' cd -P -- "$work" && pwd -P)
mkdir "$work/repo" "$work/home" "$work/out"
cp -R "$root/pkg" "$work/repo/pkg"
printf 'Workspace { members: ["pkg/**"] }\n' > "$work/repo/workspace.blood"
cp -R "$root/$app" "$work/app"
HOME=$work/home GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export HOME GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM
git -C "$work/repo" init -q
git -C "$work/repo" add -A -f
git -C "$work/repo" -c user.name=smoke -c user.email=smoke@example.invalid commit -q -m packages
rev=$(git -C "$work/repo" rev-parse HEAD)

# `Dep { name: "ui.terminal"` lies in pkg/ui/terminal.
awk -v url="file://$work/repo" -v rev="$rev" '
    match($0, /Dep \{ name: "[a-z0-9_.]+"/) {
        head = substr($0, RSTART, RLENGTH)
        path = head
        sub(/^Dep \{ name: "/, "", path)
        sub(/"$/, "", path)
        gsub(/\./, "/", path)
        $0 = substr($0, 1, RSTART - 1) head ", source: .Git { url: \"" url "\", rev: \"" rev "\", path: \"pkg/" path "\" }" substr($0, RSTART + RLENGTH)
        deps++
    }
    { print }
    END { if (!deps) exit 1 }
' "$root/$app/package.blood" > "$work/app/package.blood" || die "$app has no dependencies"

cd "$work/app"
BLOOD_PKG_ALLOW_LOCAL=1 BLOOD_CACHE_DIR=$work/cache
export BLOOD_PKG_ALLOW_LOCAL BLOOD_CACHE_DIR
# An app also approves what its packages pass on to theirs. Blood names each missing approval; take them
# over, as somebody does who writes such a manifest.
if ! "$blood" pkg lock > "$work/lock" 2>&1; then
    awk '
        NR == FNR && sub(/^ *grants: */, "") { grants = grants "        " $0 "\n"; next }
        NR == FNR && sub(/^ *manifest: */, "") { split($0, part, "\""); dep[part[2]] = $0; next }
        NR == FNR { next }
        match($0, /Dep \{ name: "[a-z0-9_.]+"/) {
            split($0, part, "\"")
            if (part[2] in dep) $0 = "        " dep[part[2]]
        }
        /^    deps: \[/ && grants { print "    grants: [\n" grants "    ]" }
        { print }
    ' "$work/lock" package.blood > "$work/manifest"
    cp "$work/manifest" package.blood
    "$blood" pkg lock > "$work/lock" 2>&1 || { echo "FAIL $app: its packages cannot be fetched"; cat "$work/lock"; exit 1; }
fi
bad=0
for target in "$@"; do
    if "$blood" build --target "$target" --emit ir -o "$work/out/$target" > "$work/out/log" 2>&1; then
        printf 'ok   %s %s\n' "$app" "$target"
    else
        bad=1
        printf 'FAIL %s %s\n' "$app" "$target"
        tail -n 40 "$work/out/log"
    fi
done
exit $bad
