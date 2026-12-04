#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
CLT_FRAMEWORKS="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"

if [[ "$DEV_DIR" == "/Library/Developer/CommandLineTools"* && -d "$CLT_FRAMEWORKS/Testing.framework" ]]; then
    exec swift test \
        --enable-swift-testing \
        --disable-xctest \
        -Xswiftc -F -Xswiftc "$CLT_FRAMEWORKS" \
        -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
        -Xlinker -F -Xlinker "$CLT_FRAMEWORKS" \
        -Xlinker -rpath -Xlinker "$CLT_FRAMEWORKS" \
        "$@"
else
    exec swift test "$@"
fi
