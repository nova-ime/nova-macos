-- Run from the repo root: lua scripts/test-english.lua (Lua 5.3+).
-- Uses the real quanpin table and English dictionaries. Rime's translator is a
-- stub: this checks English routing and preservation of the upstream Chinese tree.
package.path = "nova-schema/lua/?.lua;" .. package.path
rime_api = { get_user_data_dir = function() return "nova-schema" end,
             get_shared_data_dir = function() return "nova-schema" end }
log = { error = error }
Segment = function(a, b) return { _start = a, _end = b } end
Set = function(t) return t end
Candidate = function(kind, a, b, text) return { type = kind, _start = a, _end = b, text = text } end
local function stream(candidates)
    return { iter = function() local i = 0; return function() i = i + 1; return candidates[i] end end }
end
local q = require("nova_quanpin")
q._load()
local english = require("nova_english")
local context = { options = { quanpin = true, english = true }, properties = {} }
function context:get_option(k) return self.options[k] or false end
function context:get_property(k) return self.properties[k] end
function context:set_property(k, v) self.properties[k] = v end
local seg
context.composition = { empty = function() return false end, back = function() return seg end }
local translations = { ba = "把", fhdk = "放到", vsjm = "中间", hkys = "好用", ge = "个", ve = "这", fh = "放", dk = "到", vs = "中", jm = "间", hk = "好", woys = "我用", vege = "这个", wode = "我的", lldkle = "来到了", mytmkl = "明天开",
                       xxdlma = "写代码", hfhk = "很好", yhhlzlma = "洋还在吗", yh = "洋", hlzl = "还在", ma = "吗",
                       wozlys = "我在用", wozl = "我在", ys = "用" }
local word_types = { yh = "table", hlzl = "table", ma = "table", woys = "table", vege = "table",
                     wode = "table", lldkle = "table", mytmkl = "table", xxdlma = "table", hfhk = "table",
                     wozl = "table", ys = "table" }
