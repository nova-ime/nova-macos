-- Run from the repo root: lua scripts/test-syllables.lua
package.path = "nova-schema/lua/?.lua;" .. package.path
rime_api = {
    get_user_data_dir = function() return "nova-schema" end,
    get_shared_data_dir = function() return "nova-schema" end,
}
local qp = require("nova_quanpin")
local syllable = require("nova_syllables")
local policy = require("nova_learn_policy")
qp._load()

local function check(raw, marked, compact, learned)
    local units = qp._tokenize(raw, "", false, "quanpin")
    assert(syllable.mark(units) == marked, raw)
    local tokens = assert(syllable.tokens(marked, compact), marked)
    local offsets, ranges = syllable.offsets(tokens), syllable.ranges(compact)
    assert(#tokens == #ranges, raw)
    for i, token in ipairs(tokens) do
        local from, to = table.unpack(ranges[i])
        assert(from == offsets[i] and compact:sub(from + 1, to) == token, raw)
    end
    assert(policy.code_of(compact, 0, #compact) == learned, raw)
end

check("mian", "mm", "mm", "mm")
check("mi'an", "mi'an", "mian", "mian")
check("nihao", "ni'hk", "nihk", "nihk")
check("ni'hao", "ni'hk", "nihk", "nihk")
check("niREhao", "nire'hk", "niREhk", "nihk")
check("niR'hao", "nir'hk", "niRhk", "nihk")
check("ni're'hao", "ni're'hk", "nirehk", "nirehk")
check("niVhao", "niv'hk", "niVhk", "nihk")
assert(syllable.mark_pairs("xianui") == "xi'an'ui")
assert(not syllable.mark_pairs("miV") and not syllable.mark_pairs("mia"))
assert(not syllable.tokens("nire'hk", "nirehk"))
assert(not syllable.tokens("ni're'hk", "niREhk"))
assert(not syllable.tokens("mi'an", "mm"))
assert(not syllable.tokens("mi''an") and not syllable.tokens("niree'hk"))
assert(not syllable.tokens("nVre'hk"))
assert(syllable.mark({{ kind = "p", code = "v" }}) == "")
assert(syllable.mark({{ kind = "j", code = "nV" }, { kind = "s", code = "hk" }}) == "nV'hk")
assert(policy.code_of("nVhk", 0, 4) == "")
assert(policy.code_of("niREhk", 0, 3) == "")
assert(policy.code_of("niREhk", 4, 6) == "hk")
print("PASS syllable boundaries, auxiliary codes and learning ranges")
