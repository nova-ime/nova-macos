-- nova_pairs_filter -- 把学到的词（nova_learned）和单字组词（nova_pairs）学到的词排到第 2 位起：学到的词在前，单字组词在后。
-- 整段输入时才给。学到的词由 nova_sentences 按位置规则排好，写在 nova_learned_order（`输入<Tab>文字<Tab>文字...`，
-- 首选也在里面；打了辅助码时它不给，交给辅助码筛字）：这里把首选以外的照顺序放到第 2 位起。
-- 单字组词要整段输入正好是这个词的两个完整音节（全拼 xingyu、双拼 xyyu）。首选已经是它时什么也不做。
-- 树（nova_tree）里放在第一个块的前几个备选（数字 1 起），从输入开头到末尾，选它就是整段上屏，
-- 由 nova_tree_keys 的 commit_alternative 记进学到的词（nova_learned）。
-- 普通候选列表（翻页打开的列表、树没开时）里插在第 2 位起。
-- 要在 nova_lm_filter 之后：它会重写树里的备选，不是橙、紫的块的备选都去掉。
local pairs_store = require("nova_pairs")
local dicts = require("nova_dicts")
local phrases = require("nova_phrases")
local tree_alts = require("nova_tree_alts")

local MAX_DICT_LIST = 2  -- PageDown 整段列表里最多补几条整串命中的词库插件词（在 nova_lm_filter 之后，绝不参与模型重排）
local MAX_SINGLE_DICT_OVERVIEW = 4  -- 单块非聚焦备选列上限（与 nova_sentences 的 COLUMN_ALTS 一致）

local MAX_LABELS = 9  -- 和 nova_sentences、nova_lm 一样，没有焦点时最多 9 个编号

