package.path = "nova-schema/lua/?.lua;" .. package.path
rime_api = {
    get_user_data_dir = function() return "nova-schema" end,
    get_shared_data_dir = function() return "nova-schema" end,
}
local qp = require("nova_quanpin")
local graph = require("nova_qp_graph")
local function paths(raw, aux)
    local out = {}
    graph.paths(assert(qp.qp_graph(raw)), aux, function(query, reading, path)
        local parts, pos = {}, 0
        for i, edge in ipairs(path) do
            if raw:sub(pos+1, pos+1) == "'" then pos = pos + 1 end
            assert(pos == edge.from and edge.to > pos)
            local py = raw:sub(pos+1, edge.sound_end)
            assert(qp.pinyin_to_zrm(py) == edge.code)
            assert(raw:sub(edge.sound_end+1, edge.to) == (edge.aux or ""))
            parts[i] = py .. (edge.aux or ""):upper()
            pos = edge.to
        end
        assert(pos == #raw and query:gsub("[A-Z]", "") == reading)
        out[table.concat(parts, "'")] = reading
    end)
    return out
end
local full = paths("mian", false)
assert(full.mian == "mm" and full["mi'an"] == "mian")
assert(not paths("mi'an", false).mian)
assert(paths("mi'an", false)["mi'an"] == "mian")
assert(paths("bian", false)["bi'an"] == "bian")
assert(paths("guai", false)["gu'ai"] == "guai")
assert(paths("mianbian", false)["mi'an'bi'an"] == "mianbian")
assert(paths("nirehao", true)["niRE'hao"] == "nihk")
assert(paths("nire'hao", true)["niRE'hao"] == "nihk")
assert(not paths("ni're'hao", true)["niRE'hao"])
assert(paths("nirehao", false)["ni're'hao"] == "nirehk")
assert(paths("jin", true).jiN == "ji")
assert(paths("xian", true).xiaN == "xw")
assert(paths("jve", false).jve == qp.pinyin_to_zrm("jue"))
for _, s in ipairs({"", "'a", "mi''an", "ni'","niREhao","ni`rehao", string.rep("a",33)}) do
    assert(not qp.qp_graph(s), s)
end
assert(not next(paths(string.rep("a",32), true)))
local T = qp._load()
assert(T.maxl <= 6)
-- 每个合法音节的两音节歧义：路径完整，旧候选顺序不变。
for s, code in pairs(T.code) do
    local expected, seen = {}, {}
    for i = 1, #s-1 do
        local a, b = qp.pinyin_to_zrm(s:sub(1,i)), qp.pinyin_to_zrm(s:sub(i+1))
        if #s >= 3 and a and b and not seen[a..b] then
            expected[#expected+1] = a..b
            seen[a..b] = true
        end
    end
    assert(table.concat(qp.alt_splits(s, code) or {}, ",") == table.concat(expected, ","), s)
end
print("PASS quanpin graph: spans, explicit boundaries, alternate readings, lookup order")
