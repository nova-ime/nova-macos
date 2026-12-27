-- 别家双拼的模糊音拼法投影：db（小鹤 d+in=din）开了 in↔ing 后应认成 ding，
-- 而不是原样透传撞上自然码 db=dou（出「都/豆」）。全拼已有的 T.fuzzy_typo
-- 反向投影到双拼键对上，精确音节、模糊音全关时逐字节不变。
-- 用法：lua scripts/test-shuangpin-fuzzy.lua（Lua 5.3+，在 nova-macos 下）
package.path = "nova-schema/lua/?.lua;" .. package.path
rime_api = {
    get_user_data_dir = function() return "nova-schema" end,  -- nova_quanpin.txt 在这里
    get_shared_data_dir = function() return "." end,          -- plugins/ 在仓库根
}
log = { error = error }
-- 只测转码：树/学习策略用 Lua 5.3 的 // 语法，且和这里无关，桩掉以便 Lua 5.1/Luajit 也能跑。
package.loaded["nova_tree_keys"] = { clear_clause = function() end, replace_input = function() end, REFRESH = 0xffd1 }
package.loaded["nova_learn_policy"] = {}
local q = require("nova_quanpin")
q._load()
local layouts = require("nova_layout")
for _, id in ipairs({ "flypy", "mspy", "sogou", "zrm" }) do layouts.load(id, "") end

local n = 0
local function check(cond, msg)
    if not cond then error(msg, 2) end
    n = n + 1
end

-- 造一个 algebra 插件目录写 in↔ing 规则，触发 build_fuzzy 建 T.fuzzy_typo。
local tmp = os.tmpname()
os.remove(tmp)
assert(os.execute("mkdir -p " .. tmp))
local f = assert(io.open(tmp .. "/rules.tsv", "w"))
f:write("final\tin\ting\n")
f:close()
local context = {
    options = {},
    properties = { nova_algebra_dirs = tmp .. "/", nova_plugins_gen = "test" },
}
function context:get_option(k) return self.options[k] or false end
function context:get_property(k) return self.properties[k] end
function context:set_property(k, v) self.properties[k] = v end
local groups = q._groups(context)
check(groups.algebra, "algebra 插件应启用")

local function codes(raw, layout, fuzzy, slide)
    local units = q._tokenize(raw, "", false, layout, fuzzy, false, true, false, slide or false, nil)
    local out = {}
    for _, u in ipairs(units) do out[#out + 1] = u.code .. "/" .. u.kind end
    return table.concat(out, " ")
end

-- 1. 小鹤：din 是非法拼法，投影到键对 db；开 in↔ing 后认成 ding。
check(codes("db", "flypy", groups) == "dy/s", "小鹤 db + in-ing 应出 dy(ding)，实际 " .. codes("db", "flypy", groups))
check(codes("tb", "flypy", groups) == "ty/s", "小鹤 tb + in-ing 应出 ty(ting)")
check(codes("zidb", "flypy", groups) == "zi/s dy/s", "zidb 应切成 zi + ding")
-- 精确码不变：dk=ding、dz=dou、yb=yin 都不是 typo 键对。
check(codes("dk", "flypy", groups) == "dy/s", "小鹤 dk 精确 ding 不变")
check(codes("dz", "flypy", groups) == "db/s", "小鹤 dz 精确 dou 不变")
check(codes("yb", "flypy", groups) == "yn/s", "小鹤 yb 精确 yin 不变")

-- 2. 微软、搜狗：den/ten 投影到 dn/tn。
check(codes("dn", "mspy", groups) == "dy/s", "微软 dn + in-ing 应出 dy(ding)")
check(codes("tn", "sogou", groups) == "ty/s", "搜狗 tn + in-ing 应出 ty(ting)")

-- 3. 模糊音全关时，非法键对仍是上游的 broken_code 单个 g 单元（不解成两个字母，也不借用自然码读音）。
check(codes("db", "flypy", nil) == "dd/g", "关模糊音时小鹤 db 走 broken_code 停住解码")
check(codes("dn", "mspy", nil) == "dn/g", "关模糊音时微软 dn 走 broken_code 停住解码")
check(codes("dk", "flypy", nil) == "dy/s", "关模糊音时精确码仍正常")
check(codes("dz", "flypy", nil) == "db/s", "关模糊音时精确 dou 仍正常")

-- 4. 简拼混输（滑动切分）也走同一投影。
check(codes("db", "flypy", groups, true) == "dy/s", "简拼混输下 db 也认成 ding")

-- 5. 自然码原生不受影响（它本来就是内部编码）。
check(codes("db", nil, groups) == "dV/j bV/j", "自然码 db 仍是简拼")
check(codes("dy", nil, groups) == "dV/j yV/j", "自然码 dy 仍是简拼")

-- 6. 全量对拍：模糊音全关时，三种别家双拼 × 所有单键/键对 + 长串，结果和基线一致。
local letters = "abcdefghijklmnopqrstuvwxyz"
local function baseline(raw, layout)
    -- 基线：把 fuzzy 参数关掉，投影分支不会进入（等价于改动前的行为）
    return codes(raw, layout, nil, false)
end
for _, layout in ipairs({ "flypy", "mspy", "sogou" }) do
    for i = 1, #letters do
        local a = letters:sub(i, i)
        check(codes(a, layout, nil) == baseline(a, layout), "全关对拍 " .. layout .. " " .. a)
        for j = 1, #letters do
            local pair = a .. letters:sub(j, j)
            check(codes(pair, layout, nil) == baseline(pair, layout), "全关对拍 " .. layout .. " " .. pair)
        end
    end
end

-- 7. 多条模糊规则同时命中同一个非法键对时，按代价最低、词频最高选一个（不再放弃成 broken_code）。
-- 小鹤 cl = c+uang：开 c-ch 和 uan-uang 时 chuang 与 cuan 都成立，取词频更高的 chuang。
local ctx2 = { options = {}, properties = { nova_fuzzy = "c-ch,uan-uang", nova_plugins_gen = "test" } }
function ctx2:get_option(k) return self.options[k] or false end
function ctx2:get_property(k) return self.properties[k] end
function ctx2:set_property(k, v) self.properties[k] = v end
local g2 = q._groups(ctx2)
check(codes("cl", "flypy", g2) == "id/s", "多目标冲突 cl 应择优认成 chuang，实际 " .. codes("cl", "flypy", g2))

os.execute("rm -rf " .. tmp)
print(string.format("ALL %d shuangpin-fuzzy checks PASSED", n))
