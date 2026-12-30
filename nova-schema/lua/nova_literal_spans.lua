-- nova_literal_spans -- 句中原样段（右 Shift 打的英文、数字、符号，见 nova_literal.lua）在输入里的位置。
--
-- 原样段不进 Rime 的输入（ctx.input 只有编码字母，speller 和各模块都按它工作），记在会话属性 nova_literal_spans：
-- 每段一行 `位置<Tab>标记<Tab>文字`，位置是它在 ctx.input 里的字节偏移（排在这个位置的音节前面，等于输入长度时在末尾），
-- 从小到大，同一位置只有一段。标记 d 表示进原样模式时在全拼、别家双拼的原始字母里补了一个隔音符 '
-- （nova_quanpin 按 ' 切开，后面再打字母不会和前面的音节重新组合），删掉这段时一起删。
-- 文字只有可见 ASCII（0x21-0x7e），没有空格：原样模式里空格是上屏。
--
-- 整句里它是零宽的块：nova_sentences 在这里切开解码，树里写一行标记 l、起止相同的块，首选整句带上它；
-- nova_lm_filter 把它当固定上文、不计分（nova-lm/nova_literal.h）；nova_tree_keys 跳块、选词都跳过它，
-- 输入在中间改动时跟着平移（shift）。上屏、清空时清掉（nova_tree_keys 的 clear）。

local M = {}

M.PROPERTY = "nova_literal_spans"

function M.parse(value)
    local list = {}
    for at, flags, text in (value or ""):gmatch("(%d+)\t(%a*)\t([^\n]*)\n") do
        if text ~= "" then list[#list + 1] = { at = tonumber(at), flags = flags, text = text } end
    end
    table.sort(list, function(a, b) return a.at < b.at end)
    return list
end

function M.serialize(list)
    local lines = {}
    for _, span in ipairs(list) do
        if span.text ~= "" then lines[#lines + 1] = string.format("%d\t%s\t%s\n", span.at, span.flags or "", span.text) end
    end
    return table.concat(lines)
end

function M.get(ctx)
    return M.parse(ctx:get_property(M.PROPERTY))
end

function M.set(ctx, list)
    local value = M.serialize(list)
    if (ctx:get_property(M.PROPERTY) or "") ~= value then ctx:set_property(M.PROPERTY, value) end
end

function M.any(ctx)
    return (ctx:get_property(M.PROPERTY) or "") ~= ""
end

-- 末尾那一段（位置等于输入长度），没有时返回 nil。
function M.at_end(list, length)
    local last = list[#list]
    if last and last.at == length then return last end
    return nil
end

-- 输入在 at 处删去 removed 个字母、插入 inserted 个字母后，原样段跟着平移：在改动前面的不动；在后面的跟着移；
-- 正好在插入处的往后移（光标停在原样段前一块的末尾时，插入的字母属于那一块）；在被删的范围里的落到 at。
function M.shift(list, at, removed, inserted)
    local out = {}
    for _, span in ipairs(list) do
        local pos = span.at
        if pos > at or (pos == at and removed == 0 and inserted > 0) then
            if pos >= at + removed then pos = pos + inserted - removed else pos = at end
        end
        local last = out[#out]
        if last and last.at == pos then
            last.text = last.text .. span.text
        else
            out[#out + 1] = { at = pos, flags = span.flags, text = span.text }
        end
    end
    return out
end

-- 一段（从 seg_start 到 seg_end 的输入）里的原样段，位置换成段内偏移；段外的不算。
function M.in_segment(list, seg_start, seg_end)
    local out = {}
    for _, span in ipairs(list) do
        if span.at >= seg_start and span.at <= seg_end then
            out[#out + 1] = { at = span.at - seg_start, flags = span.flags, text = span.text }
        end
    end
    return out
end

-- 文字按音节下标插进原样段：chars 是一字一音节的整句，offsets[i] 是第 i 个音节在段里的起点，length 是段的编码长度。
-- 位置不在音节边界上的（不该出现）放到它后面第一个边界；在末尾的接在最后。
function M.merge_chars(chars, offsets, length, spans)
    if #spans == 0 then return chars end
    local parts, s = {}, 1
    local function upto(pos)
        while spans[s] and spans[s].at <= pos do
            parts[#parts + 1] = spans[s].text
            s = s + 1
        end
    end
    local k = 0
    for _, code in utf8.codes(chars) do
        k = k + 1
        upto(offsets[k] or length)
        parts[#parts + 1] = utf8.char(code)
    end
    while spans[s] do
        parts[#parts + 1] = spans[s].text
        s = s + 1
    end
    return table.concat(parts)
end

-- 原样上屏打的字母时（小鹤、全拼的回车）把原样段放回去：map 是 nova_qp_map（编码位置 0..#输入 对应的拼音位置，
-- 逗号分隔），空的时候编码位置就是拼音位置。标记 d 的段前面那个隔音符是进原样模式时补的，不上屏。
function M.merge_raw(raw, map, spans)
    if #spans == 0 then return raw end
    local positions = {}
    for v in (map or ""):gmatch("[^,]+") do positions[#positions + 1] = tonumber(v) end
    local parts, from = {}, 0
    for _, span in ipairs(spans) do
        local at = #positions > 0 and (positions[span.at + 1] or #raw) or math.min(span.at, #raw)
        local cut = at
        if span.flags:find("d", 1, true) then
            -- 隔音符紧挨在原样段前面（编码位置对到它的前面或后面都算）
            if raw:sub(at + 1, at + 1) == "'" then at = at + 1
            elseif at > 0 and raw:sub(at, at) == "'" then cut = at - 1 end
        end
        if cut < from then cut = from end
        if at < from then at = from end
        parts[#parts + 1] = raw:sub(from + 1, cut)
        parts[#parts + 1] = span.text
        from = at
    end
    parts[#parts + 1] = raw:sub(from + 1)
    return table.concat(parts)
end

return M
