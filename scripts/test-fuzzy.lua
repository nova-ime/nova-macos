-- Run from nova-macos root: lua scripts/test-fuzzy.lua (Lua 5.3+).
-- 内置模糊音开关（nova_fuzzy 属性，11 对各自一个开关）的单测：
--   1. 属性解析：逗号分隔，认不得的名字忽略，签名稳定（顺序无关）；空的时候什么都不开；
--   2. 每一对单独开：完整音节两个方向都出变体，别的对不受影响；
--   3. 两对叠加才出的变体（zang → zhan 要 z-zh 和 an-ang）只开一对时不出；
--   4. 不成立的拼法（len、din、fe）只在开了对应的一对时整音节切出来；
--   5. 和 algebra 插件同时开：变体不重复。
package.path = "nova-schema/lua/?.lua;" .. package.path
rime_api = {
    get_user_data_dir = function() return "nova-schema" end,
    get_shared_data_dir = function() return "nova-schema" end,
}
log = { error = error }
local q = require("nova_quanpin")
local T = q._load()

local ctx = { options = { quanpin = true }, properties = {} }
function ctx:get_option(k) return self.options[k] or false end
function ctx:get_property(k) return self.properties[k] end
function ctx:set_property(k, v) self.properties[k] = v end

local n = 0
local function check(cond, msg)
    if not cond then error(msg, 2) end
    n = n + 1
end

local function groups_for(value)
    ctx.properties.nova_fuzzy = value
    return q._groups(ctx)
end

local function alt_codes(syllable, groups)
    local set = {}
    for _, a in ipairs(q._alternates({ raw = syllable, code = T.code[syllable], kind = "s" }, groups)) do
        set[a.code] = true
    end
    return set
end

local function has(syllable, target, groups)
    return alt_codes(syllable, groups)[T.code[target]] == true
end

