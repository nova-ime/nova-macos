-- Run from nova-macos root: lua scripts/test-tree-alts.lua (Lua 5.3+).
-- Phase 2 单测：统一整串备选挂树（nova_tree_alts）+ 自定义短语默认置顶与可调降权（nova_phrases + nova_pairs_filter）。
package.path = "nova-schema/lua/?.lua;" .. package.path

local root = os.tmpname()
os.remove(root)
local user_dir = root .. "/user"
local shared_dir = root .. "/shared"
local punct_dir = root .. "/punct/"
assert(os.execute(string.format("mkdir -p '%s' '%s' '%s'", user_dir, shared_dir, punct_dir)))
assert(os.execute(string.format("cp nova-schema/nova_quanpin.txt nova-schema/nova_lexicon.txt '%s/'", shared_dir)))

rime_api = {
    get_user_data_dir = function() return user_dir end,
    get_shared_data_dir = function() return shared_dir end,
}
log = { error = error, info = function() end, warning = function() end }

function Candidate(tp, s, e, text, comment)
    return { type = tp, _start = s, _end = e, start = s, text = text, comment = comment or "", preedit = "" }
end

local function write_file(path, data)
    local f = assert(io.open(path, "wb"))
    f:write(data)
    f:close()
end

local n = 0
local function check(cond, msg)
    if not cond then error(msg, 2) end
    n = n + 1
end
local function eq(got, want, msg)
    if got ~= want then error(string.format("%s\n  got:  %q\n  want: %q", msg, tostring(got), tostring(want)), 2) end
    n = n + 1
end

-- 1. nova_tree_alts.inject_whole 行为与红线守恒
local tree_alts = require("nova_tree_alts")

-- 1a. 多块树已有 o 块（第 2 块）：mount="overview" 优先挂在已有 o 块上，保持单列
local t_two = "0a0\t0\t2\tma\t吗\31\n0oa0\t2\t4\tke\t可\31\t克\31\0314"
local t_out = tree_alts.inject_whole(t_two, 4, { "make" }, { mount = "overview", position = "head" })
check(t_out ~= nil, "1a 注入成功")
local l1, l2 = t_out:match("^([^\n]+)\n([^\n]+)$")
check(l1 == "0a0\t0\t2\tma\t吗\31", "1a 第 1 块保持干净无 o")
check(l2:find("make\31\0314\0310", 1, true) ~= nil, "1a 整串备选挂到已有 o 的第 2 块且带 from=0,to=4")

-- 1b. 多块树无 o 块：mount="overview" 回落到第 1 块并加上 o
local t_no_o = "0a0\t0\t2\tma\t吗\31\n0a0\t2\t4\tke\t可\31"
local t_out2 = tree_alts.inject_whole(t_no_o, 4, { "make" }, { mount = "overview", position = "head" })
check(t_out2 ~= nil, "1b 无 o 块时注入成功")
local nl1 = t_out2:match("^([^\n]+)")
check(nl1:find("^0oa0\t", 1) ~= nil and nl1:find("make\31\0314\0310", 1, true) ~= nil, "1b 挂到第 1 块并标 o")

-- 1c. 红线：用户已选（1）、聚焦（f）、辅助码（x）、错键（t）一律拒绝
check(tree_alts.inject_whole("1a0\t0\t4\tmake\t马克\31", 4, { "make" }) == nil, "1c 已选块拒绝")
check(tree_alts.inject_whole("0fa0\t0\t4\tmake\t马克\31", 4, { "make" }) == nil, "1c 聚焦块拒绝")
check(tree_alts.inject_whole("0xa0\t0\t4\tmake\t马克\31", 4, { "make" }) == nil, "1c 辅助码块拒绝")
check(tree_alts.inject_whole("0ta0\t0\t4\tmake\t马克\31", 4, { "make" }) == nil, "1c 错键尾块拒绝")
check(tree_alts.inject_whole("0a0\t0\t4\tmake\t马克\31", 4, { "马克" }) == nil, "1c 与首选相同不重复挂")

-- 2. nova_phrases 优先级与 nova_pairs_filter 联调
write_file(user_dir .. "/nova_phrases.txt", table.concat({
    "my@example.com\tyx",
    "常用邮箱\tyx\t0",
    "专业术语\tsuyu\talt",
    "强制置顶词\tsuyu\t100",
    "默认短语\tcesi",
}, "\n") .. "\n")

write_file(punct_dir .. "manifest.yaml", "id: sym\ntype: punct\nname: 符号\n")
write_file(punct_dir .. "symbols.yaml", "'/rq': ['2026-12-24']\n")

local phrases = require("nova_phrases")
local pairs_filter = require("nova_pairs_filter")

local function make_ctx()
    local ctx = {
        input = "",
        options = { english = false },
        properties = { nova_plugins_gen = "1", nova_punct_dirs = punct_dir .. "\n" },
        composition = {
            _seg = nil,
            back = function(self) return self._seg end,
            empty = function(self) return self._seg == nil end,
        },
    }
    function ctx:get_option(k) return self.options[k] or false end
    function ctx:get_property(k) return self.properties[k] end
    function ctx:set_property(k, v) self.properties[k] = v end
    return ctx
