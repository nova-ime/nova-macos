#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p build
export CLANG_MODULE_CACHE_PATH="$PWD/build/modules"
for name in model layout theme rime_glue; do
clang++ -DNOVA_UI_RIME_STDBOOL -std=c++17 -O2 -ffp-contract=off -mmacosx-version-min=13.0 -Iinclude -c src/nova-ui/src/$name.cc -o build/$name.o
done
fw='/Library/Input Methods/NovaSquirrel.app/Contents/Frameworks'
swiftc -swift-version 5 -target arm64-apple-macos13 -module-name Squirrel -module-cache-path "$PWD/build/modules" -Iinclude -Xcc -isystem -Xcc "$(xcrun --show-sdk-path)/System/Library/Frameworks/Tk.framework/Versions/8.5/Headers" -import-objc-header src/sources/Squirrel-Bridging-Header.h -O src/sources/*.swift build/*.o -L"$fw" -lrime.1 -lc++ -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' -o build/Squirrel
