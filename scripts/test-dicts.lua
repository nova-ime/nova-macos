-- Run from nova-macos root: lua scripts/test-dicts.lua (Lua 5.3+).
-- 词库插件（默认 fallback 零抢词 + 手动 boost 优先出词）与可见性单测：
--   1. 默认全部词库（无论大小）均为 fallback，不按词条数猜测 auto；
--   2. plugin_settings/<id>.tsv 支持 boost=true（及兼容旧版 priority=boost），随 nova_plugins_gen 热重载；
--   3. words_from：fallback 完全不进主解码 by_end；boost 参与首句解码，但受单字及主词库高频词（freq >= 1000）保护；
--   4. build_tree / func / nova_pairs_filter：
--      - fallback 零抢词、零 LM 劫持（不再生成 dict_sentences）、无 w 标记；
--      - fallback 1–6 字词在单块/聚焦备选、单字选字、翻页 4 格保底（>36 主词条时）与 PageDown 列表（nova_dict）均可见；
--      - boost 模式优先出词（低频/缺词时）且保留 w 保护；高频词（如「收到」）不被抢首位。
package.path = "nova-schema/lua/?.lua;" .. package.path

local root = os.tmpname()
os.remove(root)
local user_dir = root .. "/user"
local shared_dir = root .. "/shared"
local small_dir = root .. "/plugins/small-terms/"
local big_dir = root .. "/plugins/moegirl/"
local canto_dir = root .. "/plugins/dict-cantonese/"
assert(os.execute(string.format("mkdir -p '%s/plugin_settings' '%s' '%s' '%s' '%s'", user_dir, shared_dir, small_dir, big_dir, canto_dir)))
assert(os.execute(string.format("cp nova-schema/nova_quanpin.txt nova-schema/nova_lexicon.txt '%s/'", shared_dir)))

rime_api = {
    get_user_data_dir = function() return user_dir end,
    get_shared_data_dir = function() return shared_dir end,
}
log = { error = error, info = function() end, warning = function() end }

function Set(t) return t end
function Segment(s, e)
    return { _start = s, _end = e }
end

function Candidate(tp, s, e, text, comment)
    return { type = tp, _start = s, _end = e, text = text, comment = comment or "", preedit = "" }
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

local function make_ctx()
    local ctx = { input = "", options = {}, properties = { nova_user_lua_dir = user_dir .. "/" } }
    function ctx:get_option(k) return self.options[k] or false end
    function ctx:get_property(k) return self.properties[k] end
    function ctx:set_property(k, v) self.properties[k] = v end
    return ctx
end

-- 准备三个词库插件：小术语表（3 条）、萌娘大词库（1009 条）、粤语词库（含单字 啲/佢/唔 + 4 字词 唔好意思）
write_file(small_dir .. "manifest.yaml", "id: small-terms\ntype: dict\nname: 术语表\n")
write_file(small_dir .. "words.tsv", "切词器\tqie ci qi\t500\n切词机\tqie ci qi\t200\n手刀\tshou dao\t999\n")

