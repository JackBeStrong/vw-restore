#!/usr/bin/env bash
# Restore a Vaultwarden backup using only the master password.
#
# Usage: bash restore.sh <backup.tar.xz.age> <output-folder>
#
# - Picks the vw-key binary for this machine from bin/ and checks its SHA-256
#   against bin/SHA256SUMS, then runs its selftest.
# - Asks for the master password (typed at the terminal, never echoed).
# - Decrypts straight into tar: the unencrypted archive is never written to disk.
# - Extracts into a temporary folder next to <output-folder> and only renames
#   it into place if everything succeeded; on any error nothing is left behind.
# - <output-folder> must not exist or must be empty.
set -euo pipefail
umask 077

die() { echo "restore.sh: $*" >&2; exit 1; }

[ $# -eq 2 ] || die "usage: bash restore.sh <backup.tar.xz.age> <output-folder>"
in=$1
out=${2%/}
here=$(cd "$(dirname "$0")" && pwd)

[ -f "$in" ] || die "backup file not found: $in"
case $in in
  *.tar.xz.age) z=-J ;;
  *.tar.gz.age) z=-z ;;
  *.tar.age)    z=   ;;
  *.gpg) die "this is an old-format backup (gpg). Open it with: gpg --decrypt '$in' > backup.tar.xz  (needs the OLD backup password)" ;;
  *) die "unknown backup file type: $in (expected *.tar.xz.age)" ;;
esac
if [ -e "$out" ]; then
  [ -d "$out" ] || die "$out exists and is not a folder"
  [ -z "$(ls -A "$out")" ] || die "$out is not empty; give a new or empty folder"
fi

case $(uname -s) in
  Linux) os=linux ;;
  Darwin) os=darwin ;;
  MINGW*|MSYS*|CYGWIN*) os=windows ;;
  *) die "unsupported system: $(uname -s)" ;;
esac
case $(uname -m) in
  x86_64|amd64) arch=amd64 ;;
  aarch64|arm64) arch=arm64 ;;
  *) die "unsupported CPU: $(uname -m)" ;;
esac
ext=; [ "$os" = windows ] && ext=.exe
name=vw-key-$os-$arch$ext
key=$here/bin/$name
[ -f "$key" ] || die "missing $key"

want=$(awk -v f="$name" '$2 == f { print $1 }' "$here/bin/SHA256SUMS")
if command -v sha256sum >/dev/null 2>&1; then
  got=$(sha256sum "$key" | cut -d' ' -f1)
else
  got=$(shasum -a 256 "$key" | cut -d' ' -f1)
fi
[ -n "$want" ] && [ "$got" = "$want" ] || die "checksum mismatch for $name; do not use this copy"
[ -x "$key" ] || chmod +x "$key"   # ZIP downloads can drop the executable bit

"$key" selftest >/dev/null || die "$name selftest failed"
echo "using $name (checksum and selftest OK)"

tmp=$(dirname "$out")/.restore-partial.$$
mkdir -p "$tmp"
trap 'rm -rf "$tmp"' EXIT
# shellcheck disable=SC2086  # $z is empty or one flag
"$key" decrypt < "$in" | tar -x $z -f - -C "$tmp"

[ -e "$out" ] && rmdir "$out"
mv "$tmp" "$out"
trap - EXIT
echo "restored into $out:"
ls -la "$out"