local alt_list = { yh = { "洋", "扬", "阳" }, ys = { "用", "拥" } }
Component = { Translator = function() return { query = function(_, code)
    if alt_list[code] then
        local cands = {}
        for _, txt in ipairs(alt_list[code]) do
            cands[#cands + 1] = { text = txt, _end = #code, type = word_types[code] or "sentence" }
        end
        return stream(cands)
    end
    return stream({ { text = translations[code] or "中文", _end = #code, type = word_types[code] or "sentence" } })
end } end }
local env = { engine = { context = context } }
english.init(env)
local n = 0
local function run(raw, expected, fuzzy, tree)
    -- 模糊音开着时：平翘舌和前后鼻音全开（内置开关的分组名，见 nova_quanpin 的 FUZZY_INITIALS）。
    local groups = fuzzy and { ["z-zh"] = true, ["c-ch"] = true, ["s-sh"] = true, ["an-ang"] = true,
        ["en-eng"] = true, ["in-ing"] = true, ["ian-iang"] = true, ["uan-uang"] = true } or nil
    local units = q._tokenize(raw, "", false, "quanpin", groups)
    local code = ""
    for _, u in ipairs(units) do code = code .. u.code end
    context.input = code
    seg = { _start = 0, _end = #code, has_tag = function(_, tag) return tag == "abc" end }
    context.properties = { nova_qp_raw = raw, nova_tree = tree or "0\n0\n" }
    local original = context.properties.nova_tree
    local candidates = {}
    yield = function(c) candidates[#candidates + 1] = c end
    english.func(stream({ Candidate("sentence", 0, #code, "保留中文树") }), env)
    assert(candidates[1].text == (expected or "保留中文树"), raw .. ": " .. candidates[1].text)
    if not expected then assert(context.properties.nova_tree == original, raw .. ": tree overwritten") end
    n = n + 1
end
for _, raw in ipairs { "fnag", "bifnagshuo", "fnagfa", "zhegefnag", "zhegefnagfa", "zhegezhognwen",
    "shagnhai", "xniagfa", "chnagjian", "gognzuo", "zhegeshagnwu", "qingwnebifnagshuo",
    "fnagzhogn", "fnagshagnzhogn", "fnagzhognshagnchnag", "fnagf", "zhegefnagf", "beij" } do run(raw) end
for _, raw in ipairs { "zuang", "suang", "zhegezuang", "zhegesuang", "zuangsuang", "zuangsuangzuang" } do run(raw, nil, true) end
for _, raw in ipairs { "python", "wifi", "because", "pyth" } do run(raw, raw) end
for raw, text in pairs { woyongpythonxiedaima = "我用python写代码", zhegeprompthenhao = "这个prompt很好",
    banovafangdaozhongjian = "把nova放到中间", zhegenovahaoyong = "这个nova好用",
    wodeiphone = "我的iphone", laidaoletokyo = "来到了tokyo", mingtiankaimeeting = "明天开meeting",
    zhegeqwerty = "这个qwerty", zhegegguf = "这个gguf", woyongvllm = "我用vllm", zhegepytorch = "这个pytorch" } do run(raw, text) end
run("make", nil, false, "0")
run("yigen")
run("lianggen")
run("suoyin")
run("namen")
run("meeting", "meeting", false, "0\n0\n0")
run("python", nil, false, "1\tuser-chosen")
-- 日期（#40 osj：recognizer 先处理 j 时 nova_qp_raw 仍是 os，seg 同时带 abc 和 date 标签）和符号表（osx）不被英文抢首位。
do
    context.input = "osj"
    seg = { _start = 0, _end = 3, has_tag = function(_, tag) return tag == "abc" or tag == "date" end }
    context.properties = { nova_qp_raw = "os", nova_tree = "" }
    local candidates = {}
    yield = function(c) candidates[#candidates + 1] = c end
    english.func(stream({ Candidate("date", 0, 3, "12:34") }), env)
    assert(candidates[1].text == "12:34", "osj date: " .. candidates[1].text)
    assert(context.properties.nova_tree == "", "osj date: tree overwritten")
    n = n + 1
end
do
    context.input = "osx"
    seg = { _start = 0, _end = 3, has_tag = function(_, tag) return tag == "abc" end }
    context.properties = { nova_qp_raw = "osx", nova_tree = "" }
    local candidates = {}
    yield = function(c) candidates[#candidates + 1] = c end
    english.func(stream({ Candidate("nova_phrase", 0, 3, "±") }), env)
    assert(candidates[1].text == "±", "osx symbol: " .. candidates[1].text)
    assert(context.properties.nova_tree == "", "osx symbol: tree overwritten")
    n = n + 1
end
context.options.english = false
run("python")
context.options.english = true

-- 回归测试（nova-windows#27）：中英混输必须保留多词块树，不可压成单一整块，
-- 句首/句中/句末出现英文时中文段仍可聚焦、切分与改字。
local function parse_lines(tree)
    local out = {}
    for line in (tree or ""):gmatch("[^\n]+") do
        local f = {}
        for v in line:gmatch("[^\t]+") do f[#f + 1] = v end
        out[#out + 1] = { flags = f[1], from = tonumber(f[2]), to = tonumber(f[3]),
                          text = (f[5] or ""):match("^([^\31]*)"), raw = line, fields = f }
    end
    return out
end

-- 1. 句首英文：theyanghaizaima -> the | 洋 | 还在 | 吗，聚焦「洋」时能展开「扬」「阳」备选
do
    local raw = "theyanghaizaima"
    local units = q._tokenize(raw, "", false, "quanpin")
    local code = ""
    for _, u in ipairs(units) do code = code .. u.code end
    context.input = code
    seg = { _start = 0, _end = #code, has_tag = function(_, tag) return tag == "abc" end }
    -- 聚焦在「洋」（偏移 4..6，光标在 6）
    context.properties = { nova_qp_raw = raw, nova_tree = "0a0\t0\t" .. #code .. "\t" .. code .. "\t保留中文树\31",
                           nova_cursor = "6" }
    local candidates = {}
    yield = function(c) candidates[#candidates + 1] = c end
    english.func(stream({ Candidate("sentence", 0, #code, "保留中文树") }), env)
    assert(candidates[1].text == "the洋还在吗", "theyanghaizaima top: " .. candidates[1].text)
    local blks = parse_lines(context.properties.nova_tree)
    assert(#blks >= 3, "theyanghaizaima should be multi-block, got " .. #blks)
    assert(blks[1].text == "the" and blks[1].flags:find("e", 1, true), "block 1 should be English 'the'")
    assert(blks[2].text == "洋" and blks[2].flags:find("f", 1, true), "block 2 should be focused '洋'")
    assert((context.properties.nova_focus_alts or ""):find("扬", 1, true), "focused '洋' should offer '扬'")
    n = n + 1
end

-- 2. 句末英文：wozaiyonggithub -> 复用上游中文词块「我在」「用」+ 末尾独立英文块「github」
do
    local raw = "wozaiyonggithub"
    local units = q._tokenize(raw, "", false, "quanpin")
    local code = ""
    for _, u in ipairs(units) do code = code .. u.code end
    context.input = code
    seg = { _start = 0, _end = #code, has_tag = function(_, tag) return tag == "abc" end }
    local upstream = table.concat({
        "0a0\t0\t4\twozl\t我在\31",
        "0a0\t4\t6\tys\t用\31",
        "0a0\t6\t" .. #code .. "\t" .. code:sub(7) .. "\t乱码\31",
    }, "\n")
    context.properties = { nova_qp_raw = raw, nova_tree = upstream }
    local candidates = {}
    yield = function(c) candidates[#candidates + 1] = c end
    english.func(stream({ Candidate("sentence", 0, #code, "我在用乱码") }), env)
    assert(candidates[1].text == "我在用github", "wozaiyonggithub top: " .. candidates[1].text)
    local blks = parse_lines(context.properties.nova_tree)
    assert(#blks == 3, "wozaiyonggithub should have 3 blocks, got " .. #blks)
    assert(blks[1].text == "我在" and blks[2].text == "用" and blks[3].text == "github",
           "unexpected blocks: " .. blks[1].text .. "|" .. blks[2].text .. "|" .. blks[3].text)
    assert(blks[3].flags:find("e", 1, true), "trailing github should carry 'e' flag")
    n = n + 1
end

-- 3. 句中英文：woyongpythonxiedaima -> 我用 | python | 写代码
do
    local raw = "woyongpythonxiedaima"
    local units = q._tokenize(raw, "", false, "quanpin")
    local code = ""
    for _, u in ipairs(units) do code = code .. u.code end
    context.input = code
    seg = { _start = 0, _end = #code, has_tag = function(_, tag) return tag == "abc" end }
    context.properties = { nova_qp_raw = raw, nova_tree = "0\n0\n" }
    local candidates = {}
    yield = function(c) candidates[#candidates + 1] = c end
    english.func(stream({ Candidate("sentence", 0, #code, "保留中文树") }), env)
    assert(candidates[1].text == "我用python写代码", "woyongpythonxiedaima top: " .. candidates[1].text)
    local blks = parse_lines(context.properties.nova_tree)
    assert(#blks == 3 and blks[1].text == "我用" and blks[2].text == "python" and blks[3].text == "写代码",
           "woyongpythonxiedaima should have 3 blocks")
    n = n + 1
end

-- 双拼（小鹤 flypy / 自然码 zrm）中英混输回归：
--   1. 非法双拼的英文词（奇数长度或含非法音节对，如 python/hello/docker/github/ok/go）直接置顶进树；
--   2. 合法双拼的英文词（如 make/time/data）中文照旧首选，英文经 nova_tree_alts 挂树备选（不藏 PageDown）；
--   3. sp-mixed 末尾单键简拼（nova_qp_tail == ctx.input）时不抢首位，改为挂树备选。
do
    local orig_shared = rime_api.get_shared_data_dir
    rime_api.get_shared_data_dir = function() return "." end
    local function run_sp(layout, raw, zrm_code, tree, extra_props)
        context.options = { english = true, [layout] = true }
        context.input = zrm_code
        seg = { _start = 0, _end = #zrm_code, has_tag = function(_, tag) return tag == "abc" end }
        local props = {
            nova_qp_raw = (layout == "zrm" and "" or raw),
            nova_tree = tree,
            nova_layout = layout,
            nova_layout_dir = "plugins/" .. layout .. "/",
        }
        for k, v in pairs(extra_props or {}) do props[k] = v end
        context.properties = props
        local candidates = {}
        yield = function(c) candidates[#candidates + 1] = c end
        english.func(stream({ Candidate("sentence", 0, #zrm_code, "中文首选") }), env)
        n = n + 1
        return candidates, context.properties.nova_tree
    end

    -- 小鹤双拼：python / hello / docker / github / ok / api / css / html 均非完整合法小鹤双拼 -> 英文直接置顶
    for _, w in ipairs({ "python", "hello", "docker", "github", "ok", "api", "css", "html" }) do
        local cands, new_tree = run_sp("flypy", w, w, "0a0\t0\t" .. #w .. "\t" .. w .. "\t中文首选\31")
        assert(cands[1].text == w, "flypy illegal-sp should promote " .. w .. ", got " .. cands[1].text)
        assert(cands[2] and cands[2].text == "中文首选", "flypy promoted " .. w .. " keeps Chinese as #2")
        assert(new_tree:find("^0ea0\t0\t" .. #w .. "\t", 1) ~= nil, "flypy promoted " .. w .. " writes english_tree")
    end

    -- 小鹤双拼：make（ma+ke）、go（guo）均是合法小鹤双拼 -> 中文保持首选，英文挂进树备选且立即可见
    do
        local cands, new_tree = run_sp("flypy", "make", "make", "0a0\t0\t4\tmake\t马克\31")
        assert(cands[1].text == "中文首选", "flypy legal-sp make keeps Chinese #1")
        assert(cands[2] and cands[2].text == "make", "flypy legal-sp make is #2 in menu")
        assert(new_tree:find("0oa0\t0\t4\tmake\t马克\31\tmake\31\0314\0310", 1, true) ~= nil,
               "flypy legal-sp make mounted in tree overview: " .. tostring(new_tree))
        local cands_go, tree_go = run_sp("flypy", "go", "go", "0a0\t0\t2\tgo\t过\31")
        assert(cands_go[1].text == "中文首选", "flypy legal-sp go (guo) keeps Chinese #1")
        assert(tree_go:find("0oa0\t0\t2\tgo\t过\31\tgo\31\0312\0310", 1, true) ~= nil,
               "flypy legal-sp go mounted in tree overview")
    end

    -- 句中英文：小鹤 woysgithub、vegeapihfhc（api 后面错开一位）；打错键撞上生僻三字母词（dee）不当英文。
    do
        local cands, tree = run_sp("flypy", "woysgithub", "woysgithuc", "0a0\t0\t4\twoys\t我用\31\n0tua0\t4\t10\tgithuc\tgithub\31")
        assert(cands[1].text == "我用github", "flypy woysgithub: " .. cands[1].text)
        assert(tree:find("0ea0\t4\t10\t", 1, true), "github is an english block: " .. tree)
        cands = run_sp("flypy", "vegeapihfhc", "vegeapihfhy", "0a0\t0\t4\tvege\t这个\31\n0tua0\t4\t11\tapihfhy\tapihfhc\31")
        assert(cands[1].text == "这个api很好", "flypy vegeapihfhc: " .. cands[1].text)
        cands = run_sp("flypy", "vegedeehk", "vegedeehk", "0a0\t0\t9\tvegedeehk\t中文首选\31")
        assert(cands[1].text == "中文首选", "flypy dee is not english")
        -- 切得通的双拼首选不动，英文写法第 2：这个 | 拿土 | 热。
        cands = run_sp("flypy", "vegenature", "vegenature",
            "0a0\t0\t4\tvege\t这个\31\n0a0\t4\t8\tnatu\t拿土\31\n0a0\t8\t10\tre\t热\31")
        assert(cands[1].text == "中文首选" and cands[2].text == "这个nature", "flypy vegenature #2: " .. tostring(cands[2] and cands[2].text))
        -- 只占一块、4 个字母的多半是真中文（错的）：不给。
        cands = run_sp("flypy", "vegecode", "vegecode", "0a0\t0\t4\tvege\t这个\31\n0a0\t4\t8\tcode\t错的\31")
        assert(not cands[2], "flypy vegecode has no #2")
    end

    -- 小鹤双拼多块树已有 o 块（第 2 块）：英文挂到已有 o 块，保持单列
    do
        local tree = "0a0\t0\t2\tma\t吗\31\n0oa0\t2\t4\tke\t可\31\t克\31\0314"
        local cands, new_tree = run_sp("flypy", "make", "make", tree)
        assert(cands[1].text == "中文首选", "flypy multi-block make keeps Chinese #1")
        local l1, l2 = new_tree:match("^([^\n]+)\n([^\n]+)$")
        assert(l1 == "0a0\t0\t2\tma\t吗\31", "block 1 untouched")
        assert(l2:find("make\31\0314\0310", 1, true) ~= nil, "make mounted on existing o block 2")
    end

    -- sp-mixed 末尾单键简拼（nova_qp_tail == ctx.input）：不抢首位，改为挂树备选
    do
        local cands, new_tree = run_sp("flypy", "buy", "buyV", "0a0\t0\t4\tbuyV\t不要\31", { nova_qp_tail = "buyV" })
        assert(cands[1].text == "中文首选", "sp-mixed tail buy must not hijack #1")
        assert(new_tree:find("buy\31\0314\0310", 1, true) ~= nil, "sp-mixed tail buy still visible in tree alts")
    end

    -- 自然码双拼同样生效：python 置顶，make 挂树备选
    do
        local cands1 = run_sp("zrm", "python", "python", "0a0\t0\t6\tpython\t中文首选\31")
        assert(cands1[1].text == "python", "zrm illegal-sp python promoted")
        local cands2, new_tree2 = run_sp("zrm", "make", "make", "0a0\t0\t4\tmake\t马克\31")
        assert(cands2[1].text == "中文首选", "zrm legal-sp make keeps Chinese #1")
        assert(new_tree2:find("make\31\0314\0310", 1, true) ~= nil, "zrm legal-sp make mounted in tree")
    end
end

-- 句末只是英文词头（hoo ← hood）、又能纠成常用音节（hao）：中文第 1，带英文的写法第 2，前面的字和首选一样；
-- 整个英文词、单独打的词头、不能纠的词头照旧。
do
    context.options = { quanpin = true, english = true }
    local function menu(raw, top, tree)
        local units, code = q._tokenize(raw, "", false, "quanpin"), ""
        for _, u in ipairs(units) do code = code .. u.code end
        context.input = code
        seg = { _start = 0, _end = #code, has_tag = function(_, tag) return tag == "abc" end }
        context.properties = { nova_qp_raw = raw, nova_tree = tree(#code, code) }
        local out = {}
        yield = function(c) out[#out + 1] = c.text end
        -- 和 Rime 一样，第二次 iter() 接着往下走，不从头再来。
        local next_cand = stream({ Candidate("sentence", 0, #code, top), Candidate("sentence", 0, #code, "别的") }):iter()
        english.func({ iter = function() return next_cand end }, env)
        n = n + 1
        return out, context.properties.nova_tree
    end
    local function one(top) return function(len, code) return table.concat({ "0oa0", "0", tostring(len), code, top .. "\31" }, "\t") end end
    for raw, tail in pairs({ henhoo = "hoo", henhoa = "hoa" }) do
        local out, tree = menu(raw, "狠好", one("狠好"))
        assert(out[1] == "狠好" and out[2] == "狠" .. tail and out[3] == "别的", raw .. ": " .. table.concat(out, "|"))
        assert(tree:find("狠好\31\t狠" .. tail, 1, true), raw .. ": " .. tree)
    end
    for raw, want in pairs({ henhook = "hook", henhood = "hood" }) do
        local out = menu(raw, "中文", one("中文"))
        assert(out[1]:sub(-#want) == want, raw .. ": " .. out[1])
    end
end
print("PASS " .. n .. " English routing/tree regression cases")
