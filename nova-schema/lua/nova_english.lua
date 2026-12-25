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
--   4. 切得成音节、但首选在一个英文词的位置上是拼凑的（今天的 么 额 听 取消了）：首选不动，带英文的写法排第 2。
--   第 2、3 条里只是英文词前缀的那段，如果是完整音节加一个没打完的音节（beij、laidaolepar 的 par），
--   当作还在打中文，不然首选会来回跳。整个英文词（bank、paris）照样出：
--   词库里约 7% 的词（bank、basic、again）就是这个样子，挡掉就打不出来了。代价是打 laidao 的路上
--   打到 laid 时首选会先变成英文。
--      句末那段只是词头（hoo 是 hood 的开头）、又正好能纠成一个常用音节（hao）时，中文排第 1，带英文的写法排第 2
--      （henhoo 出「很好」、「很hoo」）；接着打成整个英文词，英文照旧排第 1。
--   4. 整串是英文词、也切得成音节（make、you）：中文照旧当首选，英文排第 2 位。
--      例外：中文首选里没有一个多字词、全是单字凑的（meeting 是「么额挺」、time 是「提么」），英文当首选。
-- 双拼（自然码、小鹤、微软、搜狗及双拼插件）：
--   1. 整串命中英文词库、且按当前双拼表切不成完整合法双拼（奇数长度或含非法双拼对，如小鹤下的
--      hello / python / docker / github / ok / go）：英文直接当首选，中文留作备选 1。
--      例外：若启用了双拼简拼混输且末尾单键正作为简拼声母参与整句（nova_qp_tail == ctx.input），不抢首位，改挂树备选。
--   2. 整串命中英文词库、且本身也是合法双拼（如 make / time / demo）：中文照旧当首选，
--      英文经 nova_tree_alts 挂进树状面板备选列（无需翻页即可选），同时在普通候选列表排第 2 位。
--
-- 首选是英文时，整串显示成一个块，空格上屏；中文首选留作这一块的备选（数字键选）。
-- 只管从头开始的整串：输入里有用户选过的块时不出英文。大写开头的输入由 recognizer 整串留成英文，走不到这里。
--   句子里夹英文词（woysgithub → 我用github）：只在按两键切到某一对不成音节时才认，见 shuangpin_mixed；
--   切得通的首选照旧中文，带英文的写法排第 2（vegenature：这个拿土热、这个nature），见 doubtful_english。
-- 上屏的是用户打的字母，不按词库改大小写。
-- 开关 english（设置里的「中英混输」），默认开。

local quanpin = require("nova_quanpin")
local tree_alts = require("nova_tree_alts")

-- 用户目录里的同名文件优先。en_custom.dict.yaml 不随安装包带，用户自己加词用。
local DICTS = { "en_dicts/en.dict.yaml", "en_dicts/en_ext.dict.yaml", "en_dicts/en_custom.dict.yaml" }

-- 两个字母的只认这些：词库里其余两字母词（my、do、by）大多也是常用的简拼。
local SHORT = {
    ok = true, ai = true, ui = true, ux = true, os = true, io = true, db = true, js = true, ts = true,
    py = true, go = true, ci = true, cd = true, pr = true, mr = true, id = true, ip = true, vm = true,
    ml = true, dl = true, cv = true, qa = true, vs = true, ws = true, uv = true, tv = true, pc = true,
}

local base_words, base_prefixes
local words     -- 小写词 -> true；一个词库都读不到时是 false
local prefixes  -- 三个字母以上的词的前缀（两个字母起）
local max_len = 0
local en_plugin_stamp = nil