end

local ctx = make_ctx()
local env = {
    engine = {
        context = ctx,
        schema = { config = { get_map = function() return nil end } },
    },
}
phrases.init(env)

local function run_translator(code)
    local seg = { start = 0, _end = #code, has_tag = function(_, t) return t == "abc" end }
    local out = {}
    yield = function(c) out[#out + 1] = c.text end
    phrases.func(code, seg, env)
    return out
end

local function run_filter(zrm_input, raw_input, tree, cands)
    ctx.input = zrm_input
    ctx:set_property("nova_qp_raw", raw_input or "")
    ctx:set_property("nova_tree", tree)
    ctx.composition._seg = { _start = 0, _end = #zrm_input, has_tag = function(_, t) return t == "abc" end }
    local out = {}
    yield = function(c) out[#out + 1] = c end
    local iter_input = {
        iter = function()
            local i = 0
            return function()
                i = i + 1
                return cands[i]
            end
        end,
    }
    pairs_filter.func(iter_input, env)
    return out, ctx:get_property("nova_tree")
end

-- 2a. 默认模式：无第 3 列默认置顶（保持快速输入），第 3 列 0/alt 降权
local yx_top = run_translator("yx")
eq(#yx_top, 1, "2a yx 仅无第 3 列的短语置顶")
eq(yx_top[1], "my@example.com", "2a yx 置顶项")
local yx_alt = phrases.alt_matches(ctx, "yx")
check(yx_alt and #yx_alt == 1 and yx_alt[1] == "常用邮箱", "2a yx 第 3 列=0 进 alt_matches")

local suyu_top = run_translator("suyu")
eq(#suyu_top, 1, "2a suyu 仅第 3 列=100 的置顶")
eq(suyu_top[1], "强制置顶词", "2a suyu 显式高权重置顶")
local suyu_alt = phrases.alt_matches(ctx, "suyu")
check(suyu_alt and #suyu_alt == 1 and suyu_alt[1] == "专业术语", "2a suyu 第 3 列=alt 进 alt_matches")

local cesi_top = run_translator("cesi")
eq(#cesi_top, 1, "2a 默认模式下 cesi 置顶")
check(phrases.alt_matches(ctx, "cesi") == nil, "2a 默认模式下 cesi 不进 alt")

-- 2b. 全局切换 nova_phrases_mode="alt"：无第 3 列的短语降权挂树备选，显式 100 仍置顶，符号插件仍置顶
ctx:set_property("nova_phrases_mode", "alt")
eq(#run_translator("cesi"), 0, "2b 全局 alt 模式下 cesi 不再抢首位")
eq(#run_translator("suyu"), 1, "2b 全局 alt 模式下显式 100 仍置顶")
eq(run_translator("suyu")[1], "强制置顶词", "2b 显式 100 置顶项")
local orq_top = run_translator("orq")
eq(#orq_top, 1, "2b 符号插件 orq 始终置顶不受 alt 模式影响")

-- 2c. 通过 nova_pairs_filter 把降权短语挂进树备选 + Rime 候选列表第 2 位（含全拼/别家双拼 nova_qp_raw）
local out_cands, new_tree = run_filter(
    "ceui",
    "cesi",
    "0a0\t0\t4\tceui\t测试\31",
    { Candidate("sentence", 0, 4, "测试") }
)
eq(#out_cands, 2, "2c 候选列表含首选 + 降权短语")
eq(out_cands[1].text, "测试", "2c 主轨首选测试不动")
eq(out_cands[2].text, "默认短语", "2c 降权短语排第 2 位")
eq(out_cands[2].type, "nova_phrase", "2c 候选类型为 nova_phrase")
check(new_tree:find("0oa0\t0\t4\tceui\t测试\31\t默认短语\31\0314\0310", 1, true) ~= nil, "2c 降权短语已挂进树备选且带 o 标记")

-- 2d. 学词 + 降权短语并存：学词排第 1 备选，降权短语排在其后
ctx:set_property("nova_learned_order", "ceui\t测试\t侧室")
local out_cands2, new_tree2 = run_filter(
    "ceui",
    "cesi",
    "0a0\t0\t4\tceui\t测试\31",
    { Candidate("sentence", 0, 4, "测试") }
)
eq(#out_cands2, 3, "2d 首选 + 学词 + 降权短语")
eq(out_cands2[2].text, "侧室", "2d 学词优先")
eq(out_cands2[3].text, "默认短语", "2d 降权短语排学词后")
local p_learn = new_tree2:find("侧室\31\0314\0310", 1, true)
local p_phrase = new_tree2:find("默认短语\31\0314\0310", 1, true)
check(p_learn and p_phrase and p_learn < p_phrase, "2d 树里学词在前、降权短语在后")

os.execute(string.format("rm -rf '%s'", root))
print(string.format("ok (%d assertions)", n))
