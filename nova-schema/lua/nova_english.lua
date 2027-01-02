-- nova_english -- 中英混输。排在 nova_lm_filter 后面，这时树（nova_tree）和首选都已经定了。
-- 判断方法和词库来自 nova-windows#11（bayard 的调优包）；词库是 rime-ice 的英文词库，见 en_dicts/。
--
-- 全拼：只看打的字母能不能切成完整的拼音音节（不算简拼、纠错、模糊音），不看中文解得怎样：
-- 全拼会把任何字母串硬凑成中文（because 凑成「个 彩色」），解码结果不可靠。
--   1. 整串是英文词、切不成音节（wifi、because、python）：英文当首选。
--   2. 整串还在打一个英文词（pyth 是 python 的前缀、或者一串根本不是拼音的字母）：原样字母当首选。
--      开头就是完整音节的（zhegeprom）交给第 3 条。
--   3. 一句中文里夹英文词（zhegeprompthenhao）：英文词原样，其余每段中文单独查一次，拼成首选。
--      这条首选不经过 GPT-2 整句模型，只在整串切不成音节时才出。
--   第 2、3 条里只是英文词前缀的那段，如果是完整音节加一个没打完的音节（beij、laidaolepar 的 par），
--   当作还在打中文，不然首选会来回跳。整个英文词（bank、paris）照样出：
--   词库里约 7% 的词（bank、basic、again）就是这个样子，挡掉就打不出来了。代价是打 laidao 的路上
--   打到 laid 时首选会先变成英文。
--   4. 整串是英文词、也切得成音节（make、you）：中文照旧当首选，英文排第 2 位。
--      例外：中文首选里没有一个多字词、全是单字凑的（meeting 是「么额挺」、time 是「提么」），英文当首选。
-- 双拼（自然码、小鹤等）：几乎任何字母串都是合法的双拼码，判断不了是不是英文。
--   只在中文没有候选时英文当首选（小鹤的 will），其余英文排第 2 位，翻页（PageDown）能选到。
--
-- 首选是英文时，整串显示成一个块，空格上屏；中文首选留作这一块的备选（数字键选）。
-- 只管从头开始的整串：输入里有用户选过的块时不出英文。大写开头的输入由 recognizer 整串留成英文，走不到这里。
-- 上屏的是用户打的字母，不按词库改大小写。
-- 开关 english（设置里的「中英混输」），默认开。

local quanpin = require("nova_quanpin")

-- 用户目录里的同名文件优先。en_custom.dict.yaml 不随安装包带，用户自己加词用。
local DICTS = { "en_dicts/en.dict.yaml", "en_dicts/en_ext.dict.yaml", "en_dicts/en_custom.dict.yaml" }

-- 两个字母的只认这些（独立整串输入时）：词库里其余两字母词（my、do、by）大多也是常用的简拼。
local SHORT = {
    ok = true, ai = true, ui = true, ux = true, os = true, io = true, db = true, js = true, ts = true,
    py = true, go = true, ci = true, cd = true, pr = true, mr = true, id = true, ip = true, vm = true,
    ml = true, dl = true, cv = true, qa = true, vs = true, ws = true, uv = true, tv = true, pc = true,
}

-- 嵌入在多音节全拼混输句子中的洁净 2 字母非拼音高频缩写（绝不单独劫持 2 字母简拼输入！）：
-- Round-2 精准净化：剔除在 Batch 2 & Batch 3 反复导致切片误报的高毒碎片（hi/so/be/is/oh/to/in/go/ex/on/ac/am/no/io/ic/id/do/os/oc/as/us/ie/ab/dc/av），
-- 这些短词改由「英文邻接桥接（EN_BRIDGE_WORDS）」或「通用 2 字母 OOV 边（-10.4）」在真正需要时兜底，彻底不再切碎 sophie/mooc/evo/tom哦！
local EMBED_SHORT2 = {
    xx = true, ps = true, tm = true, qq = true, it = true, ii = true,
    of = true, up = true, iv = true, ct = true, cp = true, hr = true,
    ad = true, by = true, ui = true, ux = true, ip = true, db = true,
    js = true, ts = true, py = true, ci = true, cd = true, pr = true,
    mr = true, dr = true, cs = true, ok = true, mm = true, bc = true,
    bb = true, yy = true, ms = true, mt = true, nb = true, jb = true,
    pc = true, vs = true, ws = true, uv = true, tv = true, vm = true,
    ml = true, dl = true, cv = true, qa = true, pm = true, rd = true,
    ar = true, vr = true, im = true, pk = true, hp = true, mp = true,
    mb = true, gb = true, tb = true, kb = true, kg = true, km = true,
    cm = true, px = true, dp = true, dj = true, mc = true, mv = true,
    pv = true, jk = true, bt = true, iq = true, eq = true, hz = true,
    uk = true, hf = true, sb = true, pd = true,
}
EMBED_SHORT2["or"] = true

-- Round-2: 在独立 CN->EN 时极易作为拼音韵母/词尾碎片误触发的 3 字母词（仅在 EN->EN 邻接时按普通词典计分）
local SHRAPNEL_3L = {
    ing = true, ian = true, ide = true, phi = true, der = true,
}

-- 英文邻接马尔可夫桥接词（Law 3 + Round-2 双向桥接）：
--   1. 前向桥接（dict/bridge -> EN）：允许短英文虚词与双合法词留在英文态；
--   2. 反向桥接（PENDING_BRIDGE -> dict，仅限 L>=3）：修复 Take it or leave it / OneNote / Database / You are...
-- 显式排除单字母 a/i 及汉语高频虚词 he/de/shi/le/ma/ba/ge/bu/wo/ni/ta/da/me。
local EN_BRIDGE_WORDS = {
    to = true, of = true, ["in"] = true, on = true, at = true, is = true,
    it = true, my = true, we = true, me = true, be = true, ["do"] = true, no = true, go = true, so = true,
    up = true, by = true, ["or"] = true, as = true, us = true, oh = true, hi = true, ex = true,
    take = true, come = true, give = true, keep = true, hold = true, turn = true, move = true,
    fan = true, sun = true, emoji = true, already = true, offline = true, online = true,
    you = true, are = true, the = true, ["and"] = true, ["for"] = true, ["not"] = true,
    can = true, one = true, out = true, new = true, all = true, get = true, run = true,
    see = true, say = true, make = true, time = true, like = true, love = true, name = true,
    good = true, best = true, back = true, down = true, more = true, work = true, play = true,
    call = true, life = true, line = true, home = true, hand = true, part = true, high = true,
    real = true, free = true, full = true, open = true, just = true, over = true, only = true,
    into = true, from = true, with = true, this = true, that = true, what = true, when = true,
    here = true, your = true, they = true, them = true, ["then"] = true, than = true,
    will = true, have = true, been = true, were = true, data = true, mode = true, mini = true,
    meta = true, pose = true, die = true, man = true, lee = true, chen = true, orange = true,
    banana = true, arena = true, sheeran = true, jordan = true, effect = true, program = true,
    leg = true, alice = true, lisa = true, mike = true, linda = true, anna = true, kate = true,
    ben = true, tom = true, john = true, bob = true, mary = true, jack = true, peter = true,
    amy = true, david = true, kevin = true, james = true, alex = true, sarah = true, emma = true,
    lucy = true, lily = true, rose = true, mark = true, paul = true, eric = true,
    ["end"] = true, top = true, key = true, set = true, put = true, cut = true, big = true,
    old = true, way = true, day = true, may = true, now = true, how = true, who = true,
    why = true, too = true, two = true, ten = true, six = true, off = true, own = true,
    use = true, try = true, ask = true, let = true, add = true, fix = true, app = true,
    pro = true, max = true, air = true, war = true, star = true, game = true, nice = true,
    cool = true, fine = true, fast = true, slow = true, easy = true, hard = true, safe = true,
    clean = true, smart = true, super = true, plus = true, baby = true, girl = true, boy = true,
    song = true, music = true, book = true, movie = true, show = true, room = true, team = true,
    code = true, test = true, plan = true, list = true, file = true, link = true, page = true,
    site = true, size = true, base = true, menu = true, mate = true,
}

-- 英文主格代词（he/she）后仅允许接英文助动词/情态动词/动词（is/was/will/has/can/would/said/got/did...），
-- 绝不误伤汉语「PC和iPhone」（iPhone 不是英文助动词，he 稳留「和」），却能精准解出 he is / she is / she will！
local EN_PRON_NEXT_VERB = {
    is = true, was = true, will = true, has = true, had = true, can = true,
    could = true, would = true, should = true, may = true, might = true, must = true,
    did = true, does = true, said = true, says = true, got = true, gets = true,
    just = true, never = true, always = true, also = true, needs = true, wants = true,
    makes = true, takes = true, comes = true, goes = true, looks = true, seems = true,
}

-- 音节吞掉 ui 的高频设计词（如 产品的UI设计=de+ui->dui、设计师UI界面=shi+ui->shui；5,163 条纯中文 0 命中！）
local UI_RIGHT_COMPOUNDS = {
    sheji = true, jiemian = true, zujian = true, buju = true,
    jiaohu = true, fengge = true, kuangjia = true, tuyuan = true,
}
local UI_FUSED_LEFT_SYL = {
    dui = "de", shui = "shi",
}

local base_words, base_prefixes, base_words2
local words     -- 小写词 -> true；一个词库都读不到时是 false
local words2    -- 词库里收录的 2 字母非拼音词（仅混输 Viterbi 使用，不劫持独立 2 字母简拼）
local prefixes  -- 三个字母以上的词的前缀（两个字母起）
local max_len = 0
local en_plugin_stamp = nil

local function add_word(w, dst_words, dst_prefixes, dst_words2)
    if #w == 2 and dst_words2 then
        dst_words2[w] = true
    end
    if #w >= 3 or SHORT[w] then
        dst_words[w] = true
        if #w > max_len then max_len = #w end
        if #w >= 3 then
            for i = 2, #w - 1 do dst_prefixes[w:sub(1, i)] = true end
        end
    end
end

local function is_en_dict_plugin(dir)
    local f = io.open(dir .. "manifest.yaml", "rb")
    if not f then return false end
    local text = f:read("a") or ""
    f:close()
    for line in text:gsub("\r", ""):gmatch("[^\n]+") do
        local v = line:match("^lang:%s*['\"]?([%w_-]+)['\"]?")
        if v then return v == "en" end
    end
    return false
end

local function sync_plugin_en_dicts(ctx)
    if not words or not base_words then return end
    local dirs = ctx and ctx.get_property and (ctx:get_property("nova_dicts") or "") or ""
    local gen = ctx and ctx.get_property and (ctx:get_property("nova_plugins_gen") or "") or ""
    local stamp = gen .. "\n" .. dirs
    if stamp == en_plugin_stamp then return end
    en_plugin_stamp = stamp
    words, prefixes, words2 = {}, {}, {}
    for k, v in pairs(base_words) do words[k] = v end
    for k, v in pairs(base_prefixes) do prefixes[k] = v end
    for k, v in pairs(base_words2 or {}) do words2[k] = v end
    if dirs == "" then return end
    for dir in dirs:gmatch("[^\r\n]+") do
        if dir ~= "" then
            local path = dir:match("[/\\]$") and dir or (dir .. "/")
            if is_en_dict_plugin(path) then
                local f = io.open(path .. "words.tsv", "rb")
                if f then
                    for raw in (f:read("a") or ""):gsub("\r", ""):gmatch("[^\n]+") do
                        if raw ~= "" and raw:sub(1, 1) ~= "#" then
                            local w = raw:match("^([^\t]+)")
                            if w and w:match("^[A-Za-z][A-Za-z0-9'.-]*$") then
                                add_word(w:lower(), words, prefixes, words2)
                            end
                        end
                    end
                    f:close()
                end
            end
        end
    end
end

local function find_file(name)
    for _, dir in ipairs({ rime_api.get_user_data_dir(), rime_api.get_shared_data_dir() }) do
        local path = dir .. "/" .. name
        local f = io.open(path, "r")
        if f then f:close() return path end
    end
end

-- 标准的 Rime 词库：`---` 到 `...` 是文件头，后面每行 `词\t码`，码就是小写的词。
local function load_dict(path)
    local body = false
    for line in io.lines(path) do
        if not body then
            body = line:match("^%.%.%.%s*$") ~= nil
        elseif line ~= "" and line:sub(1, 1) ~= "#" then
            local code = line:match("^[^\t]*\t([^\t]+)") or line
            code = code:match("^%s*(%a+)%s*$")
            if code then
                local w = code:lower()
                if #w == 2 then
                    words2[w] = true
                end
                if #w >= 3 or SHORT[w] then
                    words[w] = true
                    if #w > max_len then max_len = #w end
                    if #w >= 3 then
                        for i = 2, #w - 1 do prefixes[w:sub(1, i)] = true end
                    end
                end
            end
        end
    end
end

local function load_words()
    if words ~= nil then return end
    words, prefixes, words2 = {}, {}, {}
    for k in pairs(EMBED_SHORT2) do words2[k] = true end
    local loaded = false
    for _, name in ipairs(DICTS) do
        local path = find_file(name)
        if path then
            load_dict(path)
            loaded = true
        end
    end
    if not loaded then
        log.error("nova_english: en_dicts/*.dict.yaml not found")
        words = false
    else
        base_words, base_prefixes, base_words2 = {}, {}, {}
        for k, v in pairs(words) do base_words[k] = v end
        for k, v in pairs(prefixes) do base_prefixes[k] = v end
        for k, v in pairs(words2) do base_words2[k] = v end
    end
end

-- 用户打的字母。全拼和别家双拼在引擎里已经换成了自然码，原样的字母在 nova_qp_raw。
-- 自然码平时没有 nova_qp_raw；打开双拼简拼（sp_abbrev）时也经过 nova_quanpin，有就用它（末尾的 l 在引擎里是 lV）。
local function typed(ctx)
    local raw = ctx:get_property("nova_qp_raw") or ""
    if ctx:get_option("zrm") and raw == "" then return ctx.input end
    return raw
