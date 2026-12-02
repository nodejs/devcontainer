#!/usr/bin/env bash

set -xe

cd /home/developer/nodejs/node
eval "$(direnv export bash)"

# Snapshot the checkout before building, for the manifest below.
started=$(date +%s)
manifest=$(mktemp)
git -c core.quotePath=false ls-files --stage > "$manifest"

# Build tools and env variables (including e.g. BUILD_WITH=ninja) are
# defined in https://github.com/nodejs/node/blob/HEAD/shell.nix
make -C /home/developer/nodejs/node build-ci

# Record what out/ was built from, for scripts/restore-mtime.sh.
# It lives in out/ so it stays with the cache, including when out/ is a volume.
{
  echo "devcontainer-manifest v1 $started"
  cat "$manifest"
} > out/devcontainer-manifest
rm "$manifest"
