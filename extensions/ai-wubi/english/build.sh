#!/bin/bash
set -eu
cd "$(dirname "$0")"
plug='/Library/Input Methods/NovaSquirrel.app/Contents/Frameworks/rime-plugins'
cd bridge
cargo +1.96.0 rustc --release --lib -- -L "native=$plug" -l dylib=rime-lua -C "link-arg=-Wl,-rpath,$plug"
cp target/release/libnova_glimmer_english.dylib ../payload/lua/nova_glimmer_english.so
codesign --force -s - ../payload/lua/nova_glimmer_english.so
