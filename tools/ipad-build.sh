#!/bin/bash
# Builds every library of the package for iPad (iOS Simulator, nothing is run), as the iPad apps link them (FormatoKit#195, #196).
# The names come from the manifest, so a new library is built without being named here. Needs Xcode's iOS platform.
set -euo pipefail
cd "$(dirname "$0")/.."
unset FORMATO_LOCAL_XCFRAMEWORKS   # the local libhdf5 build of tools/test.sh is for the Mac alone

names=$(swift package dump-package | jq -r '.products[] | select(.type | has("library")) | .name')
[ -n "$names" ] || { echo "no library found in the manifest"; exit 1; }
for name in $names; do
  echo "::group::$name"
  xcodebuild -scheme "$name" -destination 'generic/platform=iOS Simulator' -quiet build
  echo "::endgroup::"
done
echo "built for iPad: $(echo $names)"
