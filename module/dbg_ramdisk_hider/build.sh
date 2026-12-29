#!/bin/bash
# Build dbg_ramdisk_hider v1.1 arm64-v8a.so with NDK 30.0.16248370
set -euo pipefail
NDK="$HOME/Library/Android/sdk/ndk/30.0.16248370"
CXX="$NDK/toolchains/llvm/prebuilt/darwin-x86_64/bin/aarch64-linux-android34-clang++"
DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR"
./gen_payload.sh
"$CXX" -std=c++17 -O2 -fPIC -shared -fvisibility=hidden \
  -static-libstdc++ -Wl,--gc-sections -Wl,--exclude-libs,ALL -s \
  -I"$DIR" "$DIR/module.cpp" -o "$DIR/zygisk/arm64-v8a.so" -llog -ldl
echo "built: $DIR/zygisk/arm64-v8a.so"
