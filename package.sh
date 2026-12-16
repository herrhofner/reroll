#!/bin/bash
# Builds the download package with its checksum into dist/
set -euo pipefail
cd "$(dirname "$0")"
./test.sh
if [[ -L dist ]]; then
  echo 'Refusing to write packages through a dist symlink' >&2
  exit 1
fi
mkdir -p dist
stage=$(mktemp -d "$PWD/dist/.package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
./build.sh "$stage"
(
  cd "$stage"
  ditto -c -k --keepParent Reroll.app Reroll.zip
  shasum -a 256 Reroll.zip | tee Reroll.zip.sha256
)
mv -f "$stage/Reroll.zip" "$stage/Reroll.zip.sha256" dist/