write_file(big_dir .. "manifest.yaml", "id: moegirl\ntype: dict\nname: 萌娘百科\n")
do
    local rows = {
        "蕾姆\tlei mu\t99999",
        "阿米娅\ta mi ya\t88888",
        "礌\tlei\t99999",
        "策士\tce shi\t500",
        "一二三四五六七\tyi er san si wu liu qi\t100",
    }
    for i = 1, 1005 do
        rows[#rows + 1] = string.format("番剧词%d\tfa ju\t%d", i, 10)
    end
    write_file(big_dir .. "words.tsv", table.concat(rows, "\n") .. "\n")
end

write_file(canto_dir .. "manifest.yaml", "id: dict-cantonese\ntype: dict\nname: 粤语词库\n")
write_file(canto_dir .. "words.tsv", table.concat({
    "啲\tdi\t100",
    "佢\tqu\t100",
    "唔\twu\t100",
    "唔好意思\twu hao yi si\t200",
}, "\n") .. "\n")

local dicts = require("nova_dicts")
local ctx = make_ctx()

-- 1. 默认全部为 fallback（不再按 1000 条自动 boost）
ctx:set_property("nova_dicts", small_dir .. "\n" .. big_dir .. "\n" .. canto_dir)
ctx:set_property("nova_plugins_gen", "1")
check(dicts.sync(ctx) == true, "1 sync 初次加载")
check(not dicts.has_boost() and dicts.has_fallback(), "1 默认小词库和大词库都是 fallback")
check(not dicts.has_boost_word("切词器") and not dicts.has_boost_word("蕾姆"), "1 默认无 boost 词")
check(dicts.has_word("切词器") and dicts.has_word("蕾姆") and dicts.has_word("唔好意思"), "1 全部词库词可查")
check(dicts.has_entry("lzmu", "蕾姆") and not dicts.has_entry("lzmu", "类目"), "1 has_entry 精确匹配编码+词")
check(not dicts.has_word("一二三四五六七"), "1 超过 6 音节的超长词条跳过不进内存")
check(dicts.lookup_boost("qxciqi") == nil, "1 未开 boost 时 lookup_boost 为 nil")
check(dicts.matches_boost_tokens({ "qx", "ci", "qi" }, 6) == false, "1 未开 boost 时不命中 matches_boost_tokens")
check(dicts.matches_fallback_tokens({ "lz", "mu" }, 6) == true, "1 fallback 命中 matches_fallback_tokens")

-- 2. plugin_settings：支持 boost=true 及旧版 priority=boost 兼容
write_file(user_dir .. "/plugin_settings/small-terms.tsv", "boost\ttrue\n")
write_file(user_dir .. "/plugin_settings/moegirl.tsv", "priority\tboost\n")
ctx:set_property("nova_plugins_gen", "2")
check(dicts.sync(ctx) == true, "2 递增 gen 热重载")
check(dicts.has_boost_word("切词器") and dicts.has_boost_word("蕾姆"), "2 boost=true 与旧版 priority=boost 均生效")
local qc_boost = dicts.lookup_boost("qxciqi")
check(qc_boost and qc_boost[1][1] == "切词器" and qc_boost[2][1] == "切词机", "2 lookup_boost 按权重降序")

-- 关闭 moegirl boost（仅保留 small-terms 为 boost）
os.remove(user_dir .. "/plugin_settings/moegirl.tsv")
ctx:set_property("nova_plugins_gen", "3")
dicts.sync(ctx)
check(dicts.has_boost_word("切词器") and not dicts.has_boost_word("蕾姆"), "2 删除设置后恢复默认 fallback")

-- 3 & 4. nova_sentences 端到端测试（模拟翻译器）
require("nova_quanpin")._load()
local sent = require("nova_sentences")
local mock_dict = {
    lz = { { "类", 0.30 }, { "累", 0.25 }, { "雷", 0.20 }, { "泪", 0.18 }, { "擂", 0.15 } },
    mu = { { "目", 0.30 }, { "木", 0.25 } },
    lzmu = { { "类目", 0.70 }, { "泪目", 0.50 }, { "雷目", 0.40 }, { "累木", 0.35 }, { "肋木", 0.30 }, { "类木", 0.25 } },
    wo = { { "我", 0.40 } },
    xi = { { "喜", 0.30 } },
    hr = { { "欢", 0.30 } },
    xihr = { { "喜欢", 0.75 } },
    woxihrlzmu = { { "我喜欢类目", 0.95 } },
    aa = { { "啊", 0.30 } },
    mi = { { "米", 0.30 } },
    ya = { { "呀", 0.30 } },
    qx = { { "切", 0.30 } },
    ci = { { "瓷", 0.30 }, { "词", 0.25 } },
    qi = { { "器", 0.30 } },
    ciqi = { { "瓷器", 0.65 } },
    qxciqi = { { "切瓷器", 0.85 } },
    ub = { { "收", 0.40 }, { "手", 0.30 } },
    dk = { { "到", 0.40 }, { "刀", 0.30 } },
    ubdk = { { "收到", 0.90 }, { "受到", 0.50 } },
    di = { { "的", 0.50 }, { "地", 0.45 }, { "第", 0.40 }, { "低", 0.35 }, { "滴", 0.30 },
           { "底", 0.25 }, { "敌", 0.22 }, { "弟", 0.20 }, { "帝", 0.18 }, { "递", 0.16 },
           { "蒂", 0.14 }, { "抵", 0.12 }, { "笛", 0.10 }, { "迪", 0.08 } },
    yi = { { "一", 0.50 }, { "意", 0.40 } },
    yidi = { { "一滴", 0.70 }, { "一地", 0.50 } },
    wu = { { "无", 0.40 }, { "五", 0.35 }, { "物", 0.30 }, { "午", 0.25 }, { "武", 0.20 } },
    hk = { { "好", 0.45 }, { "号", 0.30 } },
    si = { { "思", 0.40 }, { "四", 0.30 } },
    wuhk = { { "无好", 0.60 }, { "舞豪", 0.50 }, { "午好", 0.40 }, { "五号", 0.35 }, { "物耗", 0.30 } },
    yisi = { { "意思", 0.80 } },
    wuhkyisi = { { "无好意思", 0.85 } },
}
-- 给 ce shi 填 40 个真实 2 字主词库词，测试 span_words 满 PAGE_LIMIT=36 时的 4 格保底
mock_dict.ce = { { "测", 0.30 } }
mock_dict.ui = { { "试", 0.30 } }
mock_dict.ceui = {}
do
    local chars = { "甲", "乙", "丙", "丁", "戊", "己", "庚", "辛", "壬", "癸",
                    "子", "丑", "寅", "卯", "辰", "巳", "午", "未", "申", "酉",
                    "戌", "亥", "东", "西", "南", "北", "中", "上", "下", "左",
                    "右", "前", "后", "内", "外", "大", "小", "多", "少", "高" }
    for i = 1, 40 do
        mock_dict.ceui[i] = { "测" .. chars[i], 0.9 - i * 0.01 }
    end
end

local function make_env(c)
    local env = {
        engine = { context = c },
        translator = {
            query = function(_, code, seg)
                local list = {}
                for len = #code, 2, -2 do
                    local sub = code:sub(1, len)
                    for _, item in ipairs(mock_dict[sub] or {}) do
                        list[#list + 1] = { item[1], item[2], len }
                    end
                end
                local i = 0
                return {
                    iter = function()
                        return function()
                            i = i + 1
                            local item = list[i]
                            if not item then return nil end
                            local cand = Candidate("phrase", seg._start, seg._start + item[3], item[1], "")
                            cand.quality = item[2]
                            return cand
                        end
                    end,
                }
            end,
        },
        cache = {}, cache_size = 0, raw = {}, raw_size = 0,
        weights = {}, decoded = {}, deep_chars = {}, deep_chars_size = 0,
        orig = {}, aux_chars = {}, fixes = {},
        word_penalty = 0.5, tree_enabled = true, lm_enabled = false, lm_orange = false,
        max_len = 6,
    }
    return env
end

-- 3a. fallback 词库：完全不进入 words_from（零抢词、零单字污染、零补空进 beam）
ctx.input = "lzmu"
local env = make_env(ctx)
local wf = sent._words_from(env, { "lz", "mu" }, 1)
eq(wf[1][1][1], "类", "3a 单字首位保持主词库")
for _, item in ipairs(wf[1]) do
    check(item[1] ~= "礌", "3a fallback 单字不进 words_from")
end
eq(wf[2][1][1], "类目", "3a 双字首位保持主词库「类目」")
for _, item in ipairs(wf[2]) do
    check(item[1] ~= "蕾姆", "3a fallback 双字不进 words_from 主解码")
end

-- 3b. 主词库无同长词（阿米娅 3 字词）：fallback 也不注入 by_end[3]（防止 word_penalty 压垮普通切分）
ctx.input = "aamiya"
local wf3 = sent._words_from(env, { "aa", "mi", "ya" }, 1)
check(wf3[3] == nil, "3b fallback 不注入 words_from[3]")

-- 3c. boost 词库：低频/缺词提权排前；高频常用词（收到 freq >= 1000）受保护不抢第 1 位
ctx.input = "qxciqi"
local wfb = sent._words_from(env, { "qx", "ci", "qi" }, 1)
eq(wfb[3][1][1], "切词器", "3c boost 低频首位为最高权重「切词器」")
eq(wfb[3][2][1], "切词机", "3c boost 次位保持权重顺序「切词机」")
eq(wfb[3][3][1], "切瓷器", "3c 主词库排在 boost 之后")

ctx.input = "ubdk"
local wf_hi = sent._words_from(env, { "ub", "dk" }, 1)
eq(wf_hi[2][1][1], "收到", "3c boost 高频保护：「收到」保持第 1 位不被「手刀」抢")
eq(wf_hi[2][2][1], "手刀", "3c boost 高频保护：「手刀」退居第 2 位")

-- 4a. func 完整流程（fallback）：首选保持「我喜欢类目」，不再发 dict_sentences 进 LM，且无 w 标记
ctx.input = "woxihrlzmu"
ctx.composition = {
    empty = function() return false end,
    back = function()
        return { _start = 0, _end = #ctx.input, has_tag = function(_, t) return t == "abc" end }
    end,
}
local yielded = {}
yield = function(c) yielded[#yielded + 1] = c end
local function one_stream(c)
    local done = false
    return {
        iter = function()
            return function()
                if done then return nil end
                done = true
                return c
            end
        end,
    }
end
sent.func(one_stream(Candidate("sentence", 0, #ctx.input, "我喜欢类目")), env)
eq(yielded[1].text, "我喜欢类目", "4a fallback 不改变首选整句")
for i = 2, #yielded do
    check(yielded[i].text ~= "我喜欢蕾姆", "4a 不再往 LM 塞 fallback 整句（零 LM 劫持）")
end
local tree_fb = ctx:get_property("nova_tree") or ""
for line in tree_fb:gmatch("[^\n]+") do
    local flags = line:match("^([^\t]*)") or ""
    local head = flags:match("^(.-)a%d+") or flags
    check(head:find("w", 1, true) == nil, "4a fallback 树中不带 w 标记：" .. flags)
end

-- 4b. fallback 零抢词隔离：nova_sentences 未聚焦树不混入 fallback（避免 nova_lm_filter 拿去重排），
--     由位于 nova_lm_filter 之后的 nova_pairs_filter 把单块词库词注入备选列（保留前 3 主词库备选，占第 4 格）
local pairs_filter = require("nova_pairs_filter")
ctx.input = "lzmu"
ctx:set_property("nova_tree", "")
ctx:set_property("nova_cursor", "")
yielded = {}
sent.func(one_stream(Candidate("sentence", 0, #ctx.input, "类目")), env)
eq(yielded[1].text, "类目", "4b 单块 fallback 首选保持「类目」")
local tree_lzmu_pre = ctx:get_property("nova_tree") or ""
check(tree_lzmu_pre:find("蕾姆", 1, true) == nil, "4b nova_sentences 未聚焦树不放 fallback（防 LM 重排）")
local pf_lzmu = {}
yield = function(c) pf_lzmu[#pf_lzmu + 1] = c end
pairs_filter.func(one_stream(Candidate("sentence", 0, #ctx.input, "类目")), env)
local tree_lzmu_post = ctx:get_property("nova_tree") or ""
check(tree_lzmu_post:find("\t蕾姆", 1, true) ~= nil, "4b nova_pairs_filter 把单块 fallback「蕾姆」注入首屏备选：" .. tree_lzmu_post)
check(pf_lzmu[2] and pf_lzmu[2].text == "蕾姆" and pf_lzmu[2].type == "nova_dict", "4b PageDown 列表也有 nova_dict「蕾姆」")
yield = function(c) yielded[#yielded + 1] = c end

-- 4c. fallback 4 字跨块可见性（无好意思被词表切为 无|好意思）：聚焦首块（cursor=2）时首屏可见跨块 4 字词「唔好意思」
ctx.input = "wuhkyisi"
ctx:set_property("nova_tree", "")
ctx:set_property("nova_cursor", "2")
yielded = {}
local cand_wuhk = Candidate("sentence", 0, #ctx.input, "无好意思")
sent.func(one_stream(cand_wuhk), env)
eq(yielded[1].text, "无好意思", "4c fallback 4 字跨块首选保持「无好意思」")
local tree_4 = ctx:get_property("nova_tree") or ""
check(tree_4:find("唔好意思", 1, true) ~= nil, "4c 聚焦首块时跨块 4 字词「唔好意思」可见：" .. tree_4)

-- 4d. fallback 单字可见性：多字块「一滴」选中尾字「滴」（cursor=4 + char_at）时，粤语单字「啲」首屏可见，且翻页单字表在前 15 位内
ctx.input = "yidi"
ctx:set_property("nova_tree", "")
ctx:set_property("nova_cursor", "4")
ctx:set_property("nova_char_at", "4:yidi")
yielded = {}
sent.func(one_stream(Candidate("sentence", 0, #ctx.input, "一滴")), env)
local tree_di = ctx:get_property("nova_tree") or ""
local focus_alts_di = ctx:get_property("nova_focus_alts") or ""
check(tree_di:find("\t啲", 1, true) ~= nil, "4d 单字选字首屏可见粤语单字「啲」：" .. tree_di)
check(focus_alts_di:find(":啲\n", 1, true) ~= nil, "4d 单字翻页列表中包含「啲」")
ctx:set_property("nova_char_at", "")

-- 4e. fallback 翻页 4 格保底：ce ui 主词库有 40 条（> PAGE_LIMIT=36），「策士」仍可见于 nova_focus_alts
ctx.input = "ceui"
ctx:set_property("nova_tree", "")
ctx:set_property("nova_cursor", "4")
yielded = {}
sent.func(one_stream(Candidate("sentence", 0, #ctx.input, "测甲")), env)
local focus_alts_ce = ctx:get_property("nova_focus_alts") or ""
check(focus_alts_ce:find(":策士\n", 1, true) ~= nil, "4e 主词库超过 36 条时 fallback 词「策士」仍保底可见")

-- 4f. nova_pairs_filter：多块输入（wuhkyisi）只补 PageDown 整段列表 nova_dict，不往多块树首列注入
ctx.input = "wuhkyisi"
ctx:set_property("nova_tree", "0a0\t0\t4\twuhk\t无好\n0a0\t4\t8\tyisi\t意思")
ctx:set_property("nova_learned_order", "")
local pf_out = {}
yield = function(c) pf_out[#pf_out + 1] = c end
pairs_filter.func(one_stream(Candidate("sentence", 0, #ctx.input, "无好意思")), env)
eq(pf_out[1].text, "无好意思", "4f nova_pairs_filter 首选保持「无好意思」")
check(pf_out[2] and pf_out[2].text == "唔好意思" and pf_out[2].type == "nova_dict", "4f PageDown 列表包含 nova_dict「唔好意思」")
check(not (ctx:get_property("nova_tree") or ""):find("唔好意思", 1, true), "4f nova_dict 不反向注入树首列")

-- 4g. boost 小词库：首选为「切词器」且保留 w 保护；切回默认 fallback 后首选回「切瓷器」且无 w 保护
yield = function(c) yielded[#yielded + 1] = c end
ctx.input = "qxciqi"
ctx:set_property("nova_cursor", "")
ctx:set_property("nova_tree", "")
yielded = {}
sent.func(one_stream(Candidate("sentence", 0, #ctx.input, "切瓷器")), env)
eq(yielded[1].text, "切词器", "4g boost 词库优先出词「切词器」")
local tree_boost = ctx:get_property("nova_tree") or ""
local boost_flags = (tree_boost:match("^([^\t]*)") or "")
local boost_head = boost_flags:match("^(.-)a%d+") or boost_flags
check(boost_head:find("w", 1, true) ~= nil, "4g boost 词库保留 w 保护：" .. boost_flags)

write_file(user_dir .. "/plugin_settings/small-terms.tsv", "boost\tfalse\n")
ctx:set_property("nova_plugins_gen", "4")
ctx:set_property("nova_tree", "")
yielded = {}
sent.func(one_stream(Candidate("sentence", 0, #ctx.input, "切瓷器")), env)
eq(yielded[1].text, "切瓷器", "4g 关闭 boost 后首选保持「切瓷器」")
local tree_fb2 = ctx:get_property("nova_tree") or ""
local fb2_head = (tree_fb2:match("^([^\t]*)") or ""):match("^(.-)a%d+") or ""
check(fb2_head:find("w", 1, true) == nil, "4g 默认 fallback 无 w 硬保护：" .. tree_fb2)
ctx:set_property("nova_cursor", "2")
yielded = {}
sent.func(one_stream(Candidate("sentence", 0, #ctx.input, "切瓷器")), env)
local tree_fb2_focus = ctx:get_property("nova_tree") or ""
check(tree_fb2_focus:find("\t切词器", 1, true) ~= nil, "4g 默认 fallback 聚焦首块时首屏可见「切词器」：" .. tree_fb2_focus)

os.execute(string.format("rm -rf '%s'", root))
print(string.format("OK: test-dicts.lua (%d checks)", n))