local function add_word(w, dst_words, dst_prefixes)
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
    words, prefixes = {}, {}
    for k, v in pairs(base_words) do words[k] = v end
    for k, v in pairs(base_prefixes) do prefixes[k] = v end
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
                                add_word(w:lower(), words, prefixes)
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
    words, prefixes = {}, {}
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
        base_words, base_prefixes = {}, {}
        for k, v in pairs(words) do base_words[k] = v end
        for k, v in pairs(prefixes) do base_prefixes[k] = v end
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
local function parse_upstream_tree(tree)
    local blocks = {}
    for line in (tree or ""):gmatch("[^\n]+") do
        local fields = {}
        for value in line:gmatch("[^\t]+") do fields[#fields + 1] = value end
        local from, to = tonumber(fields[2]), tonumber(fields[3])
        if from and to and fields[5] then
            local text = fields[5]:match("^([^\31]*)") or ""
            blocks[#blocks + 1] = { from = from, to = to, text = text, line = line }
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
    -- 双拼：词库里的整词要和整段翻译对得上（好 我们 不切成 豪沃 门）；字数对不上音节数时不比。全拼照旧。
    local all = {}
    for k = 1, n do all[k] = cn_units[k].code end
    local whole = not env.engine.context:get_option("quanpin") and translate(env, table.concat(all)) or nil
    if whole and utf8.len(whole) ~= n then whole = nil end
    local function same(from, to, text)
        if not whole then return true end
        return whole:sub(utf8.offset(whole, from), utf8.offset(whole, to + 1) - 1) == text
    end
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
                        if j == i and whole then
                            best_j, best_text = j, whole:sub(utf8.offset(whole, i), utf8.offset(whole, i + 1) - 1)
                        elseif j == i or (cand.type ~= "sentence" and same(i, j, cand.text)) then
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
            local text = translate(env, sub_code) or (cn_units[i].tail and sub_code)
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

-- 同上，用户选过的字照留，其余的在它们之间各自切。
local function segment_pinned(env, cn_units, pins)
    local blocks, run, i = {}, {}, 1
    local function flush()
        if #run == 0 then return true end
        local segs = segment_chinese(env, run)
        if not segs then return false end
        for _, b in ipairs(segs) do blocks[#blocks + 1] = b end
        run = {}
        return true
    end
    while i <= #cn_units do
        local hit, last
        for _, pin in ipairs(pins) do
            if pin.from == cn_units[i].c0 then
                for j = i, #cn_units do
                    if cn_units[j].c1 == pin.to then hit, last = pin, j end
                end
            end
        end
        if hit then
            if not flush() then return nil end
            local sub = {}
            for k = i, last do sub[#sub + 1] = cn_units[k].code end
            blocks[#blocks + 1] = { c0 = hit.from, c1 = hit.to, code = table.concat(sub), text = hit.text, chosen = true }
            i = last + 1
        else
            run[#run + 1] = cn_units[i]
            i = i + 1
        end
    end
    if not flush() then return nil end
    return blocks
end

-- 打错一个键、能纠成常用音节的单元（hoo → hao）。音节在语料里的占比不到千分之一的不算常用。
local COMMON_SYLLABLE = math.log(0.001)
local function common_fix(u)
    if u.kind ~= "s" or not u.syl then return false end
    local freq = quanpin._load().lu[u.syl]
    return freq ~= nil and freq >= COMMON_SYLLABLE
end

-- 中文夹英文：从左到右，每个位置找最长的、切不成音节的英文词（最后一段可以是英文词的前缀），
-- 找不到就把这个单元算作中文。中文和英文都有时返回分段列表，否则返回 nil。
-- prefer_fix：句末只是词头、又能纠成常用音节的那个单元算中文；state.demoted 记下有没有这样的单元。
local function build_mixed(env, raw, units, prefer_fix, state)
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
                if not hit and to == #units and len >= 3 and prefixes[sub] and not typing_chinese(units, from, to) then
                    hit = true
                    if prefer_fix and from == to and from > 1 and common_fix(units[from]) then
                        hit, state.demoted = false, true
                    end
                end
                if hit and not all_clean(units, from, to) then return to, sub end
            end
        end
    end

    -- 单元 i 是完整音节，它的前半段也是一个完整音节，剩下的字母连着后面的单元是英文词（至少 4 个字母）。
    -- 返回最长的：前半段的自然码、英文词、英文词止的单元。
    local function split_match(i)
        local u, best = units[i], nil
        for k = 1, #u.raw - 1 do
            local okp, pre = pcall(quanpin._tokenize, u.raw:sub(1, k), "", false, "quanpin")
            if okp and pre and #pre == 1 and is_clean(pre[1]) then
                local r0 = spans[i].r0 + k
                for to = #units, i + 1, -1 do
                    local len = spans[to].r1 - r0
                    if len >= 4 and len <= max_len and (not best or len > #best.word) then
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

local function parts_text(parts)
    local t = {}
    for _, p in ipairs(parts) do t[#t + 1] = p.en or p.text end
    return table.concat(t)
end

local doubtful_english, quanpin_bounds

-- 全拼的首选该不该换成英文：返回 (纯英文字符串, nil) 或 (nil, 中英混输分段列表)。
-- 第三个返回值：排第 2 位的带英文的写法（句末的词头让给了纠错）。
local function quanpin_pick(env, word, tree)
    local groups = quanpin._groups(env.engine.context)
    local ok, units = pcall(quanpin._tokenize, word, "", false, "quanpin", next(groups) and groups or nil)
    if not ok or not units or #units == 0 then return nil, nil end
    if all_clean(units, 1, #units) then
        -- 整串是英文词、也切得成音节时，看中文是不是一个字一个字凑出来的：树里每块是一个词，
        -- 块数等于音节数就是没有一个多字词（meeting 是「么 额 挺」、time 是「提 么」）。
        -- 马克、那么、我们是一块，照旧中文。
        if words[word] and #units >= 2 and line_count(tree) == #units then return word, nil end
        local okr, parts = pcall(lexicon_run, env, units)
        if okr and parts then return nil, parts end
        if words[word] then return nil, nil end
        local okd, text = pcall(doubtful_english, word, quanpin_bounds(units), tree, false)
        return nil, nil, okd and text and { whole = text } or nil
    end
    if words[word] then return word, nil end
    if #word < 3 then return nil, nil end
    local jian, odd = 0, 0
    for _, u in ipairs(units) do
        if u.kind == "j" then jian = jian + 1
        elseif u.kind ~= "s" then odd = odd + 1 end
    end
    -- 还在打一个英文词。只有一个中文词（zgr 是「中国人」）时，三个字母的不换，免得抢了简拼。
    local prefix = prefixes[word] and (odd > 0 or jian >= 2)
    local foreign = odd >= 2 or (jian + odd >= 4 and (jian + odd) * 2 >= #word)
    if (prefix or foreign) and ((#word >= 4 and prefix) or line_count(tree) ~= 1)
        and not is_clean(units[1]) and not typing_chinese(units, 1, #units) then
        return word, nil
    end
    if #word >= 4 then
        local state = {}
        local ok2, parts = pcall(build_mixed, env, word, units, true, state)
        local second
        if ok2 and state.demoted then
            local ok3, english_parts = pcall(build_mixed, env, word, units)
            if ok3 and english_parts and english_parts[#english_parts].en then
                second = { text = parts_text(english_parts), raw = units[#units].raw, count = #units }
            end
        end
        if ok2 and (parts or second) then return nil, parts, second end
    end
    return nil, nil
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
local function build_mixed_tree(env, ctx, code, parts, upstream_tree, pins)
    local upstream = parse_upstream_tree(upstream_tree)
    local cursor = tonumber(ctx:get_property("nova_cursor") or "")
    local lines, texts = {}, {}

    local function emit_block(c0, c1, key, text, is_en, alts, chosen)
        local focused = cursor ~= nil and cursor > c0 and cursor <= c1
        local flags = is_en and "0e" or chosen and "1" or "0"
        if focused then flags = flags .. "f" end
        flags = flags .. "a0"
        local fields = { flags, tostring(c0), tostring(c1), key, text .. "\31" }
        if focused then
            local saved = {}
            for _, alt in ipairs(alts or {}) do
                local alt_text, alt_to = alt, c1
                if type(alt) == "table" then alt_text, alt_to = alt.text, alt.to end
                fields[#fields + 1] = string.format("%s\31\31%d\31%d", alt_text, alt_to, c0)
                saved[#saved + 1] = string.format("%d:%d:%s\n", c0, alt_to, alt_text)
            end
            ctx:set_property("nova_focus_alts", table.concat(saved))
        end
        lines[#lines + 1] = table.concat(fields, "\t")
        texts[#texts + 1] = text
    end

    for _, p in ipairs(parts) do
        if p.en then
            local seg_code = code:sub(p.c0 + 1, p.c1)
            local alts = {}
            if cursor ~= nil and cursor > p.c0 and cursor <= p.c1 then
                local cn_fb = translate(env, seg_code)
                if cn_fb and cn_fb ~= p.en then alts[1] = cn_fb end
            end
            emit_block(p.c0, p.c1, seg_code, p.en, true, alts)
        else
            local slice = p.code == code:sub(p.c0 + 1, p.c1) and upstream_slice(upstream, p.c0, p.c1)
            if slice then
                for _, b in ipairs(slice) do
                    lines[#lines + 1] = b.line
                    texts[#texts + 1] = b.text
                end
            else
                local segs = p.cn_units and segment_pinned(env, p.cn_units, pins or {}) or nil
                if segs and #segs > 0 then
                    for _, sb in ipairs(segs) do
                        local alts = {}
                        if cursor ~= nil and cursor > sb.c0 and cursor <= sb.c1 then
                            alts = query_alts(env, sb.code, sb.text, 5)
                            -- 词块的整词备选常常不够，补上块里第一个字的同音字。
                            if #sb.code > 2 and sb.code:match("^%l+$") then
                                local first = sb.text:sub(1, (utf8.offset(sb.text, 2) or 1) - 1)
                                for _, text in ipairs(query_alts(env, sb.code:sub(1, 2), first, 5)) do
                                    alts[#alts + 1] = { text = text, to = sb.c0 + 2 }
                                end
                            end
                        end
                        emit_block(sb.c0, sb.c1, sb.code, sb.text, false, alts, sb.chosen)
                    end
                else
                    local alts = {}
                    if cursor ~= nil and cursor > p.c0 and cursor <= p.c1 then
                        alts = query_alts(env, p.code, p.text, 5)
                    end
                    emit_block(p.c0, p.c1, p.code, p.text, false, alts)
                end
            end
        end
    end

    return table.concat(texts), table.concat(lines, "\n")
end

-- 双拼下的英文路由：返回 (pure_en, attach_alt)。
-- 非法双拼（奇数长度或含非法双拼对）的英文词直接置顶；合法双拼的英文词不抢首位，挂进树备选。
local function shuangpin_pick(ctx, word)
    if not words[word] then return nil, false end
    local lid = quanpin.active_layout and quanpin.active_layout(ctx) or "zrm"
    local valid_sp = quanpin.sp_pair_to_zrm and quanpin.sp_pair_to_zrm(word, lid) ~= nil
    if not valid_sp then
        local tail_prop = ctx:get_property("nova_qp_tail") or ""
        if tail_prop ~= "" and tail_prop == ctx.input then
            return nil, true
        end
        return word, false
    end
    return nil, true
end

-- 双拼句子里夹的英文词（小鹤 woysgithub → 我用github、vegeapihfhk → 这个api很好）。
-- 只在按两键对齐切到某一对不成音节、又正好能用英文词跨过这一对、后面还能照双拼切通时才认；
-- 能切成完整双拼的（末尾可以剩一个键）一律不动，所以中文照常打时每一步都不会走到这里。
-- 英文词后面的配对从英文词末尾重新算（api 三个字母，后面错开一位），中文段的自然码按重新配对的键另转。
-- 三个字母的只认常用的：打错键时碰巧撞上的几乎全是三个字母的词（adm、gbc、dee）。用户自己的英文词库插件里的也认。
local THREE = {}
for w in ([[api app bug git css xml sql csv sdk url gpu cpu pdf ppt aws ios mac vip usb wps ssh dns vpn npm pip bot
    ceo cto kpi okr seo vue web tag key map log dev pro max air ipo gdp nba gpt llm rag mcp png jpg gif svg
    zip exe txt ram rom ssd led lcd diy ktv atm faq rss sim nfc gps hdr iot crm erp]]):gmatch("%l+") do THREE[w] = true end
local function sentence_word(w)
    if not words[w] or #w < 3 then return false end
    return #w > 3 or THREE[w] == true or (base_words ~= nil and not base_words[w])
end

local function sp_units(raw, lid, from, to)
    local units, i = {}, from
    while i < to do
        local pair = raw:sub(i + 1, math.min(i + 2, to))
        local z = #pair == 2 and quanpin.sp_pair_to_zrm(pair, lid) or nil
        if #pair == 2 and not z then return nil, i end
        units[#units + 1] = { c0 = i, c1 = i + #pair, code = z or pair, tail = #pair == 1 }
        i = i + 2
    end
    return units
end

-- from 起的切法：{ cost, segs }。cost 先比英文词个数，再比英文总长（长的好），末尾剩单键的抵两个字母（api+sh 好过 apis+h）。
-- 两个英文词之间要隔着中文。
local function sp_split(raw, lid, from, memo)
    if memo[from] ~= nil then return memo[from] or nil end
    memo[from] = false
    local n = #raw
    local units, bad = sp_units(raw, lid, from, n)
    if units then
        memo[from] = { cost = (#units > 0 and units[#units].tail) and 2 or 0, segs = { { units = units } } }
        return memo[from]
    end
    local best
    for s = from, bad, 2 do
        for e = math.min(n, s + max_len), math.max(bad + 1, s + 3), -1 do
            local w = raw:sub(s + 1, e)
            if (s > from or from == 0) and sentence_word(w) then
                local rest = sp_split(raw, lid, e, memo)
                local cost = rest and rest.cost + 10000 - (e - s)
                if rest and (not best or cost < best.cost) then
                    local segs = { { units = sp_units(raw, lid, from, s) }, { en = w, c0 = s, c1 = e } }
                    for _, seg in ipairs(rest.segs) do segs[#segs + 1] = seg end
                    best = { cost = cost, segs = segs }
                end
            end
        end
    end
    memo[from] = best or false
    return best
end

local function shuangpin_mixed(env, raw, code, lid)
    if #raw < 5 or #raw ~= #code or not quanpin.sp_pair_to_zrm then return nil end
    local units, bad = sp_units(raw, lid, 0, #raw)
    if units then return nil end
    -- 末尾还在打一个更长的英文词（docke 不拆成 doc + 可）。
    for s = 0, bad, 2 do
        if #raw - s >= 4 and prefixes[raw:sub(s + 1)] and not words[raw:sub(s + 1)] then return nil end
    end
    local split = sp_split(raw, lid, 0, {})
    if not split then return nil end
    -- 整串一个英文词加一个键（qwert + y）：多半是词库里没有的词，不拆。
    if #split.segs == 3 and #split.segs[1].units == 0 and #split.segs[3].units == 1 and split.segs[3].units[1].tail then
        return nil
    end
    local parts = {}
    for _, seg in ipairs(split.segs) do
        if seg.en then
            parts[#parts + 1] = seg
        elseif #seg.units > 0 then
            local list, sub = seg.units, {}
            for _, u in ipairs(list) do sub[#sub + 1] = u.code end
            local p = { c0 = list[1].c0, c1 = list[#list].c1, code = table.concat(sub), cn_units = list }
            p.text = translate(env, p.code)
            if not p.text then
                -- 末尾剩的单键查不出字时原样留着。
                if not list[#list].tail then return nil end
                p.text = p.code
            end
            parts[#parts + 1] = p
        end
    end
    return parts
end

-- 首选是中文、但中间有一段字母正好是英文词，而且首选里正好有词块从那里起、到那里止（么 额 听 是 meeting，客户 满意 里的 human 不是）：
-- 返回把那一段换成英文的写法，排第 2 位；首选不动。一段都没有时返回 nil。取最长的一个。
-- 只占一块的多半真是中文词（错的 / code、河南 / henan），4 个字母的不给；one_block 为真时 5 个字母起可以只占一块。
-- 三个字母的只在末尾认，还要有一个单字块。
-- bounds：每个音节在 raw 里的起止和在编码里的起止。词要从音节边上起，到音节边上止（双拼末尾的单键也算）。
function doubtful_english(raw, bounds, tree, one_block)
    local blocks = parse_upstream_tree(tree)
    local at = {}
    for i, b in ipairs(blocks) do at[b.from] = i end
    local best
    for a = 1, #bounds do
        for b = a + 1, #bounds do
            local len = bounds[b].r1 - bounds[a].r0
            if len > max_len then break end
            local w = raw:sub(bounds[a].r0 + 1, bounds[b].r1)
            if sentence_word(w) and (len > 3 or b == #bounds) and not (a == 1 and b == #bounds)
                and (not best or len > #best.en) then
                -- 末尾的单键不在树里（还没有字）。
                local c0, c1 = bounds[a].c0, bounds[bounds[b].tail and b - 1 or b].c1
                local i, single = at[c0], false
                local count = 0
                while i and blocks[i] and blocks[i].to <= c1 do
                    count = count + 1
                    single = single or utf8.len(blocks[i].text) == 1
                    if blocks[i].to == c1 then
                        if count > 1 or (one_block and len > 4) or (len == 3 and single) then
                            best = { en = w, c0 = c0, c1 = c1 }
                            -- 我们 的 不 更可能是「我们的bug」，不是「我们debug」。
                            local head = blocks[at[c0]]
                            if count > 1 and head.text == "的" and head.to == bounds[a].c1
                                and sentence_word(w:sub(3)) then
                                best = { en = w, c0 = head.to, c1 = c1, shown = w:sub(3) }
                            end
                        end
                        break
                    end
                    i = i + 1
                end
            end
        end
    end
    if not best then return nil end
    local out, placed = {}, false
    for _, block in ipairs(blocks) do
        if block.from >= best.c0 and block.to <= best.c1 then
            if not placed then out[#out + 1], placed = best.shown or best.en, true end
        else
            out[#out + 1] = block.text
        end
    end
    return table.concat(out)
end

function quanpin_bounds(units)
    local out, r, c = {}, 0, 0
    for i, u in ipairs(units) do
        out[i] = { r0 = r, r1 = r + #u.raw, c0 = c, c1 = c + #u.code }
        r, c = r + #u.raw, c + #u.code
    end
    return out
end

local function shuangpin_bounds(raw, lid)
    local units = sp_units(raw, lid, 0, #raw)
    if not units then return nil end
    for _, u in ipairs(units) do u.r0, u.r1 = u.c0, u.c1 end
    return units
end

-- 用户在树里选过的字（nova_pins 的 h 段，编码和现在的输入对得上的）。
local function user_pins(ctx, code)
    local pins = {}
    for from_s, to_s, key, text in (ctx:get_property("nova_pins") or ""):gmatch("(%d+):(%d+):([^:\n]*):h:([^\n]*)") do
        local from, to = tonumber(from_s), tonumber(to_s)
        if code:sub(from + 1, to) == key then pins[#pins + 1] = { from = from, to = to, text = text } end
    end
    return pins
end

-- 选过的字和分出的英文段合得上：每一段要么就是那个英文词，要么整个落在一段中文里。
-- 合不上（用户把英文那几个键选成了中文）时英文让开。
local function pins_fit(pins, parts)
    for _, pin in ipairs(pins) do
        local fit = false
        for _, p in ipairs(parts) do
            if pin.from >= p.c0 and pin.to <= p.c1 then
                fit = not p.en or (pin.from == p.c0 and pin.to == p.c1 and pin.text == p.en)
            end
        end
        if not fit then return false end
    end
    return true
end

-- 带英文的写法：前面的字和首选一样，只把最后一个字换成打的字母（按词库另拼一遍，前面的字会和首选不同）。
-- 首选不是一个音节一个字（中间还夹着英文词）时，用按词库拼的。
local function second_text(second, top)
    if utf8.len(top) ~= second.count then return second.text end
    return top:sub(1, utf8.offset(top, -1) - 1) .. second.raw
end

-- 把带英文的写法挂成整串的第一个备选；树不能挂时原样返回。
local function with_second(tree, len, text)
    local ok, new_tree = pcall(tree_alts.inject_whole, tree, len, { text }, { mount = "overview", position = "head" })
    if not ok then log.error("nova_english: " .. tostring(new_tree)) end
    return ok and new_tree or tree
end

local function init(env)
    load_words()
    env.translator = Component.Translator(env.engine, "", "script_translator@translator")
end

local function func(input, env)
    local ctx = env.engine.context
    sync_plugin_en_dicts(ctx)
    local seg = not ctx.composition:empty() and ctx.composition:back() or nil
    local word = typed(ctx)
    if not words or not ctx:get_option("english") or not seg or seg._start ~= 0 or seg._end ~= #ctx.input
        or not seg:has_tag("abc") or seg:has_tag("date") or not word:match("^%l%l+$") then
        for cand in input:iter() do yield(cand) end
        return
    end
    local is_quanpin = ctx:get_option("quanpin")
    local known = words[word] == true
    local code = ctx.input:sub(seg._start + 1, seg._end)
    local first, after = nil, 0
    for cand in input:iter() do
        if not first then
            first = cand
            local tree = ctx:get_property("nova_tree") or ""
            local chosen = chosen_in(tree)
            if cand.type == "date" or cand.type == "nova_phrase" then
                -- 首选是日期/符号/自定义短语，不插英文抢首位。
                yield(cand)
                for rest in input:iter() do yield(rest) end
                return
            end
            local pure_en, mixed_parts, attach_alt, second
            if is_quanpin then
                pure_en, mixed_parts, second = quanpin_pick(env, word, tree)
            else
                pure_en, attach_alt = shuangpin_pick(ctx, word)
                if not known then
                    local lid = quanpin.active_layout and quanpin.active_layout(ctx) or "zrm"
                    local ok, parts = pcall(shuangpin_mixed, env, word, code, lid)
                    if not ok then log.error("nova_english: " .. tostring(parts)) end
                    mixed_parts = ok and parts or nil
                    local bounds = not mixed_parts and #word == #code and shuangpin_bounds(word, lid)
                    local text = bounds and doubtful_english(word, bounds, tree, true)
                    if text then second = { whole = text } end
                end
            end
            local pins
            -- 用户在树里选过字：只留和选过的字合得上的英文段，不再另给写法。英文词后面错开一位的中文，
            -- 上游对不上选过的字、树里不标，所以看选词记录。
            if mixed_parts then
                pins = user_pins(ctx, code)
                if #pins == 0 or not pins_fit(pins, mixed_parts) then pins = nil end
            end
            if chosen and not pins then
                yield(cand)
                for rest in input:iter() do yield(rest) end
                return
            end
            if pins then second = nil end
            if second and second.whole then second = second.whole
            elseif second and not mixed_parts then second = second_text(second, cand.text)
            elseif second then second = second.text end
            if mixed_parts then
                local top, new_tree = build_mixed_tree(env, ctx, code, mixed_parts, tree, pins)
                if second then new_tree = with_second(new_tree, #code, second) end
                ctx:set_property("nova_tree", new_tree)
                ctx:set_property("nova_tree_input", ctx.input)
                yield(Candidate("english", seg._start, seg._end, top, ""))
                if second then yield(Candidate("english", seg._start, seg._end, second, "")) end
                if cand.text ~= top and cand.text ~= second then yield(cand) end
                for rest in input:iter() do
                    if rest.text ~= top and rest.text ~= second then yield(rest) end
                end
                if known and top ~= word then yield(Candidate("english", seg._start, seg._end, word, "")) end
                return
            end
            if pure_en then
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
            if second and second ~= cand.text then
                ctx:set_property("nova_tree", with_second(tree, #code, second))
                yield(cand)
                yield(Candidate("english", seg._start, seg._end, second, ""))
                for rest in input:iter() do
                    if rest.text ~= second then yield(rest) end
                end
                return
            end
            if attach_alt then
                local ok, new_tree = pcall(tree_alts.inject_whole, tree, #code, { word }, {
                    mount = "overview",
                    position = "tail",
                })
                if ok and new_tree then
                    ctx:set_property("nova_tree", new_tree)
                elseif not ok then
                    log.error("nova_english: " .. tostring(new_tree))
                end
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