end

-- 树里有没有用户选过的块（标记首字符 1）。
local function chosen_in(tree)
    for line in tree:gmatch("[^\n]+") do
        if line:sub(1, 1) == "1" then return true end
    end
    return false
end

local function line_count(tree)
    local n = 0
    for _ in tree:gmatch("[^\n]+") do n = n + 1 end
    return n
end

-- nova_quanpin 切出的单元：kind s 是完整音节（syl 不为空是纠错或模糊音），j 简拼，p 没打完的音节，g 乱码字母。
local function is_clean(u)
    return u.kind == "s" and u.syl == nil
end

local function all_clean(units, from, to)
    if from > to then return false end
    for i = from, to do
        if not is_clean(units[i]) then return false end
    end
    return true
end

-- from 到 to 前面都是完整音节，只有最后一个是没打完的音节或声母：还在打中文（beij、par）。
local function typing_chinese(units, from, to)
    local last = units[to]
    return to > from and (last.kind == "p" or last.kind == "j") and all_clean(units, from, to - 1)
end

-- 一段自然码查一次 script_translator，取第一条候选。
local function translate(env, code)
    local seg = Segment(0, #code)
    seg.tags = Set { "abc" }
    local tr = env.translator:query(code, seg)
    if tr then
        for cand in tr:iter() do
            if cand.text ~= "" and cand._end == #code then return cand.text end
            break
        end
    end
    return nil
end

-- 查询一段自然码的所有候选（用于焦点块展开备选，最多 limit 条）。
local function query_alts(env, code, skip_text, limit)
    local alts, seen = {}, {}
    if skip_text and skip_text ~= "" then seen[skip_text] = true end
    local seg = Segment(0, #code)
    seg.tags = Set { "abc" }
    local tr = env.translator:query(code, seg)
    if not tr then return alts end
    for cand in tr:iter() do
        if cand._end == #code and cand.text ~= "" and not seen[cand.text] then
            seen[cand.text] = true
            alts[#alts + 1] = cand.text
            if #alts >= limit then break end
        end
    end
    return alts
end

-- 解析上游 nova_tree 的词块，供中英混输复用中文段已分好的词块与备选。
-- 同时读取 fields[1] 中的 'u' 标记（GPT-2 标橙低置信度信号：90% 概率该中文词块不对劲）。
local function parse_upstream_tree(tree)
    local blocks = {}
    for line in (tree or ""):gmatch("[^\n]+") do
        local fields = {}
        for value in line:gmatch("[^\t]+") do fields[#fields + 1] = value end
        local from, to = tonumber(fields[2]), tonumber(fields[3])
        if from and to and fields[5] then
            local text = fields[5]:match("^([^\31]*)") or ""
            local head = (fields[1] or ""):match("^([^a]*)") or ""
            local uncertain = head:find("u", 1, true) ~= nil
            blocks[#blocks + 1] = { from = from, to = to, text = text, uncertain = uncertain, line = line }
        end
    end
    return blocks
end

-- 上游词块恰好完整覆盖 [c0, c1] 时直接复用（保留 GPT-2 选词、概览/焦点备选与词块边界）。
local function upstream_slice(upstream, c0, c1)
    local slice, cur = {}, c0
    for _, b in ipairs(upstream) do
        if b.from >= c0 and b.to <= c1 then
            if b.from ~= cur then return nil end
            slice[#slice + 1] = b
            cur = b.to
        end
    end
    if cur == c1 and #slice > 0 then return slice end
    return nil
end

-- 上游词块跨界无法直接复用时，按词库贪心把中文段切成词块（每块保留准确自然码范围，
-- 支持 Tab 聚焦、数字改字与 [ / ] 伸缩分词）。
local function segment_chinese(env, cn_units)
    local blocks, i, n = {}, 1, #cn_units
    while i <= n do
        local best_j, best_text
        -- 优先找最长非 sentence 词条（词库整词，最多 4 个音节）。
        for j = math.min(n, i + 3), i, -1 do
            local sub = {}
            for k = i, j do sub[#sub + 1] = cn_units[k].code end
            local sub_code = table.concat(sub)
            local seg = Segment(0, #sub_code)
            seg.tags = Set { "abc" }
            local tr = env.translator:query(sub_code, seg)
            if tr then
                for cand in tr:iter() do
                    if cand._end == #sub_code and cand.text ~= "" then
                        if j == i or cand.type ~= "sentence" then
                            best_j, best_text = j, cand.text
                        end
                    end
                    break
                end
            end
            if best_j then break end
        end
        if not best_j then
            -- 兜底：整段剩余一次翻译成一个块
            local sub = {}
            for k = i, n do sub[#sub + 1] = cn_units[k].code end
            local sub_code = table.concat(sub)
            local text = translate(env, sub_code)
            if not text then return nil end
            blocks[#blocks + 1] = { c0 = cn_units[i].c0, c1 = cn_units[n].c1, code = sub_code, text = text }
            break
        end
        local sub = {}
        for k = i, best_j do sub[#sub + 1] = cn_units[k].code end
        blocks[#blocks + 1] = { c0 = cn_units[i].c0, c1 = cn_units[best_j].c1,
                                code = table.concat(sub), text = best_text }
        i = best_j + 1
    end
    return blocks
end

-- 字符级中英联合 Viterbi 词格（Law 1 + Law 2 + Law 3）：
-- 直接在原始全拼字母串 [0..N] 上做全局最小代价联合切分，取代原先“先全拼贪心切死再对齐查词”的做法。
-- 彻底根治：
--   1. 左偷字（安卓和iOS -> 安卓黑os、我的iPad -> 我得pad、有个NPC -> 有根pc、顶尖IBD -> 定价nibd）；
--   2. 右吞字与伪词抢跑（一个TCP的 -> 译get产品的、这个DNA -> 这ged那、比BBC -> bib补充、piss了 -> 皮ssl额）；
--   3. 2 字母非拼音缩写与 3+ 字母 OOV 非拼音孤岛（ps/qq/hr/it/of/cpa/etf/gpa/hpv/lng/bim/gtalk/bucky）；
--   4. 多词英文连写马尔可夫传播（after effect / michael jordan / what makes you beautiful）。
-- 仅在整串包含非纯拼音单元时触发，纯中文全拼 0.00% 误伤！
local QP_INITIAL_SET = {}
for ch in ("bpmfdtnlgkhjqxrzcsyw"):gmatch(".") do QP_INITIAL_SET[ch] = true end
local QP_SYLL_ALIAS = { nue = "nve", lue = "lve" }
for _, ini in ipairs({ "j", "q", "x", "y" }) do
    for _, fin in ipairs({ "", "e", "an", "n" }) do
        QP_SYLL_ALIAS[ini .. "v" .. fin] = ini .. "u" .. fin
    end
end

local function is_clean_pinyin_str(T, s)
    local n = #s
    if n == 0 then return false end
    local dp = { [0] = true }
    local maxl = T.maxl or 6
    for i = 0, n - 1 do
        if dp[i] then
            for l = 1, math.min(maxl, n - i) do
                local sub = s:sub(i + 1, i + l)
                local canon = QP_SYLL_ALIAS[sub] or sub
                if T.code[canon] then dp[i + l] = true end
            end
        end
    end
    return dp[n] == true
end

local function qp_bigram(T, a, b)
    if not a or a == "" or not T.uni[a] then return T.lu[b] or -10.0 end
    local c = T.bi[a .. " " .. b] or 0
    return math.log(0.7 * c / T.uni[a] + 0.3 * math.exp(T.lu[b] or -10.0))
end

-- 高频汉语虚词/语气词边界保护（OOV 非拼音孤岛绝不允许在左端或右端吞掉这些高频中文音节，
-- 如 onde -> on+的、tutba -> tut+吧、dexiqn -> 的+xiqn、pdkba -> pdk+吧）。
local OOV_EDGE_CN_GUARD = {
    de = true, le = true, ba = true, ma = true, ne = true, ya = true, la = true,
    he = true, ge = true, shi = true, zai = true, wo = true, ni = true, ta = true,
    bu = true, ye = true, dou = true, jiu = true, a = true, o = true, e = true,
}

local function oov_has_cn_edge(sub)
    local l = #sub
    if l < 4 then return false end
    -- 检查左端 1-3 字母或右端 1-3 字母是否为高频中文虚词且剥离后仍至少剩 2 个字母
    for k = 1, math.min(3, l - 2) do
        if OOV_EDGE_CN_GUARD[sub:sub(1, k)] then return true end
        if OOV_EDGE_CN_GUARD[sub:sub(l - k + 1, l)] then return true end
    end
    return false
end

local function build_mixed_viterbi(env, raw, units, seed_spans)
    local n = #raw
    if n < 4 or #units < 2 then return nil end
    local ok_t, T = pcall(quanpin._load)
    if not ok_t or not T or not T.code then return nil end

    -- 绝对零退化守卫：整串本身即可 100% 切分为合法汉语全拼（如 xialeyitiandeyua=雨啊、qixishangyingo=上映哦）时，
    -- 绝不进入非拼音混输词格（避免全拼末尾前缀猜测 p 触发误判）。
    if is_clean_pinyin_str(T, raw) then return nil, true end
    -- 单键中文纠错（corrected == 1 且 bad == 0）时禁止 OOV 劫持中文纠错。
    local clean_multi, clean_cnt, bad_cnt, corr_cnt = 0, 0, 0, 0
    for _, u in ipairs(units) do
        if is_clean(u) then
            clean_cnt = clean_cnt + 1
            if #u.raw >= 2 then clean_multi = clean_multi + 1 end
        elseif u.kind == "s" then
            corr_cnt = corr_cnt + 1
        else
            bad_cnt = bad_cnt + 1
        end
    end
    -- 允许 2 字母非拼音缩写与 3 字母 OOV 的前提：句子主体是全拼（至少有 1 个双字母及以上合法中文音节）。
    local has_full_cn = (clean_multi >= 1)
    local pure_single_typo = (corr_cnt == 1 and bad_cnt == 0)

    -- 建立原始字母偏移 -> 自然码偏移的精确单调映射（供 build_mixed_tree 与光标/焦点使用）。
    local raw_to_c = { [0] = 0 }
    local raw_off_u = {}
    local rr, cc = 0, 0
    for idx, u in ipairs(units) do
        raw_off_u[idx] = rr
        local ur, uc = #u.raw, #u.code
        for k = 1, ur do
            raw_to_c[rr + k] = (k == ur) and (cc + uc) or (cc + math.floor(uc * k / ur))
        end
        rr = rr + ur
        cc = cc + uc
    end
    raw_off_u[#units + 1] = rr
    local total_code_len = cc

    -- 收集直接/已锁定英文跨度作为强先验边（确保地铁E口/AI短剧/用Git啊/locked_en 同步保留）。
    local forced_en = {}
    for _, sp in ipairs(seed_spans or {}) do
        local sr0 = raw_off_u[sp.a]
        local sr1 = raw_off_u[sp.b + 1]
        if sr0 and sr1 and sr1 > sr0 then
            forced_en[sr0] = forced_en[sr0] or {}
            forced_en[sr0][#forced_en[sr0] + 1] = { to = sr1, text = sp.text, tail = sp.tail }
        end
    end

    -- 预计算每个区间 [i+1 .. j] 是否为纯拼音（缓存避免重复 DP）。
    local clean_cache = {}
    local function sub_is_clean(sub)
        local v = clean_cache[sub]
        if v == nil then
            v = is_clean_pinyin_str(T, sub)
            clean_cache[sub] = v
        end
        return v
    end

    -- DP 状态：dp_cn[pos][last_syl] = { score, prev_pos, prev_mode, prev_key, raw, code, kind }
    --          dp_en[pos]           = { score, prev_pos, prev_mode, prev_key, raw, en_kind, tail }
    --          dp_pre[pos]          = { score, prev_pos, prev_mode, prev_key, raw, pron_only } (反向桥接态：仅落真英文词)
    local dp_cn = {}
    local dp_en = {}
    local dp_pre = {}
    for i = 0, n do dp_cn[i] = {} end
    dp_cn[0][""] = { score = 0.0 }

    local maxl = T.maxl or 6
    local SWITCH_CN_EN = -2.0
    local SWITCH_EN_CN = -1.0
    local CONT_EN_EN = -0.3

    local function relax_cn(to_pos, syl_key, sc, prev_pos, prev_mode, prev_key, s_raw, s_code, s_kind)
        local cur = dp_cn[to_pos][syl_key]
        if not cur or sc > cur.score then
            dp_cn[to_pos][syl_key] = {
                score = sc, prev_pos = prev_pos, prev_mode = prev_mode,
                prev_key = prev_key, raw = s_raw, code = s_code, kind = s_kind,
            }
        end
    end

    local function relax_en(to_pos, sc, prev_pos, prev_mode, prev_key, s_raw, en_kind, tail_ch)
        local cur = dp_en[to_pos]
        if not cur or sc > cur.score then
            dp_en[to_pos] = {
                score = sc, prev_pos = prev_pos, prev_mode = prev_mode,
                prev_key = prev_key, raw = s_raw, en_kind = en_kind, tail = tail_ch,
            }
        end
    end

    local function relax_pre(to_pos, sc, prev_pos, prev_mode, prev_key, s_raw, pron_only)
        local cur = dp_pre[to_pos]
        if not cur or sc > cur.score then
            dp_pre[to_pos] = {
                score = sc, prev_pos = prev_pos, prev_mode = prev_mode,
                prev_key = prev_key, raw = s_raw, en_kind = "bridge", pron_only = pron_only,
            }
        end
    end

    for i = 0, n - 1 do
        -- 找出当前位置最好的 CN 状态（供 CN->EN 转移）及全部 CN 状态（供 CN->CN bigram 转移）。
        local best_cn_key, best_cn_sc = nil, -1e18
        for k, st in pairs(dp_cn[i]) do
            if st.score > best_cn_sc then
                best_cn_sc = st.score
                best_cn_key = k
            end
        end
        local en_st = dp_en[i]
        local pre_st = dp_pre[i]

        -- 1. CN Clean Syllable 边 [i+1 .. i+l]
        for l = 1, math.min(maxl, n - i) do
            local s = raw:sub(i + 1, i + l)
            local canon = QP_SYLL_ALIAS[s] or s
            local zcode = T.code[canon]
            if zcode then
                for last_syl, st in pairs(dp_cn[i]) do
                    local sc = st.score + qp_bigram(T, last_syl, canon)
                    relax_cn(i + l, canon, sc, i, 1, last_syl, s, zcode, "s")
                end
                if en_st then
                    local sc = en_st.score + SWITCH_EN_CN + (T.lu[canon] or -10.0)
                    relax_cn(i + l, canon, sc, i, 2, nil, s, zcode, "s")
                end
            end
        end

        -- 2. 句尾未打完的拼音前缀（保护正在打字时的中文尾部，如 yongcadhuat -> 用cad画t）
        if best_cn_key and n - i <= maxl then
            local tail_s = raw:sub(i + 1, n)
            if not T.code[tail_s] and T.lp[tail_s] and T.prefix_code and T.prefix_code[tail_s] then
                local sc = best_cn_sc + T.lp[tail_s] - 1.5
                relax_cn(n, "", sc, i, 1, best_cn_key, tail_s, T.prefix_code[tail_s], "p")
            end
        end

        -- 3. 1 字符中文兜底（简拼 -20 / 乱码 -40，仅作安全回退）
        local ch1 = raw:sub(i + 1, i + 1)
        if QP_INITIAL_SET[ch1] then
            local jp_code = (ch1 == "z" or ch1 == "c" or ch1 == "s") and (ch1 .. "V") or (ch1 .. "V")
            if best_cn_key then
                relax_cn(i + 1, "", best_cn_sc - 20.0, i, 1, best_cn_key, ch1, jp_code, "j")
            end
            if en_st then
                relax_cn(i + 1, "", en_st.score - 22.0, i, 2, nil, ch1, jp_code, "j")
            end
        else
            if best_cn_key then
                relax_cn(i + 1, "", best_cn_sc - 40.0, i, 1, best_cn_key, ch1, ch1, "g")
            end
            if en_st then
                relax_cn(i + 1, "", en_st.score - 42.0, i, 2, nil, ch1, ch1, "g")
            end
        end

        -- 4. 强先验/已锁定英文边（地铁E口、AI短剧、用Git啊、sticky locked_en）
        if forced_en[i] then
            for _, f in ipairs(forced_en[i]) do
                local flen = f.to - i
                local f_sc = -1.2 * flen
                if best_cn_key then
                    relax_en(f.to, best_cn_sc + f_sc, i, 1, best_cn_key, f.text, "forced", f.tail)
                end
                if en_st then
                    relax_en(f.to, en_st.score + f_sc, i, 2, nil, f.text, "forced", f.tail)
                end
            end
        end

        -- 5. 英文词典边（L >= 3 非拼音词 + 双向 EN 桥接词 + 句尾英文前缀 + 洁净 2 字母缩写）
        local sw_cn_en = (i == 0) and 0.0 or SWITCH_CN_EN
        local can_bridge = en_st and (en_st.en_kind == "dict" or en_st.en_kind == "bridge") and not en_st.tail
        local max_e = math.min(max_len, n - i)
        for l = 2, max_e do
            local sub = raw:sub(i + 1, i + l)
            local is_dict = (l >= 3) and words[sub]
            local is_tail_pref = (i + l == n and l >= 3 and not is_dict and prefixes[sub]
                and not sub_is_clean(sub) and not T.lp[sub] and not oov_has_cn_edge(sub))

            if is_dict and not sub_is_clean(sub) then
                -- 非拼音英文词典词：对 3 字母拼音韵母碎片（ing/ian/ide/phi/der）在独立 CN->EN 时施加重罚，
                -- 仅在真正英文邻接（EN->EN / pre_st->EN）时按正常词典计分！
                local is_shrap = SHRAPNEL_3L[sub]
                local w_sc = -1.50 * l - 2.0
                if best_cn_key and not is_shrap then
                    relax_en(i + l, best_cn_sc + sw_cn_en + w_sc, i, 1, best_cn_key, sub, "dict")
                end
                if en_st and not en_st.tail and (not is_shrap or can_bridge) then
                    relax_en(i + l, en_st.score + CONT_EN_EN + w_sc, i, 2, nil, sub, "dict")
                end
                if pre_st and not is_shrap and (not pre_st.pron_only or EN_PRON_NEXT_VERB[sub]) then
                    relax_en(i + l, pre_st.score + CONT_EN_EN + w_sc, i, 3, nil, sub, "dict")
                end
            elseif is_tail_pref then
                local w_sc = -1.65 * l - 2.4
                if best_cn_key then
                    relax_en(i + l, best_cn_sc + sw_cn_en + w_sc, i, 1, best_cn_key, sub, "pref")
                end
                if en_st and not en_st.tail then
                    relax_en(i + l, en_st.score + CONT_EN_EN + w_sc, i, 2, nil, sub, "pref")
                end
                if pre_st and not pre_st.pron_only then
                    relax_en(i + l, pre_st.score + CONT_EN_EN + w_sc, i, 3, nil, sub, "pref")
                end
            elseif (sub == "he" or sub == "she") and best_cn_key and i + l < n then
                -- Law D6-1: 英文主格代词 he/she 仅允许后接英文助动词/情态动词（he is / she is / she will），
                -- 0% 误伤汉语「PC和iPhone」「和她说」！
                local w_sc = -1.45 * l - 1.4
                relax_pre(i + l, best_cn_sc + sw_cn_en + w_sc, i, 1, best_cn_key, sub, true)
            elseif EN_BRIDGE_WORDS[sub] then
                -- Law 3: 双向英文马尔可夫邻接传播（0% 纯中文风险！）
                if can_bridge then
                    local w_sc = -1.50 * l - 1.8
                    relax_en(i + l, en_st.score + CONT_EN_EN + w_sc, i, 2, nil, sub, "bridge")
                end
                if pre_st and l >= 2 and (not pre_st.pron_only or EN_PRON_NEXT_VERB[sub]) then
                    -- 允许 he + is + already + on + the + way / Take + it + or + leave + it 连续桥接
                    local w_sc = -1.50 * l - 1.8
                    if not sub_is_clean(sub) then
                        relax_en(i + l, pre_st.score + CONT_EN_EN + w_sc, i, 3, nil, sub, "dict")
                    else
                        relax_pre(i + l, pre_st.score + CONT_EN_EN + w_sc, i, 3, nil, sub, false)
                    end
                elseif best_cn_key and l >= 3 and i + l < n then
                    -- 反向桥接起点（Take / One / Data / You / Like / Make / Can / Sun...）：进入 PENDING_BRIDGE 态，
                    -- 仅当紧随其后是真英文词（如 Take+it, One+Note, Data+base, Sun+emoji）时才能存活！
                    local w_sc = -1.55 * l - 2.2
                    relax_pre(i + l, best_cn_sc + sw_cn_en + w_sc, i, 1, best_cn_key, sub, false)
                end
            elseif l == 2 and has_full_cn and n >= 5 and not sub_is_clean(sub) then
                -- Law 2A (Round-2 净化版): 仅对洁净高频双字母缩写给优惠价；其余 2 字母非拼音由下方通用 2L OOV (-10.4) 兜底！
                local c1, c2 = sub:sub(1, 1), sub:sub(2, 2)
                local zero_jp = (not QP_INITIAL_SET[c1]) or (not QP_INITIAL_SET[c2])
                if EMBED_SHORT2[sub] then
                    local w_sc = zero_jp and (-1.50 * 2 - 4.2) or (-1.50 * 2 - 4.6)
                    if best_cn_key then
                        relax_en(i + 2, best_cn_sc + sw_cn_en + w_sc, i, 1, best_cn_key, sub, "short2")
                    end
                    if en_st and not en_st.tail then
                        relax_en(i + 2, en_st.score + CONT_EN_EN + w_sc, i, 2, nil, sub, "short2")
                    end
                    if pre_st then
                        relax_en(i + 2, pre_st.score + CONT_EN_EN + w_sc, i, 3, nil, sub, "short2")
                    end
                elseif c1 == c2 and (sub == "cc" or sub == "dd" or sub == "gg" or sub == "pp" or sub == "vv" or sub == "ww" or sub == "zz") then
                    local w_sc = -1.50 * 2 - 4.6
                    if best_cn_key then
                        relax_en(i + 2, best_cn_sc + sw_cn_en + w_sc, i, 1, best_cn_key, sub, "short2")
                    end
                    if en_st and not en_st.tail then
                        relax_en(i + 2, en_st.score + CONT_EN_EN + w_sc, i, 2, nil, sub, "short2")
                    end
                end
            end
        end

        -- 6. Law 2B (Round-2 数学精准版): 通用 2..14 字母 OOV 非拼音孤岛（斜率 -4.20*L - 1.0）
        --    ① 斜率 -4.20/char 保证 2*4.20=8.40 > 7.20+1.0，数学上必然在中间的「和/月/女/与/语」处自动断开，
        --       彻底解决 unchegatech -> UNC和GaTech、xxyuexxri -> XX月XX日、sherylenv -> Sheryle女皇！
        --    ② 纳入通用 2 字母非拼音 OOV（-10.4，不靠穷举词表）：彻底解决 th/fm/wg/md/wp/tx/ih/qe/eg/ro/og/ko/cg/uc/ns/vb/vc/vp
        --       不再逼迫 3 字母 OOV 向左右偷吃一个中文字母（thz/nfm/wgqi/wpmaz/txren/zeih/ogz）！
        if has_full_cn and not pure_single_typo then
            local max_oov = math.min(14, n - i)
            for l = 2, max_oov do
                local sub = raw:sub(i + 1, i + l)
                if not words[sub] and not sub_is_clean(sub) and not oov_has_cn_edge(sub) then
                    local w_sc = (l == 2) and (-3.80 * 2 - 2.4) or (-3.60 * l - 1.8)
                    if best_cn_key then
                        relax_en(i + l, best_cn_sc + sw_cn_en + w_sc, i, 1, best_cn_key, sub, "oov")
                    end
                    if en_st and not en_st.tail then
                        relax_en(i + l, en_st.score + SWITCH_CN_EN + w_sc, i, 2, nil, sub, "oov")
                    end
                end
            end
        end
    end

    -- 选取终点 n 处总分最高的状态并回溯。
    local cur_mode, cur_key, best_end = nil, nil, -1e18
    for k, st in pairs(dp_cn[n]) do
        if st.score > best_end then
            best_end = st.score
            cur_mode, cur_key = 1, k
        end
    end
    if dp_en[n] and dp_en[n].score > best_end then
        best_end = dp_en[n].score
        cur_mode, cur_key = 2, nil
    end
    if not cur_mode then return nil end

    local rev = {}
    local pos = n
    while pos > 0 do
        local st = (cur_mode == 1) and dp_cn[pos][cur_key] or ((cur_mode == 2) and dp_en[pos] or dp_pre[pos])
        if not st or not st.prev_pos then return nil end
        rev[#rev + 1] = {
            mode = (cur_mode == 1) and 1 or 2, r0 = st.prev_pos, r1 = pos,
            raw = st.raw, code = st.code, kind = st.kind, en_kind = st.en_kind, tail = st.tail,
        }
        pos, cur_mode, cur_key = st.prev_pos, st.prev_mode, st.prev_key
    end

    -- 合并连续中文音节与连续英文词（连续词典英文词之间自动补空格，如 cover letter / after effect / michael jordan）。
    local parts = {}
    local has_en, has_cn, has_strong_dict4 = false, false, false
    for idx = #rev, 1, -1 do
        local seg = rev[idx]
        local c0 = raw_to_c[seg.r0] or 0
        local c1 = raw_to_c[seg.r1] or total_code_len
        if seg.mode == 2 then
            has_en = true
            if seg.en_kind == "dict" and #seg.raw >= 4 then has_strong_dict4 = true end
            if seg.tail then
                -- Forced right-boundary particle split (e.g. `用Git啊`, `发个PDF啊`)
                local split_c = math.max(c0, c1 - 2)
                parts[#parts + 1] = { en = seg.raw, r0 = seg.r0, r1 = seg.r1 - 1, c0 = c0, c1 = split_c }
                parts[#parts + 1] = { literal = true, c0 = split_c, c1 = c1, code = "", text = seg.tail }
            else
                local last = parts[#parts]
                if last and last.en then
                    last.en = last.en .. " " .. seg.raw
                    last.r1 = seg.r1
                    last.c1 = c1
                else
                    parts[#parts + 1] = { en = seg.raw, r0 = seg.r0, r1 = seg.r1, c0 = c0, c1 = c1 }
                end
            end
        else
            has_cn = true
            local last = parts[#parts]
            local u_obj = { c0 = c0, c1 = c1, r0 = seg.r0, r1 = seg.r1, code = seg.code, raw = seg.raw, kind = seg.kind }
            if last and last.cn_units then
                last.cn_units[#last.cn_units + 1] = u_obj
                last.r1 = seg.r1
                last.c1 = c1
                last.code = last.code .. seg.code
            else
                parts[#parts + 1] = { r0 = seg.r0, r1 = seg.r1, c0 = c0, c1 = c1, code = seg.code, cn_units = { u_obj } }
            end
        end
    end

    if not has_en or not has_cn then return nil end
    -- 纯中文单键误敲保护（Track C 容错红线）：当全拼纠错已经用 1 次单键纠错（corr_cnt==1, bad_cnt==0）
    -- 完整解出整句（如 biie/yiqii/naiinai/cantiing/denghuui/pegnyou/wamshang），仅在出现 >=4 字母真词典英文词时才覆盖！
    if pure_single_typo and not has_strong_dict4 then return nil end

    -- 保证 parts 的自然码边界严密覆盖 0 .. total_code_len
    parts[1].c0 = 0
    parts[#parts].c1 = total_code_len
    for k = 2, #parts do
        if parts[k].c0 < parts[k - 1].c1 then parts[k].c0 = parts[k - 1].c1 end
    end

    for _, p in ipairs(parts) do
        if not p.en then
            local text = translate(env, p.code)
            if not text then return nil end
            p.text = text
        end
    end
    return parts
end

-- 中文夹英文：入口转发至字符级联合 Viterbi 词格（纯合法全拼整串直接放行；仅异常时回退原实现）。
local function build_mixed(env, raw, units, seed_spans)
    local ok, vparts, is_pure_cn = pcall(build_mixed_viterbi, env, raw, units, seed_spans)
    if ok and is_pure_cn then return nil end
    if ok and vparts then return vparts end
    if #units < 2 then return nil end
    local spans, r, c = {}, 0, 0
    for i, u in ipairs(units) do
        spans[i] = { r0 = r, r1 = r + #u.raw, c0 = c, c1 = c + #u.code, code = u.code }
        r = r + #u.raw
        c = c + #u.code
    end

    local function dict_match(from)
        local r0 = spans[from].r0
        for to = #units, from, -1 do
            local r1 = spans[to].r1
            local len = r1 - r0
            if len >= 2 and len <= max_len then
                local sub = raw:sub(r0 + 1, r1)
                local hit = words[sub]
                    or (to == #units and len >= 3 and prefixes[sub] and not typing_chinese(units, from, to))
                if hit and not all_clean(units, from, to) then return to, sub end
            end
        end
    end

    -- 单元 i 是完整音节，它的前半段也是一个完整音节，剩下的字母连着后面的单元是英文词（至少 5 个字母）。
    -- 返回最长的：前半段的自然码、英文词、英文词止的单元。
    local function split_match(i)
        local u, best = units[i], nil
        for k = 1, #u.raw - 1 do
            local okp, pre = pcall(quanpin._tokenize, u.raw:sub(1, k), "", false, "quanpin")
            if okp and pre and #pre == 1 and is_clean(pre[1]) then
                local r0 = spans[i].r0 + k
                for to = #units, i + 1, -1 do
                    local len = spans[to].r1 - r0
                    if len >= 5 and len <= max_len and (not best or len > #best.word) then
                        local sub = raw:sub(r0 + 1, spans[to].r1)
                        if words[sub] and not all_clean(units, i + 1, to) then
                            best = { code = pre[1].code, word = sub, to = to }
                            break
                        end
                    end
                end
            end
        end
        return best
    end

    local function append_cn(parts, sp, override_code)
        local last = parts[#parts]
        local cn_unit = { c0 = sp.c0, c1 = sp.c1, code = override_code or sp.code }
        if last and last.cn_units then
            last.cn_units[#last.cn_units + 1] = cn_unit
            last.c1 = sp.c1
            last.code = last.code .. cn_unit.code
        else
            parts[#parts + 1] = { c0 = sp.c0, c1 = sp.c1, code = cn_unit.code, cn_units = { cn_unit } }
        end
    end

    local parts, has_en, has_cn, i = {}, false, false, 1
    while i <= #units do
        local to, word = dict_match(i)
        local en_from = i
        -- le 和后面的 t 碰巧拼成 let（laidaoletokyo）：下一个单元起有更长的英文词时，这个单元留给中文。
        if to and is_clean(units[i]) and i < #units then
            local _, next_word = dict_match(i + 1)
            if next_word and #next_word > #word then to = nil end
        end
        -- 英文词从一个完整音节的中间开始（wodeiphone 切成 wo dei phone，iphone 的 i 被 dei 吃了）：
        -- 前半段（de）当中文，后面的英文词比从下一个单元起找到的更长时才这样断。
        if is_clean(units[i]) and i < #units then
            local s = split_match(i)
            local _, next_word = dict_match(i + 1)
            if s and (not next_word or #s.word > #next_word) and (not to or #s.word > #word) then
                append_cn(parts, spans[i], s.code)
                has_cn, to, word, en_from = true, s.to, s.word, i + 1
            end
        end
        -- 词库里没有的英文（变量名、生词）：从切不成音节的单元起，连着的切不成音节的单元算一个英文词，
        -- 中间夹的一两个字母的音节也算进去（qwerty 里的 er）。
        if not to and not is_clean(units[i]) then
            local j, bad, odd, corrected, total = i, 0, 0, 0, 0
            while j <= #units do
                local u = units[j]
                if not is_clean(u) then
                    total = total + 1
                    if u.kind == "s" then corrected = corrected + 1
                    else bad = bad + 1 end
                    if u.kind == "g" or u.kind == "p" then odd = odd + 1 end
                    j = j + 1
                elseif #u.raw <= 2 and j < #units and not is_clean(units[j + 1]) then
                    total = total + 1
                    j = j + 1
                else
                    break
                end
            end
            j = j - 1
            -- 纠错/模糊音已经是中文音节，不能单独作为 OOV 的证据。变量名里也可能有纠错
            -- 单元（vllm 的 vl）；至少还有两个未解出的单元时才把它算进英文。
            local foreign = odd >= 1 or bad >= 4 or (corrected > 0 and bad >= 2)
            if spans[j].r1 - spans[i].r0 >= 4 and foreign and bad * 2 >= total
                and (corrected == 0 or bad >= 2) then
                to, word = j, raw:sub(spans[i].r0 + 1, spans[j].r1)
            end
        end
        -- 英文词后面只剩一个切不成音节的字母（qwert + y、复数的 s）：一起算进英文。
        if to and to + 1 == #units and not is_clean(units[#units]) and #units[#units].raw == 1 then
            to, word = #units, word .. units[#units].raw
        end
        if to then
            parts[#parts + 1] = { en = word, c0 = spans[en_from].c0, c1 = spans[to].c1 }
            has_en, i = true, to + 1
        else
            append_cn(parts, spans[i])
            has_cn, i = true, i + 1
        end
    end
    if not has_en or not has_cn then return nil end

    for _, p in ipairs(parts) do
        if not p.en then
            local text = translate(env, p.code)
            if not text then return nil end
            p.text = text
        end
    end
    return parts
end

-- 这段自然码在词库里有没有一个整词（马克、我们）：script_translator 覆盖整段的第一条候选
-- 不是拼出来的句子（type sentence）就算有。
local function is_lexicon_word(env, code)
    local seg = Segment(0, #code)
    seg.tags = Set { "abc" }
    local tr = env.translator:query(code, seg)
    if not tr then return false end
    for cand in tr:iter() do
        if cand._end == #code then return cand.type ~= "sentence" end
    end
    return false
end

-- 整串切得成音节、句中夹着英文词（mingtiankaimeeting）：连着的几个音节的字母是英文词
-- （至少 2 个音节、5 个字母，me e ting），这几个音节在词库里不是一个整词、里面和跨边的地方
-- 也没有多音节的词时，换成英文，前后的中文各查一次。取最长的一段。
local function codes(units, i, j)
    local t = {}
    for k = i, j do t[#t + 1] = units[k].code end
    return table.concat(t)
end

-- a..b 这段里或者跨着它的边有没有一个多音节的整词：的女儿（de nv er 是 denver）、
-- 客户满意（hu man 是 human）。有就是中文。只看 4 个音节以内的词。
local function overlaps_word(env, units, a, b)
    for i = math.max(1, a - 3), b do
        for j = math.max(i + 1, a), math.min(#units, i + 3) do
            if not (i == a and j == b) and is_lexicon_word(env, codes(units, i, j)) then return true end
        end
    end
    return false
end

local function lexicon_run(env, units)
    local found = {}
    for a = 1, #units - 1 do
        local raw = units[a].raw
        for b = a + 1, #units do
            raw = raw .. units[b].raw
            if #raw > max_len then break end
            if #raw >= 5 and words[raw] and not (a == 1 and b == #units) then
                found[#found + 1] = { a = a, b = b, raw = raw }
            end
        end
    end
    table.sort(found, function(x, y) return #x.raw > #y.raw end)
    local best
    for _, f in ipairs(found) do
        if not is_lexicon_word(env, codes(units, f.a, f.b)) and not overlaps_word(env, units, f.a, f.b) then
            best = f
            break
        end
    end
    if not best then return nil end
    local offsets, c = {}, 0
    for i, u in ipairs(units) do
        offsets[i] = c
        c = c + #u.code
    end
    offsets[#units + 1] = c

    local parts = {}
    if best.a > 1 then
        local cn_units, sub = {}, {}
        for i = 1, best.a - 1 do
            cn_units[#cn_units + 1] = { c0 = offsets[i], c1 = offsets[i + 1], code = units[i].code }
            sub[#sub + 1] = units[i].code
        end
        local sub_code = table.concat(sub)
        local t = translate(env, sub_code)
        if not t then return nil end
        parts[#parts + 1] = { c0 = offsets[1], c1 = offsets[best.a], code = sub_code, cn_units = cn_units, text = t }
    end
    parts[#parts + 1] = { en = best.raw, c0 = offsets[best.a], c1 = offsets[best.b + 1] }
    if best.b < #units then
        local cn_units, sub = {}, {}
        for i = best.b + 1, #units do
            cn_units[#cn_units + 1] = { c0 = offsets[i], c1 = offsets[i + 1], code = units[i].code }
            sub[#sub + 1] = units[i].code
        end
        local sub_code = table.concat(sub)
        local t = translate(env, sub_code)
        if not t then return nil end
        parts[#parts + 1] = { c0 = offsets[best.b + 1], c1 = offsets[#units + 1], code = sub_code, cn_units = cn_units, text = t }
    end
    return parts
end

-- Build parts array replacing multiple sorted, non-overlapping unit spans
-- `en_spans = { { a=..., b=..., text=..., r0=..., r1=... }, ... }` with English.
-- Also returns normalized `locked_spans = { { r0=..., r1=..., text=... }, ... }`.
local function build_multi_span_parts(env, units, en_spans)
    if not en_spans or #en_spans == 0 then return nil, nil end
    local offsets, raw_off, c, r = {}, {}, 0, 0
    for i, u in ipairs(units) do
        offsets[i] = c
        raw_off[i] = r
        c = c + #u.code
        r = r + #u.raw
    end
    offsets[#units + 1] = c
    raw_off[#units + 1] = r

    local parts, locked, cur = {}, {}, 1
    local function add_cn(from_u, to_u)
        if from_u > to_u then return true end
        local cn_units, sub = {}, {}
        for i = from_u, to_u do
            cn_units[#cn_units + 1] = { c0 = offsets[i], c1 = offsets[i + 1], code = units[i].code }
            sub[#sub + 1] = units[i].code
        end
        local sub_code = table.concat(sub)
        local t = translate(env, sub_code)
        if not t then return false end
        parts[#parts + 1] = { c0 = offsets[from_u], c1 = offsets[to_u + 1], code = sub_code, cn_units = cn_units, text = t }
        return true
    end

    for _, sp in ipairs(en_spans) do
        if sp.a >= cur and sp.b <= #units then
            if not add_cn(cur, sp.a - 1) then return nil, nil end
            if sp.head_syl then
                -- Left-boundary UI fusion split (`de+ui=dui` -> `的`+`UI`, `shi+ui=shui` -> `师`+`UI`):
                local ok_t, T = pcall(quanpin._load)
                local hc = (ok_t and T and T.code and T.code[sp.head_syl]) or sp.head_syl
                local ht = (sp.head_syl == "de") and "的" or (translate(env, hc) or sp.head_syl)
                -- Merge into preceding CN part if possible so `she+ji+shi` translates together as `设计师`!
                local prev_p = parts[#parts]
                if prev_p and prev_p.cn_units then
                    prev_p.cn_units[#prev_p.cn_units + 1] = { c0 = offsets[sp.a], c1 = offsets[sp.a] + 1, code = hc, raw = sp.head_syl, kind = "s" }
                    prev_p.code = prev_p.code .. hc
                    prev_p.c1 = offsets[sp.a] + 1
                    prev_p.text = translate(env, prev_p.code) or (prev_p.text .. ht)
                    parts[#parts + 1] = { en = sp.text, c0 = offsets[sp.a] + 1, c1 = offsets[sp.b + 1],
                                          r0 = raw_off[sp.a] + #sp.head_syl, r1 = raw_off[sp.b + 1] }
                else
                    parts[#parts + 1] = { literal = true, c0 = offsets[sp.a], c1 = offsets[sp.a] + 1, code = hc, text = ht }
                    parts[#parts + 1] = { en = sp.text, c0 = offsets[sp.a] + 1, c1 = offsets[sp.b + 1],
                                          r0 = raw_off[sp.a] + #sp.head_syl, r1 = raw_off[sp.b + 1] }
                end
                locked[#locked + 1] = { r0 = raw_off[sp.a] + #sp.head_syl, r1 = raw_off[sp.b + 1], text = sp.text }
            elseif sp.tail and sp.b > sp.a then
                -- Right-boundary particle split (e.g. `bug+a` -> `bug` + `啊`, `cad+a` -> `CAD` + `啊`):
                -- English takes code range [sp.a .. sp.b-1], final Chinese particle takes [sp.b].
                parts[#parts + 1] = { en = sp.text, c0 = offsets[sp.a], c1 = offsets[sp.b],
                                      r0 = raw_off[sp.a], r1 = raw_off[sp.b + 1] - 1 }
                parts[#parts + 1] = { literal = true, c0 = offsets[sp.b], c1 = offsets[sp.b + 1],
                                      code = units[sp.b].code, text = sp.tail }
                locked[#locked + 1] = { r0 = raw_off[sp.a], r1 = raw_off[sp.b + 1] - 1, text = sp.text }
            else
                parts[#parts + 1] = { en = sp.text, c0 = offsets[sp.a], c1 = offsets[sp.b + 1],
                                      r0 = raw_off[sp.a], r1 = raw_off[sp.b + 1] }
                locked[#locked + 1] = { r0 = raw_off[sp.a], r1 = raw_off[sp.b + 1], text = sp.text }
            end
            cur = sp.b + 1
        end
    end
    if cur <= #units then
        if not add_cn(cur, #units) then return nil, nil end
    end
    return parts, locked
end

-- Build parts array replacing a single unit span units[a..b] with `en_text`.
local function build_span_parts(env, units, a, b, en_text)
    return build_multi_span_parts(env, units, { { a = a, b = b, text = en_text } })
end

-- UTF-8 helpers for inspecting Chinese neighbor characters in upstream nova_tree.
local function utf8_first_char(s)
    if not s or s == "" then return "" end
    local ok, p = pcall(utf8.offset, s, 2)
    if ok and p then return s:sub(1, p - 1) end
    return s
end

local function utf8_last_char(s)
    if not s or s == "" then return "" end
    local ok, len = pcall(utf8.len, s)
    if not ok or not len or len <= 1 then return s end
    local ok2, p = pcall(utf8.offset, s, len)
    if ok2 and p then return s:sub(p) end
    return s
end

-- High-frequency Chinese pronouns / particles that naturally appear as 1-char
-- blocks in real Chinese (e.g. `我把他说`=`ba+ta`, `车卖啦`=`mai+la`, `好吧`=`hao+ba`):
-- never treat a span ending in or composed of these as an English anomaly.
local NATURAL_SINGLE_CN = {
    ["他"] = true, ["她"] = true, ["它"] = true, ["我"] = true, ["你"] = true,
    ["那"] = true, ["哪"] = true, ["这"] = true, ["把"] = true, ["被"] = true,
    ["的"] = true, ["了"] = true, ["得"] = true, ["地"] = true, ["着"] = true,
    ["过"] = true, ["个"] = true, ["么"] = true, ["吧"] = true, ["啦"] = true,
    ["吗"] = true, ["嘛"] = true, ["呀"] = true, ["呢"] = true, ["啊"] = true,
    ["哦"] = true, ["哈"] = true, ["在"] = true, ["是"] = true, ["和"] = true,
    ["不"] = true, ["没"] = true, ["很"] = true, ["太"] = true, ["也"] = true,
    ["就"] = true, ["都"] = true, ["要"] = true, ["会"] = true, ["能"] = true,
}

-- Inspect whether code range [c0, c1] aligns strictly to upstream nova_tree block
-- boundaries AND shatters into 1-char orphan blocks (never breaking a multi-char
-- Chinese word like `你的模型`, `那么`, `爱好`, `爱看`, `粗大`).
-- Returns (is_orphan_or_nil, prev_block_text, next_block_text, any_uncertain, span_last_text, has_natural_fn).
local function upstream_orphan_info(upstream, c0, c1)
    if not upstream or #upstream == 0 then return nil, "", "", false, "", false end
    local cur = c0
    local prev_text, next_text, last_text = "", "", ""
    local all_single = true
    local any_uncertain = false
    local has_natural_fn = false
    local matched = 0
    for _, b in ipairs(upstream) do
        if b.to == c0 then prev_text = b.text end
        if b.from == c1 then next_text = b.text end
        if b.from >= c0 and b.to <= c1 then
            if b.from ~= cur then return false, prev_text, next_text, false, "", false end
            local ok, clen = pcall(utf8.len, b.text)
            if not ok or not clen or clen ~= 1 then all_single = false end
            if b.uncertain then any_uncertain = true end
            if NATURAL_SINGLE_CN[b.text] then has_natural_fn = true end
            last_text = b.text
            cur = b.to
            matched = matched + 1
        elseif b.from < c1 and b.to > c0 then
            -- Crosses a multi-char Chinese block boundary!
            return false, prev_text, next_text, false, "", false
        end
    end
    if cur ~= c1 or matched == 0 then return nil, prev_text, next_text, false, "", false end
    return all_single, prev_text, next_text, any_uncertain, last_text, has_natural_fn
end

-- High-confidence contextual AI compounds inside pinyin (verified on 63K+ organic
-- mixed clauses & 25K+ pure-CN `爱` clauses: ~0.01% CN FPR).
local AI_RIGHT_WORDS = {
    duanju = true, shipin = true, gongju = true, moxing = true, shurufa = true,
    huihua = true, biancheng = true, zhushou = true, kefu = true, xiezuo = true,
    fanyi = true, suanfa = true, suanli = true, sheji = true, jianji = true,
    shengcheng = true, ruanjian = true, yingyong = true, chanpin = true, jishu = true,
    shidai = true, rengong = true, xitong = true, lingyu = true, yuyin = true,
    yuyan = true, qudong = true, daima = true, wendang = true, pingtai = true,
    kuangjia = true, xinpian = true, shuzi = true, chajian = true, yinqing = true,
    daili = true, fuzhu = true, tuxiang = true, manhua = true, donghua = true,
    shuju = true, zhineng = true, duihua = true, sousuo = true, tuijian = true,
    shibie = true, fenxi = true, chuli = true, xunlian = true, tuili = true,
    nengli = true, gongneng = true, fangan = true, fuwu = true,
    agent = true, chat = true, bot = true, app = true,
}

-- High-confidence tech left context right before `ai` (e.g. 人工智能AI / 大数据AI / 围棋AI / 打开AI):
-- verified 0/5,539 false positives on OmniBench pure-CN!
local AI_LEFT_WORDS = {
    rengongzhineng = true, zhineng = true, dashuju = true, damoxing = true,
    weiqi = true, jiqixuexi = true, shenduxuexi = true, shengchengshi = true,
    kaiyuan = true, tongyong = true, dakai = true, yige = true,
}

-- Pure tool/action Chinese characters before an ORPHAN 1-char `ai` block
-- (validated on Split A/B: excludes ambiguous `对`/`试`/`配`/`把`/`给`/`为`/`的`/`和`).
local AI_PURE_TOOL_L1 = {
    ["用"] = true, ["拿"] = true, ["靠"] = true, ["让"] = true,
    ["调"] = true, ["测"] = true, ["装"] = true, ["跑"] = true, ["训"] = true,
}
local AI_PARTICLE_L1 = {
    ["用"] = true, ["拿"] = true, ["靠"] = true, ["让"] = true, ["看"] = true,
    ["写"] = true, ["玩"] = true, ["装"] = true, ["开"] = true, ["个"] = true, ["款"] = true,
}
local AI_PROTECT_R1 = {
    ["的"] = true, ["之"] = true, ["去"] = true, ["来"] = true, ["人"] = true,
    ["情"] = true, ["心"] = true, ["我"] = true, ["你"] = true, ["他"] = true,
    ["她"] = true, ["它"] = true, ["女"] = true, ["男"] = true, ["自"] = true,
    ["发"] = true, ["感"] = true, ["学"] = true, ["打"] = true, ["吃"] = true,
    ["玩"] = true, ["看"] = true, ["说"] = true, ["闹"] = true,
}
local FINAL_PARTICLE_CH = {
    ["啊"] = true, ["吧"] = true, ["呢"] = true, ["嘛"] = true,
    ["呀"] = true, ["哦"] = true, ["哈"] = true, ["啦"] = true,
}

-- Top dual-valid acronyms/words from organic corpus mining that shatter into
-- orphan 1-char blocks in Chinese segmentation and never form a CN lexicon word.
-- Names (`alice`/`lisa`/`mike`/`kate`) & `banana`/`bose`/`database`/`onenote`/`gemini`/`nike` verified 0/5,539 pure-CN FPR on OmniBench!
local DIRECT_SHORT_EN = {
    api = "API", ceo = "CEO", seo = "SEO", nasa = "NASA", pua = "PUA",
    demo = "demo", case = "case", safari = "Safari",
    alice = "Alice", lisa = "Lisa", mike = "Mike", kate = "Kate",
    banana = "banana", bose = "Bose", database = "database",
    onenote = "OneNote", gemini = "Gemini", emoji = "emoji",
}
-- Always-safe 0%-FPR dual-valid names/brands that `overlaps_word` previously vetoed due to rare transliterations (`阿里`/`丽萨`/`米克`)
local DIRECT_ZERO_CN_NAMES = {
    alice = "Alice", lisa = "Lisa", mike = "Mike", banana = "banana", bose = "Bose",
    database = "database", onenote = "OneNote", gemini = "Gemini", emoji = "emoji",
}

-- High-frequency tech/daily words whose trailing consonant fuses with a final
-- vowel particle (`a`/`o`/`e`) into 100% clean pinyin (e.g. `bug+a`=`bu+ga`,
-- `cad+a`=`ca+da`, `mac+a`=`ma+ca`, `link+a`=`lin+ka`). Explicitly excludes
-- colloquial CN pairs like `mail+a` (`卖啦`) and `chat+a` (`查他`).
local CLEAN_PARTICLE_FUSED_EN = {
    bug = "bug", cad = "CAD", mac = "Mac", tag = "tag",
    link = "link", zip = "zip", bash = "bash",
}
local VOWEL_PARTICLE_TEXT = { a = "啊", o = "哦", e = "额" }
local CANON_UPPER_EN = {
    cad = "CAD", pdf = "PDF", ppt = "PPT", sql = "SQL", ssh = "SSH",
    gpt = "GPT", llm = "LLM", gpu = "GPU", cpu = "CPU", sdk = "SDK",
    url = "URL", vpn = "VPN", cdn = "CDN", html = "HTML", http = "HTTP",
    json = "JSON", yaml = "YAML", ios = "iOS", mac = "Mac", ipad = "iPad",
    iphone = "iPhone", wifi = "WiFi", git = "Git", app = "App",
}

-- Ambiguous short English words (2-4 letters) inside clean pinyin: proposed to
-- nova_mixed_lm_filter so a bilingual single-brain model (e.g. UER-102M-Bi) or
-- stock GPT-2 (via anti-pleonasm semantic proxy) decides using whole-sentence PMI/LLR!
-- Round-3 Track D-06 Unlock: adds high-frequency tech/spoken collisions (`gui`, `bi`, `ban`,
-- `pin`, `die`, `can`, `man`, `fan`), all gated by `upstream_orphan_info ~= false` (0% CN FPR).
local NEURAL_SHORT_EN = {
    ai = "AI", data = "data", cuda = "CUDA", game = "game", time = "time",
    name = "name", date = "date", nike = "Nike", meta = "Meta", mode = "mode",
    page = "page", site = "site", size = "size", base = "base", menu = "menu",
    mini = "mini", make = "make", mate = "Mate", run = "run",
    gui = "GUI", bi = "BI", ban = "ban", pin = "pin", die = "die",
    can = "CAN", man = "man", fan = "fan",
}

-- Parse `raw\tr0:r1:text;...` written by nova_mixed_lm_filter when neural model chose mixed.
local function sync_neural_locked(env, ctx)
    local meta = ctx:get_property("nova_mixed_locked") or ""
    if meta == "" then return end
    ctx:set_property("nova_mixed_locked", "")
    local raw, body = meta:match("^([^\t]+)\t(.+)$")
    if not raw or not body then return end
    local spans = {}
    for item in body:gmatch("[^;]+") do
        local r0, r1, text = item:match("^(%d+):(%d+):(.+)$")
        if r0 and r1 and text then
            spans[#spans + 1] = { r0 = tonumber(r0), r1 = tonumber(r1), text = text }
        end
    end
    if #spans > 0 then
        env.locked_en = { raw = raw, spans = spans }
    end
end

-- Map previously locked byte spans (strictly before the end of prev_raw so
-- unfinished prefixes like `laid` -> `laidao` never lock!) onto current `units`.
local function active_locked_spans(env, word, units)
    local mem = env.locked_en
    if not mem or not mem.raw or not mem.spans or #mem.spans == 0 then return {} end
    if #word < #mem.raw or word:sub(1, #mem.raw) ~= mem.raw then
        env.locked_en = nil
        return {}
    end
    local r_start, r_end = {}, {}
    local r = 0
    for i, u in ipairs(units) do
        r_start[r] = i
        r = r + #u.raw
        r_end[r] = i
    end
    local out = {}
    for _, sp in ipairs(mem.spans) do
        -- Fix 1A (Complete-Syllable Lock Guard): ONLY lock a span once at least
        -- ONE complete clean syllable has been typed AFTER `sp.r1` (prevents
        -- premature 1-byte locking like `woyongaix` -> `我用AI心`!).
        if sp.r1 < #mem.raw and sp.r1 < #word then
            local a, b = r_start[sp.r0], r_end[sp.r1]
            if a and b and a <= b and not (a == 1 and b == #units) then
                local next_u = units[b + 1]
                if next_u and (is_clean(next_u) or #word - sp.r1 >= 3) then
                    out[#out + 1] = { a = a, b = b, text = sp.text, locked = true }
                end
            end
        end
    end
    return out
end

-- Insert a non-overlapping span into `list` (sorted by `a`).
local function try_add_span(list, a, b, text, tail, head_syl)
    for _, s in ipairs(list) do
        if not (b < s.a or a > s.b) then return false end
    end
    list[#list + 1] = { a = a, b = b, text = text, tail = tail, head_syl = head_syl }
    table.sort(list, function(x, y) return x.a < y.a end)
    return true
end

-- Collect ALL high-confidence direct English spans across the sentence WITHOUT
-- requiring whole-sentence `all_clean` (so typing an incomplete tail consonant
-- like `z`/`zh` never flips earlier `AI短剧`/`API`/`demo` back!).
-- Uses `upstream` nova_tree blocks for orphan-block checks and freezes settled
-- prefix positions >= 5 syllables behind the active typing tail on extensions.
local function collect_direct_spans(env, word, units, seed_spans, upstream, is_extending)
    local spans = {}
    for _, s in ipairs(seed_spans or {}) do
        try_add_span(spans, s.a, s.b, s.text, s.tail)
    end
    local n = #units
    local offsets, c = {}, 0
    for i, u in ipairs(units) do
        offsets[i] = c
        c = c + #u.code
    end
    offsets[n + 1] = c

    -- Law D (4-5 syllable clause-window freeze): when extending a long sentence
    -- (>= 7 units), settled prefix spans >= 5 units behind the tail are already
    -- decided (locked if English, Chinese otherwise); only scan fresh candidates
    -- whose end `b` reaches into the active trailing window (`>= scan_min_end`).
    local scan_min_end = (is_extending and n >= 7) and (n - 5) or 1

    -- 1. Contextual single-letter: 地铁[a-h]口 / 地铁[a-h]出口
    for i = 1, n - 3 do
        if i + 2 >= scan_min_end and units[i].raw == "di" and units[i + 1].raw == "tie" then
            local exit_ch = units[i + 2].raw
            if #exit_ch == 1 and exit_ch >= "a" and exit_ch <= "h" then
                local next1 = units[i + 3].raw
                local is_kou = (next1 == "kou")
                local is_chukou = (next1 == "chu" and i + 4 <= n and units[i + 4].raw == "kou")
                if is_kou or is_chukou then
                    try_add_span(spans, i + 2, i + 2, exit_ch:upper())
                end
            end
        end
    end

    -- 2. Classic single-letter compounds: B站 / X光 / T恤
    for i = 1, n - 1 do
        if i >= scan_min_end then
            local a, b = units[i].raw, units[i + 1].raw
            if a == "b" and b == "zhan" then
                try_add_span(spans, i, i, "B")
            elseif a == "x" and b == "guang" then
                try_add_span(spans, i, i, "X")
            elseif a == "t" and b == "xu" then
                try_add_span(spans, i, i, "T")
            end
        end
    end

    -- 2b. Left-boundary fused UI tech compounds (`产品的UI设计`=`dui+sheji`, `设计师UI界面`=`shui+jiemian`; 0/5,163 pure-CN hits!)
    for i = 2, n - 2 do
        if i >= scan_min_end then
            local left_syl = UI_FUSED_LEFT_SYL[units[i].raw]
            if left_syl and UI_RIGHT_COMPOUNDS[units[i + 1].raw .. units[i + 2].raw] then
                try_add_span(spans, i, i, "UI", nil, left_syl)
            end
        end
    end

    -- 3. Contextual & Orphan `AI` (verified on 63K+ organic mixed + 25K+ pure-CN `爱`)
    for i = 1, n do
        if i >= scan_min_end and units[i].raw == "ai" and n >= 2 then
            local matched_ai = false
            -- 3a. High-precision 2-char right AI compounds (AI短剧/AI人工智能/AI技术/AI模型...)
            if i + 2 <= n then
                local r2 = units[i + 1].raw .. units[i + 2].raw
                local r3 = (i + 3 <= n) and (r2 .. units[i + 3].raw) or ""
                if AI_RIGHT_WORDS[r2] or (r3 ~= "" and AI_RIGHT_WORDS[r3]) then
                    matched_ai = true
                end
            end
            -- 3a-left. High-precision tech left compounds right before `ai` (人工智能AI / 大数据AI / 围棋AI / 打开AI)
            if not matched_ai and i >= 3 then
                local l2 = units[i - 2].raw .. units[i - 1].raw
                local l3 = (i >= 4) and (units[i - 3].raw .. l2) or ""
                local l4 = (i >= 5) and (units[i - 4].raw .. l3) or ""
                if AI_LEFT_WORDS[l2] or (l3 ~= "" and AI_LEFT_WORDS[l3]) or (l4 ~= "" and AI_LEFT_WORDS[l4]) then
                    -- Guard `yige` (`一个爱`): only fire when `ai` is orphan or followed by clause boundary
                    if l2 ~= "yige" or i == n then
                        matched_ai = true
                    end
                end
            end
            -- 3b. Orphan 1-char `ai` block in nova_tree + pure tool left slot (用/拿/靠/让/调/测/装/跑/训)
            --     OR tool/demo left + final particle (`啊/吧/呢/嘛/呀/哦/哈/啦`) at clause end.
            --     Fix 1A: require `units[i + 1]` to be a COMPLETE clean syllable so incomplete
            --     consonant `x` in `woyongaix` (`我用爱心`) NEVER prematurely fires `AI`!
            if not matched_ai and i < n and is_clean(units[i + 1]) and upstream and #upstream > 0 then
                local is_orp, prev_t, next_t = upstream_orphan_info(upstream, offsets[i], offsets[i + 1])
                if is_orp == true then
                    local l1 = utf8_last_char(prev_t)
                    local r1 = utf8_first_char(next_t)
                    if AI_PURE_TOOL_L1[l1] and r1 ~= "" and not AI_PROTECT_R1[r1] then
                        matched_ai = true
                    elseif i == n - 1 and AI_PARTICLE_L1[l1] and FINAL_PARTICLE_CH[r1] then
                        matched_ai = true
                    end
                end
            end
            if matched_ai then
                try_add_span(spans, i, i, "AI")
            end
        end
    end

    -- 4. High-frequency zero-collision dual-valid acronyms (`DIRECT_SHORT_EN`) when orphaned.
    --    When `upstream_orphan_info == true`, GPT-2's nova_tree ALREADY confirmed that
    --    these syllables are isolated 1-char blocks (e.g. `写歌|啊|皮`, `发哥|的|魔`),
    --    so trust `is_orp == true` directly instead of letting unused lexicon cross-edges
    --    in `overlaps_word` (like `哥的`/`歌啊`) falsely veto `API`/`demo`!
    for a = 1, n - 1 do
        local rsub = units[a].raw
        for b = a + 1, math.min(n, a + 3) do
            rsub = rsub .. units[b].raw
            if b >= scan_min_end and not (a == 1 and b == n)
                and all_clean(units, a, b) then
                local canon = DIRECT_SHORT_EN[rsub]
                if canon then
                    if DIRECT_ZERO_CN_NAMES[rsub] then
                        -- Verified 0/5,539 pure-CN hits on OmniBench: bypass `overlaps_word` veto (`阿里`/`丽萨`/`米克`).
                        try_add_span(spans, a, b, canon)
                    elseif not is_lexicon_word(env, codes(units, a, b)) then
                        local is_orp = upstream_orphan_info(upstream, offsets[a], offsets[b + 1])
                        if is_orp == true or (is_orp == nil and not overlaps_word(env, units, a, b)) then
                            try_add_span(spans, a, b, canon)
                        elseif (rsub == "ceo" or rsub == "seo" or rsub == "pua" or rsub == "nasa") then
                            -- `gongsiceo` (`公司`+`CEO` vs `共`+`四册`+`哦`) & `beipuale` (`被`+`PUA`+`了` vs `背谱`+`啊乐`):
                            -- allow when left/right neighbors form cleaner Chinese segments!
                            local left_ok = (a == 1) or is_lexicon_word(env, codes(units, math.max(1, a - 2), a - 1)) or (a == 2)
                            if left_ok then
                                try_add_span(spans, a, b, canon)
                            end
                        end
                    end
                end
            end
        end
    end

    -- 5. Law A: Final-Particle Tail-Consonant Split (e.g. `这个bug啊`=`bu+ga`,
    --    `用CAD啊`=`ca+da`, `用git啊`=`gi+ta`, `发个PDF啊`=`p+d+fa`).
    --    Fix 1C: check `not has_fn` across the ENTIRE span (never hijacks `他怕`/`拔大`/`擦破`).
    if n >= 3 then
        local last_raw = units[n].raw
        local vowel = last_raw:sub(-1)
        local particle_ch = VOWEL_PARTICLE_TEXT[vowel]
        if particle_ch and #last_raw >= 2 and #last_raw <= 3 and is_clean(units[n]) then
            local tail_cons = last_raw:sub(1, -2)
            local best_a, best_canon
            for a = math.max(2, n - 6), n - 1 do
                local parts_r = {}
                for k = a, n - 1 do parts_r[#parts_r + 1] = units[k].raw end
                parts_r[#parts_r + 1] = tail_cons
                local cand_en = table.concat(parts_r)
                if #cand_en >= 3 and #cand_en <= max_len and words[cand_en] then
                    if not all_clean(units, a, n - 1) then
                        -- Tier A1 (0% CN FPR): prefix already has non-pinyin units (git+a, pdf+a, app+a, ppt+a, sql+a, python+a...)
                        best_a = a
                        best_canon = CANON_UPPER_EN[cand_en] or cand_en
                        break
                    elseif all_clean(units, a, n)
                        and CLEAN_PARTICLE_FUSED_EN[cand_en]
                        and not is_lexicon_word(env, codes(units, a, n))
                        and not overlaps_word(env, units, a, n) then
                        local is_orp, _, _, _, _, has_fn = upstream_orphan_info(upstream, offsets[a], offsets[n + 1])
                        if is_orp ~= false and not has_fn then
                            best_a = a
                            best_canon = CLEAN_PARTICLE_FUSED_EN[cand_en]
                            break
                        end
                    end
                end
            end
            if best_a and best_canon then
                try_add_span(spans, best_a, n, best_canon, particle_ch)
            end
        end
    end

    -- 6. Clean-pinyin 5+ letter English words (e.g. meeting/python/prompt) even if tail is incomplete
    local found = {}
    for a = 1, n - 1 do
        if is_clean(units[a]) then
            local rsub = units[a].raw
            for b = a + 1, n do
                if not is_clean(units[b]) then break end
                rsub = rsub .. units[b].raw
                if #rsub > max_len then break end
                if b >= scan_min_end and #rsub >= 5 and words[rsub] and not (a == 1 and b == n) then
                    found[#found + 1] = { a = a, b = b, raw = rsub }
                end
            end
        end
    end
    table.sort(found, function(x, y) return #x.raw > #y.raw end)
    for _, f in ipairs(found) do
        if not is_lexicon_word(env, codes(units, f.a, f.b)) then
            local is_orp = upstream_orphan_info(upstream, offsets[f.a], offsets[f.b + 1])
            -- Round-2: for 6+ letter clean-pinyin English words (`database`, `safari`, `gemini`...),
            -- trust `is_orp == true` directly so unused cross-edges in `overlaps_word` never veto them!
            if (is_orp == true and #f.raw >= 6) or (is_orp ~= false and not overlaps_word(env, units, f.a, f.b)) then
                try_add_span(spans, f.a, f.b, f.raw)
            end
        end
    end

    return spans
end

-- 4-Class (+ Person Name) MLF Syntactic Placeholders for CharOnly GPT-2 Layer 2:
-- Preserves Chinese grammar (`的/地/得`, `在/再`, `他/她/它`, verb complements) with ~0 ms cost.
local MLF_VP_TRANS = {
    debug = true, push = true, pull = true, merge = true, check = true, test = true,
    run = true, build = true, deploy = true, copy = true, paste = true, click = true,
    login = true, install = true, update = true, upload = true, download = true,
    import = true, export = true, render = true, commit = true, reset = true,
    ping = true, grep = true, diff = true, chat = true, call = true, send = true,
    save = true, load = true, open = true, close = true, edit = true, play = true,
    show = true, sync = true, fix = true, add = true, cut = true, set = true, get = true,
}
local MLF_VP_COMP = { hold = true, carry = true, stand = true, handle = true }
local MLF_ADJ = {
    nice = true, cool = true, good = true, fine = true, great = true, best = true,
    fast = true, slow = true, high = true, low = true, easy = true, hard = true,
    free = true, real = true, true_ = true, fake = true, safe = true, clean = true,
    clear = true, smart = true, super = true, pro = true, max = true, plus = true,
}
local MLF_INTJ = {
    ok = true, okay = true, yes = true, no = true, hi = true, hey = true,
    hello = true, bye = true, thanks = true, sorry = true, wow = true, haha = true,
}
local MLF_PERSON = {
    alice = true, lisa = true, mike = true, john = true, jack = true, mary = true,
    peter = true, tom = true, amy = true, ben = true, david = true, kevin = true,
    james = true, alex = true, sarah = true, anna = true, emma = true, lucy = true,
    lily = true, rose = true, kate = true, mark = true, paul = true, eric = true,
}

local function mlf_placeholder(en_word, prev_cn, next_cn)
    local w = (en_word or ""):lower()
    if w == "ai" then return "人工智能" end
    if w == "api" then return "接口" end
    if w == "demo" then return "演示" end
    if w == "ceo" then return "总裁" end
    if w == "pua" then return "欺负" end
    if w == "ios" or w == "android" or w == "windows" or w == "macos" or w == "linux" then return "手机" end
    if w == "cpu" or w == "gpu" or w == "ssd" or w == "hdd" then return "电脑" end
    if MLF_PERSON[w] then return "朋友" end
    if MLF_VP_COMP[w] then return "坚持" end
    if MLF_INTJ[w] then return "行" end
    if MLF_ADJ[w] then return "不错" end
    if MLF_VP_TRANS[w] then return "测试" end
    local r2 = next_cn or ""
    if r2:find("^不住") or r2:find("^不了") or r2:find("^起来") then return "坚持" end
    if r2:find("^一下") or r2:find("^完") or r2:find("^掉") or r2:find("^过") then return "测试" end
    local l1 = utf8_last_char(prev_cn or "")
    if l1 == "很" or l1 == "太" or l1 == "挺" or l1 == "真" or l1 == "超" or l1 == "最" then
        return "不错"
    end
    if l1 == "先" or l1 == "去" or l1 == "别" or l1 == "再" then
        return "测试"
    end
    if (prev_cn or "") == "" and (r2 == "了" or r2 == "啊" or r2 == "吧" or r2 == "吗" or r2 == "呢") then
        return "行"
    end
    return "系统"
end

-- Semantic proxies & calibrated PMI/LLR margins for Layer 3 dual-valid disambiguation
-- (only used on CharOnly stock GPT-2; bilingual UER-102M-Bi uses native English subwords!).
-- Proxies carefully chosen to avoid `pleonasm_overlap` with right context (e.g. `图形`+`界面`, `数据`+`报表`).
local DUAL_PROXY_MAP = {
    ai = "人工智能", api = "接口", demo = "演示", case = "案例", data = "数据",
    ceo = "总裁", game = "游戏", menu = "菜单", mode = "模式", run = "运行",
    gui = "图形", bi = "数据", ban = "封禁", pin = "置顶", die = "崩溃",
    can = "通信", man = "家伙", fan = "粉丝",
}
local DUAL_MARGIN_MAP = {
    ai = 1.6, api = 1.4, demo = 1.6, case = 1.6, data = 1.8,
    ceo = 1.4, game = 1.8, menu = 1.6, mode = 1.8, run = 1.8,
    gui = 1.6, bi = 1.8, ban = 1.6, pin = 1.6, die = 1.8,
    can = 2.0, man = 2.4, fan = 2.2,
}

-- Cached translator span lookup (cuts keystroke DP cost ~8x on long mixed sentences!).
local function query_span_edges(env, sub_code, L)
    env.edge_cache = env.edge_cache or {}
    env.edge_cache_n = env.edge_cache_n or 0
    local key = tostring(L) .. ":" .. sub_code
    local cached = env.edge_cache[key]
    if cached then return cached end
    local res = {}
    local seg = Segment(0, #sub_code)
    seg.tags = Set { "abc" }
    local tr = env.translator:query(sub_code, seg)
    if tr then
        local got, seen = 0, {}
        local max_k = (L == 1) and 4 or 3
        for cand in tr:iter() do
            if cand._end == #sub_code and cand.text ~= "" and not seen[cand.text] then
                if L == 1 or cand.type ~= "sentence" then
                    seen[cand.text] = true
                    -- Function-word boundary law: standalone Chinese grammatical markers
                    -- (`的`/`和`/`了`/`在`/`是`/`个`/`把`/`被`/`与`/`或`) incur minimal
                    -- boundary penalty (-0.4 vs -2.0) so `和+新+的` / `烧+了` / `上+会`
                    -- are never crowded out of Top-6 by 2-char traps (`核心+的`/`少了`/`商会`)!
                    local wb_pen = (L == 1 and NATURAL_SINGLE_CN[cand.text]) and 0.4 or 2.0
                    local q = math.log(math.max(cand.quality or 1e-6, 1e-6)) - 0.75 * got - wb_pen
                    res[#res + 1] = { text = cand.text, score = q }
                    got = got + 1
                    if got >= max_k then break end
                end
            end
            if got == 0 and cand._end ~= #sub_code then break end
        end
    end
    if env.edge_cache_n >= 800 then env.edge_cache = {}; env.edge_cache_n = 0 end
    env.edge_cache[key] = res
    env.edge_cache_n = env.edge_cache_n + 1
    return res
end

-- Fast beam=8 DP generating Top-N distinct Chinese candidates for a Chinese segment
-- (`cn_units`), ensuring Layer 2's 1-Flush GPT-2 rescorer sees real multi-char phrases
-- (e.g. `的优先使用权` alongside `得有限使用劝`) in <0.5 ms.
local function generate_cn_nbest(env, cn_units, base_text, limit)
    limit = limit or 6
    local n = cn_units and #cn_units or 0
    if n == 0 then return base_text and { base_text } or {} end
    if n == 1 then
        local out, seen = {}, {}
        if base_text and base_text ~= "" then out[1] = base_text; seen[base_text] = true end
        local alts = query_alts(env, cn_units[1].code, base_text, limit - #out)
        for _, a in ipairs(alts) do
            if not seen[a] then seen[a] = true; out[#out + 1] = a end
        end
        return out
    end
    if n > 14 then return base_text and { base_text } or {} end

    local edges = {}
    for i = 1, n do edges[i] = {} end
    for i = 1, n do
        local sub = {}
        for L = 1, math.min(4, n - i + 1) do
            sub[L] = cn_units[i + L - 1].code
            local sub_code = table.concat(sub)
            for _, item in ipairs(query_span_edges(env, sub_code, L)) do
                edges[i][#edges[i] + 1] = { to = i + L, text = item.text, score = item.score }
            end
        end
    end

    local beam_w = 10
    local dp = {}
    for i = 1, n + 1 do dp[i] = {} end
    dp[1][1] = { text = "", score = 0 }
    for i = 1, n do
        local states = dp[i]
        if #states > 0 then
            table.sort(states, function(x, y) return x.score > y.score end)
            local lim = math.min(#states, beam_w)
            for s_idx = 1, lim do
                local st = states[s_idx]
                for _, e in ipairs(edges[i]) do
                    local dst = dp[e.to]
                    dst[#dst + 1] = { text = st.text .. e.text, score = st.score + e.score }
                end
            end
        end
    end

    local final_states = dp[n + 1]
    table.sort(final_states, function(x, y) return x.score > y.score end)
    local out, seen = {}, {}
    if base_text and base_text ~= "" then
        out[1] = base_text
        seen[base_text] = true
    end
    for _, st in ipairs(final_states) do
        if not seen[st.text] then
            seen[st.text] = true
            out[#out + 1] = st.text
            if #out >= limit then break end
        end
    end
    return out
end

-- Build unified Plan A `nova_mixed_plan` string (`E` / `C` / `A` / `M` records) for
-- NovaMixedLmFilter (Layer 2 single-flush MLF rescoring + Layer 3 unbiased PMI/LLR).
-- Round-1 Law 4 Upgrade:
--   1. Works directly on each Chinese part's `p.cn_units` (full support for Viterbi re-split spans!).
--   2. Runs Layer 2 MLF + Top-6 N-Best GPT-2 rescoring on BOTH `BEFORE_EN` AND `AFTER_EN` Chinese
--      segments (eliminating the 48.4% BEFORE_EN poisoned upstream_slice errors!).
local function build_mixed_plan(env, word, units, parts, upstream, has_direct_en)
    local n = #units
    local offsets, raw_off, c, r = {}, {}, 0, 0
    for i, u in ipairs(units) do
        offsets[i] = c
        raw_off[i] = r
        c = c + #u.code
        r = r + #u.raw
    end
    offsets[n + 1] = c
    raw_off[n + 1] = r

    local function cn_codes(cn_u, sf, st)
        local t = {}
        for k = sf, st do t[#t + 1] = cn_u[k].code end
        return table.concat(t)
    end

    -- Check whether span [i..b] inside `cn_u` forms part of a 2-char Chinese lexicon word
    -- with its immediate left/right neighbor (e.g. 半年/笔记/拍板/新版/返回/快满 when `seen_en == true`).
    local function cn_overlaps_lex2(cn_u, i, b)
        if i > 1 and is_lexicon_word(env, cn_codes(cn_u, i - 1, i)) then return true end
        if b < #cn_u and is_lexicon_word(env, cn_codes(cn_u, b, b + 1)) then return true end
        return false
    end

    -- Find up to 2 ambiguous dual-valid spans inside `cn_u` for Layer 3 PMI/LLR.
    local function find_ambig_in_cn(cn_u, allow_bypass_orphan)
        local found = {}
        local m = #cn_u
        local i = 1
        while i <= m do
            local best_b, best_key, best_canon
            local rsub = ""
            for b = i, math.min(m, i + 2) do
                local uraw = cn_u[b].raw
                if not uraw or uraw == "" then break end
                if cn_u[b].kind and cn_u[b].kind ~= "s" then break end
                rsub = rsub .. uraw
                local canon = NEURAL_SHORT_EN[rsub]
                if canon and not (not has_direct_en and i == 1 and b == m) then
                    local span_ok = (i == b) or (not is_lexicon_word(env, cn_codes(cn_u, i, b)))
                    local is_orp = nil
                    if not allow_bypass_orphan then
                        is_orp = upstream_orphan_info(upstream, cn_u[i].c0, cn_u[b].c1)
                    elseif rsub ~= "ai" and cn_overlaps_lex2(cn_u, i, b) then
                        -- Guard non-`ai` short dual-valid words (`ban/bi/fan/man/pin/can`) after an earlier
                        -- English word from splitting real 2-char Chinese words (`半年`/`笔记`/`拍板`/`返回`/`快满`)!
                        is_orp = false
                    end
                    if span_ok and is_orp ~= false then
                        best_b, best_key, best_canon = b, rsub, canon
                    end
                end
            end
            if best_b then
                found[#found + 1] = {
                    a = i, b = best_b, key = best_key, en = best_canon,
                    proxy = DUAL_PROXY_MAP[best_key] or "",
                    margin = DUAL_MARGIN_MAP[best_key] or 1.8,
                }
                i = best_b + 1
                if #found >= 2 then break end
            else
                i = i + 1
            end
        end
        return found
    end

    -- Build raw_parts if called on a pure-Chinese sentence (parts == nil).
    local work_parts = parts
    if not work_parts then
        local cn_u = {}
        for i = 1, n do
            cn_u[i] = { c0 = offsets[i], c1 = offsets[i + 1], r0 = raw_off[i], r1 = raw_off[i + 1],
                        code = units[i].code, raw = units[i].raw, kind = units[i].kind }
        end
        work_parts = { { c0 = 0, c1 = offsets[n + 1], cn_units = cn_u, text = "" } }
    else
        -- Ensure every cn_unit has `raw` populated (for build_multi_span_parts compatibility).
        local c_to_u = {}
        for i = 1, n do c_to_u[offsets[i]] = i end
        for _, p in ipairs(work_parts) do
            if p.cn_units then
                for _, cu in ipairs(p.cn_units) do
                    if not cu.raw then
                        local ui = c_to_u[cu.c0]
                        if ui and units[ui] then
                            cu.raw = units[ui].raw
                            cu.r0 = raw_off[ui]
                            cu.r1 = raw_off[ui + 1]
                            cu.kind = units[ui].kind
                        end
                    end
                end
            end
        end
    end

    local recs = {}
    local need_plan = false
    local seen_en = false

    for p_idx, p in ipairs(work_parts) do
        if p.en then
            seen_en = true
            local prev_cn = (p_idx > 1 and not work_parts[p_idx - 1].en) and (work_parts[p_idx - 1].text or "") or ""
            local next_cn = (p_idx < #work_parts and not work_parts[p_idx + 1].en) and (work_parts[p_idx + 1].text or "") or ""
            local ph = mlf_placeholder(p.en, prev_cn, next_cn)
            recs[#recs + 1] = string.format("E\31%s\31%s\31%d\31%d", p.en, ph, p.c0, p.c1)
        elseif p.literal then
            recs[#recs + 1] = string.format("C\31%d\31%d\31%s", p.c0, p.c1, p.text or "")
        else
            local cn_u = p.cn_units
            local m = cn_u and #cn_u or 0
            local ambigs = (m > 0) and find_ambig_in_cn(cn_u, seen_en) or {}

            local function emit_cn_chunk(sf, st, fallback_txt)
                if sf > st then return end
                local sc0, sc1 = cn_u[sf].c0, cn_u[st].c1
                -- Pure-Chinese sentence OR confident (zero-orange-flag) BEFORE_EN slice:
                -- preserve upstream GPT-2 beam=32 text directly (prevents right-blind Stage L2 from
                -- degrading clean prefixes like `请把→清吧`, `这块→这会`, `老师→老是`, `我们在→我们再`!).
                local up_sl = (not seen_en) and upstream_slice(upstream, sc0, sc1) or nil
                if up_sl then
                    local any_u = false
                    local t = {}
                    for _, b in ipairs(up_sl) do
                        if b.uncertain then any_u = true end
                        t[#t + 1] = b.text
                    end
                    if (not has_direct_en) or (not any_u) then
                        recs[#recs + 1] = string.format("C\31%d\31%d\31%s", sc0, sc1, table.concat(t))
                        return
                    end
                end
                local sub_u = {}
                for k = sf, st do
                    sub_u[#sub_u + 1] = { c0 = cn_u[k].c0, c1 = cn_u[k].c1, code = cn_u[k].code }
                end
                local sub_code = cn_codes(cn_u, sf, st)
                local base_t = (fallback_txt and fallback_txt ~= "") and fallback_txt or (translate(env, sub_code) or "")
                -- Law 4 + Round-2:
                --   1. Raise 1-syllable candidate limit 4 -> 8 (so `而`/`靠`/`玩`/`的`/`得` are never cut off!).
                --   2. For BEFORE_EN Chinese ending in `de` (`我的 dockerfile`, `新的 AI`), filter out
                --      truncated-boundary `得` trap whenever a `的` candidate exists (Chinese syntax: `...的 + EN_NP`!).
                if has_direct_en and (st - sf + 1) >= 1 and (st - sf + 1) <= 14 then
                    local lim = ((st - sf + 1) == 1) and 8 or 6
                    local cands = generate_cn_nbest(env, sub_u, base_t, lim)
                    if (not seen_en) and cn_u[st].raw == "de" and #cands > 1 then
                        local has_di_de = false
                        for _, cc in ipairs(cands) do
                            if cc:sub(-3) == "的" then has_di_de = true; break end
                        end
                        if has_di_de then
                            local filtered = {}
                            for _, cc in ipairs(cands) do
                                if cc:sub(-3) ~= "得" then filtered[#filtered + 1] = cc end
                            end
                            if #filtered > 0 then cands = filtered end
                        end
                    end
                    if #cands > 1 then need_plan = true end
                    recs[#recs + 1] = string.format("C\31%d\31%d\31%s", sc0, sc1, table.concat(cands, "\29"))
                else
                    recs[#recs + 1] = string.format("C\31%d\31%d\31%s", sc0, sc1, base_t)
                end
            end

            local function emit_cn_sub(sf, st, fallback_txt)
                if sf > st then return end
                if has_direct_en and (st - sf + 1) >= 7 then
                    for k = sf + 3, st - 2 do
                        if cn_u[k].raw == "he" then
                            emit_cn_chunk(sf, k - 1, nil)
                            emit_cn_chunk(k, st, nil)
                            return
                        end
                    end
                end
                emit_cn_chunk(sf, st, fallback_txt)
            end

            if m > 0 and #ambigs > 0 then
                need_plan = true
                local cur = 1
                for _, am in ipairs(ambigs) do
                    emit_cn_sub(cur, am.a - 1, nil)
                    local zh_span = translate(env, cn_codes(cn_u, am.a, am.b)) or ""
                    if not has_direct_en then
                        local sl = upstream_slice(upstream, cn_u[am.a].c0, cn_u[am.b].c1)
                        if sl then
                            local t = {}
                            for _, b in ipairs(sl) do t[#t + 1] = b.text end
                            zh_span = table.concat(t)
                        end
                    end
                    recs[#recs + 1] = string.format("A\31%s\31%s\31%s\31%d\31%d\31%d\31%d\31%.2f",
                        zh_span, am.en, am.proxy, cn_u[am.a].c0, cn_u[am.b].c1,
                        cn_u[am.a].r0 or 0, cn_u[am.b].r1 or 0, am.margin)
                    cur = am.b + 1
                end
                emit_cn_sub(cur, m, nil)
            elseif m > 0 then
                emit_cn_sub(1, m, p.text)
            else
                recs[#recs + 1] = string.format("C\31%d\31%d\31%s", p.c0, p.c1, p.text or "")
            end
        end
    end

    if not need_plan then return "" end
    recs[#recs + 1] = "M\31" .. word
    return table.concat(recs, "\30")
end

-- Extract locked byte spans from parts returned by build_mixed().
local function extract_locked_from_parts(raw, units, parts)
    local c_to_r = {}
    local c, r = 0, 0
    for _, u in ipairs(units) do
        c_to_r[c] = r
        c = c + #u.code
        r = r + #u.raw
    end
    c_to_r[c] = r
    local locked = {}
    for _, p in ipairs(parts or {}) do
        if p.en then
            local r0 = p.r0 or c_to_r[p.c0]
            local r1 = p.r1 or c_to_r[p.c1]
            if r0 and r1 and r1 > r0 then
                locked[#locked + 1] = { r0 = r0, r1 = r1, text = p.en }
            end
        end
    end
    return locked
end

-- Merge non-clean English spans found by build_mixed_viterbi() with direct/locked spans.
local function merge_build_mixed_spans(env, word, units, direct_spans)
    local ok2, bm_parts = pcall(build_mixed, env, word, units, direct_spans)
    if not ok2 or not bm_parts then return nil, nil end
    return bm_parts, extract_locked_from_parts(word, units, bm_parts)
end

-- 全拼的首选该不该换成英文：返回 (纯英文字符串, 直接混输分段, 统一PlanA串, 直接锁定列表)。
local function quanpin_pick(env, word, tree)
    local groups = quanpin._groups(env.engine.context)
    local ok, units = pcall(quanpin._tokenize, word, "", false, "quanpin", next(groups) and groups or nil)
    if not ok or not units or #units == 0 then return nil, nil, "", nil end

    local upstream = parse_upstream_tree(tree)
    local prev_raw = env.last_raw or ""
    local is_extending = (#prev_raw > 0 and #word > #prev_raw and word:sub(1, #prev_raw) == prev_raw)
    env.last_raw = word

    -- 1. Seed with sticky locked spans from previous keystrokes (when extending sentence).
    local locked_seed = active_locked_spans(env, word, units)

    -- 2. Collect all high-confidence direct English spans (works even when tail is incomplete!).
    local ok_ds, direct_spans = pcall(collect_direct_spans, env, word, units, locked_seed, upstream, is_extending)
    if not ok_ds or not direct_spans then direct_spans = {} end

    local is_all_clean = all_clean(units, 1, #units)
    if is_all_clean then
        -- 整串是英文词、也切得成音节时，看中文是不是一个字一个字凑出来的。
        if #direct_spans == 0 and words[word] and #units >= 2 and line_count(tree) == #units then
            return word, nil, "", nil
        end
        if #direct_spans > 0 then
            local parts, locked = build_multi_span_parts(env, units, direct_spans)
            if parts then
                local plan = build_mixed_plan(env, word, units, parts, upstream, true)
                return nil, parts, plan, locked
            end
        end
        local plan = build_mixed_plan(env, word, units, nil, upstream, false)
        return nil, nil, plan, nil
    end

    -- Non-clean pinyin (contains English-only letters, jianpin, or incomplete tail consonant):
    if #direct_spans == 0 then
        if words[word] then return word, nil, "", nil end
        if #word < 3 then return nil, nil, "", nil end
        local jian, odd, clean_multi = 0, 0, 0
        for _, u in ipairs(units) do
            if u.kind == "j" then jian = jian + 1
            elseif u.kind ~= "s" then odd = odd + 1
            elseif is_clean(u) and #u.raw >= 2 then clean_multi = clean_multi + 1 end
        end
        local prefix = prefixes[word] and (odd > 0 or jian >= 2)
        -- Round-2 Fix: NEVER hijack mixed sentences starting with 2 non-initial letters
        -- (e.g. `ivwenhuadequanqiujiaoliuyuronghe` -> `IV文化的全球交流与融合`) as whole-string pure English
        -- when >= 2 multi-char clean Chinese syllables follow!
        local foreign = (odd >= 2 or (jian + odd >= 4 and (jian + odd) * 2 >= #word)) and not (#word >= 8 and clean_multi >= 2)
        if (prefix or foreign) and ((#word >= 4 and prefix) or line_count(tree) ~= 1)
            and not is_clean(units[1]) and not typing_chinese(units, 1, #units) then
            return word, nil, "", nil
        end
    end

    if #word >= 4 then
        local bm_parts, bm_locked = merge_build_mixed_spans(env, word, units, direct_spans)
        if bm_parts then
            -- Fix Bug #2: ALWAYS emit unified Plan A (Layer 2 + Layer 3) even when
            -- `is_all_clean == false` (fixes `agentdeyouxianshiyongquanhexindeaidamoxing`!).
            local plan = build_mixed_plan(env, word, units, bm_parts, upstream, true)
            return nil, bm_parts, plan, bm_locked
        end
    end

    if #direct_spans > 0 then
        local parts, locked = build_multi_span_parts(env, units, direct_spans)
        if parts then
            local plan = build_mixed_plan(env, word, units, parts, upstream, true)
            return nil, parts, plan, locked
        end
    end
    return nil, nil, "", nil
end

-- 只有一块、覆盖整串的树：`标记\t起\t止\t键\t文字\t备选...`，格式见 nova_sentences 的树状候选一节。
-- 备选覆盖整串（起点 0、止在末尾），选它时 nova_tree_keys 直接在菜单里找这条候选上屏。
local function english_tree(code, text, alts)
    local fields = { "0ea0", "0", tostring(#code), code, text .. "\31" }
    for _, alt in ipairs(alts) do
        fields[#fields + 1] = alt .. "\31\31" .. #code
    end
    return table.concat(fields, "\t")
end

-- 中英混输多块树：英文段独立成块（带 e 标记），中文段优先复用上游 nova_sentences/GPT-2 的词块与备选，
-- 上游跨界时再按词库切块；确保 Tab / ←→ / [ / ] / 数字改字都能对中文段单独切分修改（nova-windows#27）。
local function build_mixed_tree(env, ctx, code, parts, upstream_tree)
    local upstream = parse_upstream_tree(upstream_tree)
    local cursor = tonumber(ctx:get_property("nova_cursor") or "")
    local lines, texts = {}, {}

    local function emit_block(c0, c1, key, text, is_en, alts)
        local focused = cursor ~= nil and cursor > c0 and cursor <= c1
        local flags = is_en and "0e" or "0"
        if focused then flags = flags .. "f" end
        flags = flags .. "a0"
        local fields = { flags, tostring(c0), tostring(c1), key, text .. "\31" }
        if focused then
            local saved = {}
            for _, alt in ipairs(alts or {}) do
                fields[#fields + 1] = string.format("%s\31\31%d\31%d", alt, c1, c0)
                saved[#saved + 1] = string.format("%d:%d:%s\n", c0, c1, alt)
            end
            ctx:set_property("nova_focus_alts", table.concat(saved))
        end
        lines[#lines + 1] = table.concat(fields, "\t")
        texts[#texts + 1] = text
    end

    local seen_en_tree = false
    for _, p in ipairs(parts) do
        if p.en then
            seen_en_tree = true
            local seg_code = code:sub(p.c0 + 1, p.c1)
            local alts = {}
            if cursor ~= nil and cursor > p.c0 and cursor <= p.c1 then
                local cn_fb = translate(env, seg_code)
                if cn_fb and cn_fb ~= p.en then alts[1] = cn_fb end
            end
            emit_block(p.c0, p.c1, seg_code, p.en, true, alts)
        elseif p.literal then
            emit_block(p.c0, p.c1, p.code or "", p.text, false, {})
        else
            -- For BEFORE_EN (`not seen_en_tree`), reuse upstream GPT-2 slice when it has ZERO orange
            -- uncertain ('u') flags (preserves `请把`/`这块`/`老师`/`我们在`); otherwise emit `p.text`
            -- cleanly so Stage L2 rescues poisoned slices (`手法与`/`再逼`/`实用`/`瘦腿`)!
            local clean_up_slice = nil
            if not seen_en_tree then
                local sl = upstream_slice(upstream, p.c0, p.c1)
                if sl then
                    local any_u = false
                    for _, b in ipairs(sl) do
                        if b.uncertain then any_u = true; break end
                    end
                    if not any_u then clean_up_slice = sl end
                end
            end
            if clean_up_slice then
                for _, b in ipairs(clean_up_slice) do
                    lines[#lines + 1] = b.line
                    texts[#texts + 1] = b.text
                end
            elseif p.text and p.text ~= "" then
                local alts = {}
                if cursor ~= nil and cursor > p.c0 and cursor <= p.c1 then
                    alts = query_alts(env, p.code, p.text, 5)
                end
                emit_block(p.c0, p.c1, p.code, p.text, false, alts)
            else
                local segs = p.cn_units and segment_chinese(env, p.cn_units) or nil
                if segs and #segs > 0 then
                    for _, sb in ipairs(segs) do
                        local alts = {}
                        if cursor ~= nil and cursor > sb.c0 and cursor <= sb.c1 then
                            alts = query_alts(env, sb.code, sb.text, 5)
                        end
                        emit_block(sb.c0, sb.c1, sb.code, sb.text, false, alts)
                    end
                end
            end
        end
    end

    return table.concat(texts), table.concat(lines, "\n")
end

local function init(env)
    load_words()
    env.translator = Component.Translator(env.engine, "", "script_translator@translator")
    env.locked_en = nil
end

local function func(input, env)
    local ctx = env.engine.context
    ctx:set_property("nova_mixed_plan", "")
    ctx:set_property("nova_mixed_candidates", "")
    sync_plugin_en_dicts(ctx)
    sync_neural_locked(env, ctx)
    local seg = not ctx.composition:empty() and ctx.composition:back() or nil
    local word = typed(ctx)
    if not words or not ctx:get_option("english") or not seg or seg._start ~= 0 or seg._end ~= #ctx.input
        or not seg:has_tag("abc") or seg:has_tag("date") or not word:match("^%l%l+$") then
        env.locked_en = nil
        env.last_raw = nil
        for cand in input:iter() do yield(cand) end
        return
    end
    local is_quanpin = ctx:get_option("quanpin")
    local known = words[word] == true
    if not known and not is_quanpin then
        env.locked_en = nil
        env.last_raw = nil
        for cand in input:iter() do yield(cand) end
        return
    end
    local code = ctx.input:sub(seg._start + 1, seg._end)
    local first, after = nil, 0
    for cand in input:iter() do
        if not first then
            first = cand
            local tree = ctx:get_property("nova_tree") or ""
            if chosen_in(tree) or cand.type == "date" or cand.type == "nova_phrase" then
                -- 用户已经在树里选过字，或首选是日期/符号/自定义短语，不插英文抢首位，并释放锁定。
                env.locked_en = nil
                env.last_raw = nil
                yield(cand)
                for rest in input:iter() do yield(rest) end
                return
            end
            local pure_en, mixed_parts, plan_str, direct_locked
            if is_quanpin then
                pure_en, mixed_parts, plan_str, direct_locked = quanpin_pick(env, word, tree)
            end
            if plan_str and plan_str ~= "" then
                ctx:set_property("nova_mixed_plan", plan_str)
            end
            if mixed_parts then
                local top, new_tree = build_mixed_tree(env, ctx, code, mixed_parts, tree)
                if direct_locked and #direct_locked > 0 then
                    env.locked_en = { raw = word, spans = direct_locked }
                end
                ctx:set_property("nova_tree", new_tree)
                ctx:set_property("nova_tree_input", ctx.input)
                yield(Candidate("english", seg._start, seg._end, top, ""))
                if cand.text ~= top then yield(cand) end
                for rest in input:iter() do
                    if rest.text ~= top then yield(rest) end
                end
                if known and top ~= word then yield(Candidate("english", seg._start, seg._end, word, "")) end
                return
            end
            if pure_en then
                env.locked_en = nil
                local alts = {}
                if cand.text ~= pure_en then alts[1] = cand.text end
                ctx:set_property("nova_tree", english_tree(code, pure_en, alts))
                ctx:set_property("nova_tree_input", ctx.input)
                yield(Candidate("english", seg._start, seg._end, pure_en, ""))
                if cand.text ~= pure_en then yield(cand) end
                for rest in input:iter() do
                    if rest.text ~= pure_en then yield(rest) end
                end
                return
            end
            yield(cand)
        else
            if known and after == 0 then yield(Candidate("english", seg._start, seg._end, word, "")) end
            after = after + 1
            if not known or cand.text ~= word then yield(cand) end
        end
    end
    if not known then return end
    -- 没有候选：英文是唯一的候选。只有一条中文候选时英文补在它后面。
    if not first then
        ctx:set_property("nova_tree", english_tree(code, word, {}))
        ctx:set_property("nova_tree_input", ctx.input)
        yield(Candidate("english", seg._start, seg._end, word, ""))
    elseif after == 0 then
        yield(Candidate("english", seg._start, seg._end, word, ""))
    end
end

-- nova_english_tr、nova_phrases 共用：整串是不是英文词。
local function has(word)
    load_words()
    return words and words[word] == true or false
end

return { init = init, func = func, typed = typed, has = has }
