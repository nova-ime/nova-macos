-- Run from nova-macos root: lua scripts/test-dicts.lua (Lua 5.3+).
-- 词库插件分级出词（auto / fallback / boost）与防污染单测：
--   1. auto 模式：有效词条 <= SMALL_DICT_LIMIT 走 boost，超过走 fallback；
--   2. plugin_settings/<id>.tsv 覆盖：可强制小词库走 fallback、大词库走 boost，并随 nova_plugins_gen 热重载；
--   3. words_from：fallback 不抢主词库首位、不改主词库已有词排序、不污染单字、主词库无词时补空；
--      boost 保持权重降序排在主词库之前；
--   4. build_tree / func：
--      - fallback 大词库命中时不丢弃主词库首选整句（default_text），不贴 w 标记，但输出含词库词的次选整句给下游 LM；
--      - boost 小词库优先出词，同样不自动贴 w 硬保护标记；
--      - 翻页 span_words 能查到 fallback 词库词。
package.path = "nova-schema/lua/?.lua;" .. package.path

local root = os.tmpname()
os.remove(root)
local user_dir = root .. "/user"
local shared_dir = root .. "/shared"
local small_dir = root .. "/plugins/small-terms/"
local big_dir = root .. "/plugins/moegirl/"
assert(os.execute(string.format("mkdir -p '%s/plugin_settings' '%s' '%s' '%s'", user_dir, shared_dir, small_dir, big_dir)))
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

-- 准备两个词库插件：small-terms（2 条）和 moegirl（1005 条，> SMALL_DICT_LIMIT）
write_file(small_dir .. "manifest.yaml", "id: small-terms\ntype: dict\nname: 术语表\n")
write_file(small_dir .. "words.tsv", "切词器\tqie ci qi\t500\n切词机\tqie ci qi\t200\n")