-- 切分：返回每个单元的音节（纠过的用 syl），用 | 连起来。
local function seg(raw, groups)
    local out = {}
    for _, u in ipairs(q._tokenize(raw, "", false, "quanpin", next(groups) and groups or nil)) do
        out[#out + 1] = u.syl or u.raw
    end
    return table.concat(out, "|")
end

-- 1. 属性解析
local g0, sig0 = groups_for(nil)
check(next(g0) == nil and sig0 == "", "空属性：什么都不开")
local g1, sig1 = groups_for("in-ing,z-zh")
local g2, sig2 = groups_for(" z-zh , in-ing ,bogus,z-zh")
check(g1["in-ing"] and g1["z-zh"] and not g1["s-sh"], "两对打开")
check(g2["in-ing"] and g2["z-zh"] and not g2.bogus, "认不得的名字忽略，空白和重复不碍事")
check(sig1 == sig2 and sig1:find("builtin:in-ing+z-zh", 1, true), "签名和顺序无关：" .. sig1)

-- 2. 每一对单独开：两个方向，别的对不受影响。
local PAIRS = {
    { "z-zh", "zhi", "zi" }, { "c-ch", "chi", "ci" }, { "s-sh", "shi", "si" },
    { "n-l", "nan", "lan" }, { "f-h", "fu", "hu" }, { "r-l", "re", "le" },
    { "an-ang", "fan", "fang" }, { "en-eng", "fen", "feng" }, { "in-ing", "jin", "jing" },
    { "ian-iang", "jian", "jiang" }, { "uan-uang", "guan", "guang" },
}
for _, p in ipairs(PAIRS) do
    local id, a, b = p[1], p[2], p[3]
    local on = groups_for(id)
    check(has(a, b, on) and has(b, a, on), id .. "：" .. a .. " ↔ " .. b)
    local off = groups_for("")
    check(not has(a, b, off), id .. " 关着：" .. a .. " 不出 " .. b)
    for _, other in ipairs(PAIRS) do
        if other[1] ~= id then
            check(not has(other[2], other[3], on), id .. " 开着不影响 " .. other[1])
        end
    end
end
-- ian-iang 和 an-ang 是两个开关：只开 an-ang 时 jian 不出 jiang；uan-uang 同理。
local nasal = groups_for("an-ang")
check(not has("jian", "jiang", nasal), "an-ang 不管 ian/iang")
check(not has("guan", "guang", nasal), "an-ang 不管 uan/uang")

-- 3. 叠加：zang → zhan（声母、韵母都换）要两对都开；只换一边的各自一对就够。
check(has("zang", "zhang", groups_for("z-zh")), "只开 z-zh：zang 出 zhang")
check(not has("zang", "zhan", groups_for("z-zh")), "只开 z-zh：zang 不出 zhan")
check(not has("zang", "zhan", groups_for("an-ang")), "只开 an-ang：zang 不出 zhan")
check(has("zang", "zhan", groups_for("z-zh,an-ang")), "两对都开：zang 出 zhan")

-- 4. 不成立的拼法：只在开了对应的一对时整音节切出来（句中、句末都是）。
check(seg("lenmin", groups_for("r-l")) == "ren|min", "r-l：lenmin → ren|min：" .. seg("lenmin", groups_for("r-l")))
check(seg("lenmin", groups_for("n-l")) ~= "ren|min", "n-l 不把 len 当 ren")
check(seg("guidin", groups_for("in-ing")) == "gui|ding", "in-ing：guidin 末尾 → ding：" .. seg("guidin", groups_for("in-ing")))
check(seg("rufe", groups_for("f-h")) == "ru|he", "f-h：rufe 末尾 → he：" .. seg("rufe", groups_for("f-h")))
check(seg("guidin", groups_for("")) ~= "gui|ding", "关着：guidin 不纠")

-- 5. 和 algebra 插件同时开（规则重叠）：变体不重复。
local tmp = os.tmpname()
os.remove(tmp)
assert(os.execute("mkdir -p " .. tmp))
local f = assert(io.open(tmp .. "/rules.tsv", "w"))
f:write("initial\tzh\tz\n")
f:close()
ctx.properties.nova_plugins_gen = "fz1"
ctx.properties.nova_algebra_dirs = tmp .. "/\n"
local both = groups_for("z-zh")
check(both.algebra and both["z-zh"], "插件和内置都开")
local count = 0
for _, a in ipairs(q._alternates({ raw = "zhi", code = T.code["zhi"], kind = "s" }, both)) do
    if a.code == T.code["zi"] then count = count + 1 end
end
check(count == 1, "zhi → zi 只出一次，got " .. count)
os.execute("rm -rf " .. tmp)
ctx.properties.nova_algebra_dirs = ""
ctx.properties.nova_plugins_gen = "fz2"

-- 6. 末尾的模糊音整音节算完整收尾：开 s-sh 时 yunsuang 是 yun|shuang，不拆成 suan + 待定的 g；
--    关着时照旧（su|ang 那一套，不受影响）。
local function codes(raw, groups)
    local out = {}
    for _, u in ipairs(q._tokenize(raw, "", false, "quanpin", next(groups) and groups or nil)) do out[#out + 1] = u.code end
    return table.concat(out, "|")
end
check(codes("yunsuang", { ["s-sh"] = true }) == T.code.yun .. "|" .. T.code.shuang, "yunsuang + s-sh → yun|shuang: " .. codes("yunsuang", { ["s-sh"] = true }))
check(codes("suang", { ["s-sh"] = true }) == T.code.shuang, "suang + s-sh → shuang")
check(codes("yunsuang", {}) == codes("yunsuang", { ["c-ch"] = true }), "不相干的一对不改 yunsuang 的切分")
check(codes("yunsuang", { ["uan-uang"] = true }) == T.code.yun .. "|" .. T.code.suan, "yunsuang + uan-uang → yun|suan")

-- #63：小鹤非法键对只在对应模糊音打开时恢复；合法键对绝不改读。
assert(require("nova_layout").load("flypy", "test", "plugins/flypy/"))
local function fly(raw, groups, mixed)
    local units = q._tokenize(raw, "", false, "flypy", groups, false, true, false, mixed, function() return true end)
    local result = {}
    for _, unit in ipairs(units) do result[#result + 1] = unit.code end
    return table.concat(result)
end
local nasal = { ["in-ing"] = true }
for _, mixed in ipairs({false, true}) do
    check(fly("db", nasal, mixed) == T.code.ding, "db: din → ding")
    check(fly("vidb", nasal, mixed) == T.code.zhi .. T.code.ding, "vidb: 指定")
    check(fly("dk", nasal, mixed) == T.code.ding, "dk: ding")
    check(fly("dz", nasal, mixed) == T.code.dou, "dz: dou")
    check(fly("qb", nasal, mixed) == T.code.qin, "qb: qin")
end
-- 模糊音关着时非法键对是打错键：编码两个字母宽、自然码里也不成立（原样的 db 在自然码里是 dou），解码停在这里标橙。
for _, groups in ipairs({ false, { ["n-l"] = true } }) do
    local code = fly("db", groups or nil)
    check(#code == 2 and not T.inv[code], "db: off → " .. code)
    check(fly("wodbvege", groups or nil) == T.code.wo .. code .. T.code.zhe .. T.code.ge, "db: 后面的配对不错位")
end
check(fly("dbA", nasal) == fly("dbA", nil), "db: aux")

print(string.format("PASS %d built-in fuzzy checks", n))
