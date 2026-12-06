#!/bin/bash
# Builds libbench.dylib for iOS arm64. Requires Xcode command line tools.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="$ROOT/build"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
MIN_IOS="${MIN_IOS:-13.0}"

mkdir -p "$OUT"

clang++ -x objective-c++ \
    -std=c++17 -O2 -fobjc-arc \
    -arch arm64 -isysroot "$SDK" -miphoneos-version-min="$MIN_IOS" \
    -Wall -Wextra -Wno-unused-parameter \
    -dynamiclib \
    -install_name "@executable_path/Frameworks/libbench.dylib" \
    -framework Foundation -framework UIKit -framework QuartzCore -framework CoreGraphics -framework Security \
    -o "$OUT/libbench.dylib" \
    "$ROOT/src/main.mm" "$ROOT/src/game.mm" "$ROOT/src/warden.mm" "$ROOT/src/appcheck.mm" "$ROOT/src/receipt.mm" "$ROOT/src/profile.mm" "$ROOT/src/net.mm" "$ROOT/src/ui.mm"

echo "built $OUT/libbench.dylib"
xcrun nm -gU "$OUT/libbench.dylib" | head -n 5 || true