write_file(big_dir .. "manifest.yaml", "id: moegirl\ntype: dict\nname: 萌娘百科\n")
do
    local rows = {
        "蕾姆\tlei mu\t99999",
        "阿米娅\ta mi ya\t88888",
        "礌\tlei\t99999",
        "一二三四五六七\tyi er san si wu liu qi\t100",
    }
    for i = 1, 1005 do
        rows[#rows + 1] = string.format("番剧词%d\tce shi\t%d", i, 10)
    end
    write_file(big_dir .. "words.tsv", table.concat(rows, "\n") .. "\n")
end

local dicts = require("nova_dicts")
local ctx = make_ctx()

-- 1. auto 模式判定
ctx:set_property("nova_dicts", small_dir .. "\n" .. big_dir)
ctx:set_property("nova_plugins_gen", "1")
check(dicts.sync(ctx) == true, "1 sync 初次加载")
check(dicts.has_boost() and dicts.has_fallback(), "1 同时有 boost 和 fallback")
check(dicts.has_boost_word("切词器") and not dicts.has_boost_word("蕾姆"), "1 小词库 boost，大词库 fallback")
check(dicts.has_word("蕾姆") and dicts.has_word("阿米娅"), "1 大词库词可查")
check(not dicts.has_word("一二三四五六七"), "1 超过 6 音节的超长词条跳过不进内存")

local lm_hits = dicts.lookup("lzmu")
check(lm_hits and lm_hits[1][1] == "蕾姆" and lm_hits[1][3] == false, "1 蕾姆为 fallback")
local qc_hits = dicts.lookup("qxciqi")
check(qc_hits and qc_hits[1][1] == "切词器" and qc_hits[1][3] == true and qc_hits[2][1] == "切词机", "1 boost 按权重降序")

check(dicts.matches_boost_tokens({ "qx", "ci", "qi" }, 6) == true, "1 小词库命中 matches_boost_tokens")
check(dicts.matches_boost_tokens({ "lz", "mu" }, 6) == false, "1 大词库不命中 matches_boost_tokens")
check(dicts.matches_fallback_tokens({ "lz", "mu" }, 6) == true, "1 大词库命中 matches_fallback_tokens")

-- 2. plugin_settings 覆盖与热重载
write_file(user_dir .. "/plugin_settings/small-terms.tsv", "priority\tfallback\n")
write_file(user_dir .. "/plugin_settings/moegirl.tsv", "priority\tboost\n")
ctx:set_property("nova_plugins_gen", "2")
check(dicts.sync(ctx) == true, "2 递增 gen 热重载")
check(not dicts.has_boost_word("切词器") and dicts.has_boost_word("蕾姆"), "2 设置覆盖生效")

-- 恢复默认（删除覆盖文件）
os.remove(user_dir .. "/plugin_settings/small-terms.tsv")
os.remove(user_dir .. "/plugin_settings/moegirl.tsv")
ctx:set_property("nova_plugins_gen", "3")
dicts.sync(ctx)
check(dicts.has_boost_word("切词器") and not dicts.has_boost_word("蕾姆"), "2 删除设置后恢复 auto")

-- 3 & 4. nova_sentences 端到端测试（模拟翻译器）
require("nova_quanpin")._load()
local sent = require("nova_sentences")
local mock_dict = {
    lz = { { "类", 0.30 }, { "累", 0.25 }, { "雷", 0.20 } },
    mu = { { "目", 0.30 }, { "木", 0.25 } },
    lzmu = { { "类目", 0.70 }, { "泪目", 0.50 } },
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
}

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

-- 3a. fallback 大词库：不抢首位、不污染单字、补空进入备选
ctx.input = "lzmu"
local env = make_env(ctx)
local wf = sent._words_from(env, { "lz", "mu" }, 1)
eq(wf[1][1][1], "类", "3a 单字首位保持主词库")
for _, item in ipairs(wf[1]) do
    check(item[1] ~= "礌", "3a fallback 大词库单字不污染主词库单字列表")
end
eq(wf[2][1][1], "类目", "3a 双字首位保持主词库「类目」")
eq(wf[2][2][1], "泪目", "3a 双字次位保持主词库「泪目」")
eq(wf[2][3][1], "蕾姆", "3a fallback 词「蕾姆」排在主词库之后作备选")
check(wf[2][3].dict_fallback == true, "3a fallback 词带 dict_fallback 标记")
check(wf[2][3][2] < wf[2][1][2], "3a fallback 分数严格低于主词库首位")

-- 3b. 主词库无同长词（阿米娅 3 字词）补空进入 words_from[3]
ctx.input = "aamiya"
local wf3 = sent._words_from(env, { "aa", "mi", "ya" }, 1)
check(wf3[3] and wf3[3][1][1] == "阿米娅" and wf3[3][1].dict_fallback == true, "3b 主词库无同长词时补空进入备选")

-- 3c. boost 小词库：按权重顺序提权排前
ctx.input = "qxciqi"
local wfb = sent._words_from(env, { "qx", "ci", "qi" }, 1)
eq(wfb[3][1][1], "切词器", "3c boost 词库首位为最高权重「切词器」")
eq(wfb[3][2][1], "切词机", "3c boost 词库次位保持权重顺序「切词机」")
eq(wfb[3][3][1], "切瓷器", "3c 主词库排在 boost 之后")

-- 4a. func 完整流程（fallback 大词库）：首选保持「我喜欢类目」，次选句包含「我喜欢蕾姆」送给 LM，且无 w 标记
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
eq(yielded[1].text, "我喜欢类目", "4a fallback 大词库不改变首选整句")
local has_rem_sentence = false
for i = 2, #yielded do
    if yielded[i].text == "我喜欢蕾姆" then has_rem_sentence = true end
end
check(has_rem_sentence, "4a 次选候选句包含「我喜欢蕾姆」供下游 LM 按上下文捞回")
local tree_fb = ctx:get_property("nova_tree") or ""
for line in tree_fb:gmatch("[^\n]+") do
    local flags = line:match("^([^\t]*)") or ""
    local head = flags:match("^(.-)a%d+") or flags
    check(head:find("w", 1, true) == nil, "4a fallback 树中不带 w 标记：" .. flags)
end

-- 4b. func 完整流程（boost 小词库）：首选为「切词器」且仅 boost 保留 w 保护（避免单打被小模型误改）
ctx.input = "qxciqi"
ctx:set_property("nova_tree", "")
yielded = {}
sent.func(one_stream(Candidate("sentence", 0, #ctx.input, "切瓷器")), env)
eq(yielded[1].text, "切词器", "4b boost 小词库仍可优先出词「切词器」")
local tree_boost = ctx:get_property("nova_tree") or ""
local boost_flags = (tree_boost:match("^([^\t]*)") or "")
local boost_head = boost_flags:match("^(.-)a%d+") or boost_flags
check(boost_head:find("w", 1, true) ~= nil, "4b boost 小词库保留 w 保护：" .. boost_flags)

-- 4c. 将小词库手动切为 fallback：不再抢首选、不再贴 w 标记
write_file(user_dir .. "/plugin_settings/small-terms.tsv", "priority\tfallback\n")
ctx:set_property("nova_plugins_gen", "4")
ctx:set_property("nova_tree", "")
yielded = {}
sent.func(one_stream(Candidate("sentence", 0, #ctx.input, "切瓷器")), env)
eq(yielded[1].text, "切瓷器", "4c 小词库切为 fallback 后首选保持「切瓷器」")
local tree_fb2 = ctx:get_property("nova_tree") or ""
local fb2_head = (tree_fb2:match("^([^\t]*)") or ""):match("^(.-)a%d+") or ""
check(fb2_head:find("w", 1, true) == nil, "4c fallback 模式无 w 硬保护：" .. tree_fb2)
local has_qieciqi = false
for i = 2, #yielded do
    if yielded[i].text == "切词器" then has_qieciqi = true end
end
check(has_qieciqi, "4c fallback 模式通过 dict_sentences 把「切词器」送进次选候选句给 LM")

os.execute(string.format("rm -rf '%s'", root))
print(string.format("OK: test-dicts.lua (%d checks)", n))
