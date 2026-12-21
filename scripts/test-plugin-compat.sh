#!/bin/bash
# Shared Lua runtime: read a persistent fixture through a real upgrade and rollback.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d -t nova-compat)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/user/plugin_data" "$T/shared" "$T/legacy" "$T/plugin_compat"
git archive v1.0.6 nova-schema/lua | tar -xf - -C "$T/legacy"
cp nova-schema/nova_quanpin.txt "$T/shared/"
cat >"$T/plugin_compat/manifest.yaml" <<'YAML'
id: plugin_compat
type: hook
api_version: 2
capabilities: [clear_composition, override_empty_tree]
YAML
cat >"$T/plugin_compat/hook.lua" <<'LUA'
return { on_key = function(key, ctx)
    for _, name in ipairs({"read_file","get_setting","lookup","lookup_pinyin","layout",
        "sp_to_zrm","sp_initial","sp_keys","commit_text","clear_composition",
        "request_idle","is_idle","set_alt_gate","alt_gate_allow","now_ms","random"}) do
        assert(type(nova[name]) == "function", name)
    end
    for group, names in pairs({storage={"get","set","all"}, services={"register","get","unregister"},
                               tree={"blocks","add_alts","clear"}}) do
        for _, name in ipairs(names) do
            assert(type(nova[group][name]) == "function", group .. "." .. name)
        end
    end
    assert(nova.id == "plugin_compat" and nova.get_setting("missing", "default") == "default")
    assert(nova.services.register("compat", "shared"))
    assert(nova.services.get("compat")[1].value == "shared")
    assert(nova.services.unregister("compat"))
    if key.keycode == 97 then
        nova.storage.set("existing", "保留")
    elseif key.keycode == 98 then
        assert(nova.storage.get("existing") == "保留")
        nova.storage.set("new", "新增")
    end
    assert(nova.storage.get("existing") == "保留")
    if key.keycode == 99 then assert(nova.storage.get("new") == "新增") end
    return true
end }
LUA
cat >"$T/replay.lua" <<'LUA'
local tmp, root, code = arg[1], arg[2], tonumber(arg[3])
package.path = root .. "/nova-schema/lua/?.lua;" .. package.path
rime_api = {
    get_shared_data_dir = function() return tmp .. "/shared" end,
    get_user_data_dir = function() return tmp .. "/user" end,
}
local errors = {}
log = { error = function(msg) errors[#errors+1] = tostring(msg) end }
local ctx = { properties = {} }
function ctx:get_property(k) return self.properties[k] end
function ctx:set_property(k, v) self.properties[k] = v end
local env = { engine = { context = ctx } }
local processor = require("nova_hooks").processor
processor.init(env)
for gen, enabled in ipairs({true, false, true}) do
    ctx:set_property("nova_plugins_gen", tostring(gen))
    ctx:set_property("nova_hooks", enabled and tmp .. "/plugin_compat/" or "")
    local result = processor.func({ keycode = code }, env)
    assert(#errors == 0, table.concat(errors, "\n"))
    assert(result == (enabled and 1 or 2), "unexpected key result: " .. tostring(result))
end
processor.fini(env)
LUA
lua "$T/replay.lua" "$T" "$T/legacy" 97
lua "$T/replay.lua" "$T" "$PWD" 98
lua "$T/replay.lua" "$T" "$T/legacy" 99
lua "$T/replay.lua" "$T" "$PWD" 99
echo "PASS 1.0.6 API v2, enable/disable, storage upgrade and rollback"

# Frozen working market release, not the never-supported 1.0.0.
MARKET="${NOVA_MARKET_REPO:-$PWD/../nova-plugins}"
git -C "$MARKET" archive 9153045b15bcd40e9855fc0cbbc08c3123589d2f plugins/mode-switch | tar -xf - -C "$T"
NOVA_MODE_SWITCH_DIR="$T/plugins/mode-switch" bash scripts/test-mode-switch.sh
