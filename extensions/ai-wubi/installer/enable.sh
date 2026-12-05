#!/bin/bash
# Run as the target Mac user. An alternate data directory is used by staging tests.
set -eu
source_dir=$1
dest=${2:-"$HOME/Library/NovaSquirrel"}
base='/Library/Input Methods/NovaSquirrel.app/Contents'
test -x "$base/MacOS/rime_deployer"
test -r "$base/SharedSupport/nova_lm/gpt2.gguf"
mkdir -p "$dest/lua"
for name in wubi86_jidian.dict.yaml wubi86_jidian_extra.dict.yaml wubi86_jidian_user.dict.yaml pinyin_simp.dict.yaml pinyin_simp.schema.yaml jidian_context.tsv; do
    if [ ! -e "$dest/$name" ]; then install -m 600 "$source_dir/$name" "$dest/$name"; fi
done
for name in nova_wubi.lua nova_wubi_panel.lua nova_wubi_score.so; do
    mode=644; if [[ "$name" == *.so ]]; then mode=755; fi
    install -m "$mode" "$source_dir/lua/$name" "$dest/lua/.$name.new"
    mv -f "$dest/lua/.$name.new" "$dest/lua/$name"
done
install -m 644 "$source_dir/nova_ai_wubi.schema.yaml" "$dest/.nova_ai_wubi.schema.new"
mv -f "$dest/.nova_ai_wubi.schema.new" "$dest/nova_ai_wubi.schema.yaml"
cd "$dest"
if [ ! -e default.custom.yaml ]; then
    printf 'patch:\n  schema_list:\n    - schema: nova\n' > default.custom.yaml
fi
backup=$(mktemp "$dest/default.custom.before-nova-ai.XXXXXX")
cp -p default.custom.yaml "$backup"
if ! "$base/MacOS/rime_deployer" --add-schema nova_ai_wubi ||
   ! "$base/MacOS/rime_deployer" --compile "$dest/nova_ai_wubi.schema.yaml" "$dest" "$base/SharedSupport" "$dest/build"; then
    cp -p "$backup" default.custom.yaml
    exit 1
fi
if cmp -s "$backup" default.custom.yaml; then rm "$backup"; fi
