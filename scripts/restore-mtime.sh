#!/usr/bin/env bash
# Usage: restore-mtime.sh [checkout]  (default: the current directory)
#
# Lets ninja reuse the image's build cache in out/ for a checkout mounted over the image's own.
#
# scripts/build.sh writes out/devcontainer-manifest: the git blob ID of every file the image built from, and when that build started.
# Each tracked file whose content matches the manifest gets a time from before the build, so ninja keeps its outputs.
# Every other tracked file gets the current time, so ninja rebuilds whatever depends on it.
#
# It compares content, not history, so it works in a shallow clone and whether the checkout is ahead of or behind the image.
# The manifest lives in out/, so it always describes the cache it sits next to, even when out/ is a volume that outlives the image.

set -euo pipefail

cd "${1:-.}"
manifest=out/devcontainer-manifest

if [ ! -f "$manifest" ]; then
  echo "restore-mtime: no $PWD/$manifest, so file times are unchanged" >&2
  exit 1
fi

# The first line is "devcontainer-manifest v1 <when the build started, in seconds since the epoch>".
read -r format version started < "$manifest"
if [ "$format $version" != "devcontainer-manifest v1" ] || [[ ! "$started" =~ ^[0-9]+$ ]]; then
  echo "restore-mtime: $manifest has an unknown format" >&2
  exit 1
fi

# Only adjust times while out/ is still the image's cache.
# Once ninja has built here, an output may come from content that differs from the manifest.
# Backdating that content's source would hide the difference from ninja.
if [ out/Release/.ninja_log -nt "$manifest" ]; then
  echo "restore-mtime: out/ has been built since the image was, so file times are unchanged" >&2
  exit 0
fi

# The checkout is mounted from the host, and is often owned by another user.
# Git refuses to work in it ("dubious ownership") unless told the directory is safe.
# quotePath=false prints non-ASCII names as they are. Git still quotes names containing a tab, newline, quote or backslash.
git() { command git -c safe.directory="$PWD" -c core.quotePath=false "$@"; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Each line of `git ls-files --stage` is "<mode> <blob id> <stage><TAB><path>".
# Keep regular files (mode 100644 or 100755): symlinks and submodules aren't compiled, and touch would follow a symlink to its target.
# Skip quoted names, which keep their times, and files deleted from the checkout, which have nothing to hash or touch.
git ls-files --stage \
  | grep -E '^100(644|755) ' \
  | cut -f2- \
  | grep -v '^"' \
  | while IFS= read -r path; do if [ -f "$path" ]; then printf '%s\n' "$path"; fi; done \
  > "$tmp/paths"

# Hash what is on disk, with the same .gitattributes conversions git applies (for example CRLF files on a Windows host).
# This reads every file, but never writes to the index, which may not be writable from the container.
git hash-object --stdin-paths < "$tmp/paths" > "$tmp/ids"

# Put both sides in the same "<blob id><TAB><path>" form, sorted, so `comm` can compare them line by line.
paste "$tmp/ids" "$tmp/paths" | LC_ALL=C sort > "$tmp/checkout"
tail -n +2 "$manifest" | sed -E 's/^[0-9]+ ([0-9a-f]+) [0-9]+\t/\1\t/' | LC_ALL=C sort > "$tmp/image"

# Lines in both lists are files whose content the image built. Lines only in the checkout's list changed since then.
LC_ALL=C comm -12 "$tmp/image" "$tmp/checkout" | cut -f2- > "$tmp/same"
LC_ALL=C comm -13 "$tmp/image" "$tmp/checkout" | cut -f2- > "$tmp/changed"

# One second before the build started, so it is older than every output in out/.
xargs -r -d '\n' touch -d "@$((started - 1))" -- < "$tmp/same"
xargs -r -d '\n' touch -- < "$tmp/changed"

echo "restore-mtime: $(wc -l < "$tmp/same") files match the image's build, $(wc -l < "$tmp/changed") differ and will rebuild what depends on them"
