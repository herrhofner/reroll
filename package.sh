#!/bin/bash
# Builds the download package with its checksum into dist/
set -euo pipefail
cd "$(dirname "$0")"
rm -rf dist
./test.sh
./build.sh dist
cd dist
ditto -c -k --keepParent "Reroll.app" Reroll.zip
shasum -a 256 Reroll.zip | tee Reroll.zip.sha256
rm -rf "Reroll.app" # otherwise macOS knows two copies of the app