local function split(s, sep)
    local parts = {}
    for part in (s .. sep):gmatch("(.-)" .. sep) do parts[#parts + 1] = part end
    return parts
end

-- 标记里 a（块的年龄）之前的部分。
local function head_of(flags)
    local at = flags:find("a", 1, true)
    return at and flags:sub(1, at - 1) or flags, at and flags:sub(at) or ""
end

-- 把 texts（一个词或一组词，照顺序）放进树：第一个块的前几个备选，范围是整段输入 [0, len)。
-- 委托给共享模块 nova_tree_alts（保持 mount="first", position="head" 的既有语义）。
local function inject(tree, len, texts)
    return tree_alts.inject_whole(tree, len, texts, { mount = "first", position = "head" })
end

-- 仅在单块词（整段输入只有 1 个未固定、未聚焦、无辅助码/错键的块）时，把整串命中的词库插件词放进备选列尾部：
-- 保留前 3 个主词库/学词备选不动，把第 1 条词库词放到第 4 格（单块短词免 Tab 可见，且在 nova_lm_filter 之后执行，零抢词）。
local function inject_single_block_dict(tree, len, texts)
    if tree == "" or tree == "\n" or not texts or #texts == 0 then return nil end
    if tree:find("\n", 1, true) then return nil end
    local fields = split(tree, "\t")
    if #fields < 5 then return nil end
    local head, tail = head_of(fields[1])
    if head:sub(1, 1) == "1" or head:find("[ftx]") then return nil end
    if fields[2] ~= "0" or fields[3] ~= tostring(len) then return nil end
    local whole = fields[5]:match("^[^\31]*")
    local existing = { [whole] = true }
    for k = 6, #fields do
        existing[fields[k]:match("^[^\31]*")] = true
    end
    local to_add = {}
    for _, text in ipairs(texts) do
        if not existing[text] then
            existing[text] = true
            to_add[#to_add + 1] = text
        end
    end
    if #to_add == 0 then return nil end
    local cur_alts = #fields - 5
    local keep_head = math.min(cur_alts, 3)
    local cap = math.max(cur_alts, MAX_SINGLE_DICT_OVERVIEW)
    if cap > MAX_LABELS then cap = MAX_LABELS end
    local avail = math.min(#to_add, math.max(0, cap - keep_head))
    if avail == 0 then return nil end
    for i = 1, avail do
        table.insert(fields, 5 + keep_head + i, table.concat({ to_add[i], "", tostring(len), "0" }, "\31"))
    end
    while #fields > 5 + cap do table.remove(fields) end
    if #fields > 5 and not head:find("o", 1, true) then
        fields[1] = head .. "o" .. tail
    end
    return table.concat(fields, "\t")
end

-- nova_sentences 这次给整段输入排好的学到的词（含首选），属性是别的输入留下的时候不用。
local function learned_order(ctx)
    local prop = ctx:get_property("nova_learned_order") or ""
    if prop == "" then return nil end
    local parts = split(prop, "\t")
    if parts[1] ~= ctx.input or #parts < 2 then return nil end
    table.remove(parts, 1)
    return parts
end

local function func(input, env)
    local ctx = env.engine.context
    local seg = not ctx.composition:empty() and ctx.composition:back() or nil
    local order, pair, dict_words, phrase_alts
    if seg and seg._start == 0 and seg._end == #ctx.input and seg:has_tag("abc") then
        order = learned_order(ctx)
        pair = pairs_store.lookup(ctx.input)
        local typed_raw = ctx:get_property("nova_qp_raw") or ""
        local phrase_key = typed_raw ~= "" and typed_raw or ctx.input
        phrase_alts = phrases.alt_matches(ctx, phrase_key)
        dicts.sync(ctx)
        local raw = ctx.input
        if dicts.has_any() and #raw >= 2 and #raw <= 12 and #raw % 2 == 0 and raw:match("^[a-z]+$") then
            local extra = dicts.lookup(raw)
            if extra then
                local want = #raw // 2
                dict_words = {}
                for _, dw in ipairs(extra) do
                    if utf8.len(dw[1]) == want then
                        dict_words[#dict_words + 1] = dw[1]
                        if #dict_words >= MAX_DICT_LIST then break end
                    end
                end
                if #dict_words == 0 then dict_words = nil end
            end
        end
    end
    if not order and not pair and not dict_words and not phrase_alts then
        for cand in input:iter() do yield(cand) end
        return
    end
    local index, placed = 0, {}
    for cand in input:iter() do
        index = index + 1
        if index == 1 then
            yield(cand)
            -- 第 2 位起：学到的词（首选以外的，照顺序），然后是单字组词；最后是整串命中的词库插件词（只进列表，不注入树首列）。
            local list = {}
            placed[cand.text] = true
            for _, text in ipairs(order or {}) do
                if not placed[text] then
                    placed[text] = true
                    list[#list + 1] = { text, "nova_learned" }
                end
            end
            if pair and not placed[pair] then
                placed[pair] = true
                list[#list + 1] = { pair, "nova_pair" }
            end
            if #list > 0 then
                local texts = {}
                for i, item in ipairs(list) do texts[i] = item[1] end
                local ok, tree = pcall(inject, ctx:get_property("nova_tree") or "", #ctx.input, texts)
                if ok and tree then
                    ctx:set_property("nova_tree", tree)
                elseif not ok then
                    log.error("nova_pairs_filter: " .. tostring(tree))
                end
                for _, item in ipairs(list) do
                    local extra = Candidate(item[2], seg._start, seg._end, item[1], "")
                    extra.preedit = cand.preedit
                    yield(extra)
                end
            end
            if phrase_alts and #phrase_alts > 0 then
                local p_to_add = {}
                for _, text in ipairs(phrase_alts) do
                    if not placed[text] then
                        placed[text] = true
                        p_to_add[#p_to_add + 1] = text
                    end
                end
                if #p_to_add > 0 then
                    local ok, ptree = pcall(tree_alts.inject_whole, ctx:get_property("nova_tree") or "", #ctx.input, p_to_add, {
                        mount = "overview",
                        position = #list > 0 and "tail" or "head",
                    })
                    if ok and ptree then
                        ctx:set_property("nova_tree", ptree)
                    elseif not ok then
                        log.error("nova_pairs_filter: " .. tostring(ptree))
                    end
                    for _, text in ipairs(p_to_add) do
                        local extra = Candidate("nova_phrase", seg._start, seg._end, text, "")
                        extra.preedit = cand.preedit
                        yield(extra)
                    end
                end
            end
            if dict_words and #dict_words > 0 then
                local ok, dtree = pcall(inject_single_block_dict, ctx:get_property("nova_tree") or "", #ctx.input, dict_words)
                if ok and dtree then
                    ctx:set_property("nova_tree", dtree)
                elseif not ok then
                    log.error("nova_pairs_filter: " .. tostring(dtree))
                end
            end
            for _, text in ipairs(dict_words or {}) do
                if not placed[text] then
                    placed[text] = true
                    local extra = Candidate("nova_dict", seg._start, seg._end, text, "")
                    extra.preedit = cand.preedit
                    yield(extra)
                end
            end
        elseif not placed[cand.text] then
            yield(cand)
        end
    end
end

return { func = func, _inject = inject }
