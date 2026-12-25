-- nova_tree_alts -- 统一整串备选挂树模块（供自定义短语降权、双拼中英混输、学词/单字组词共用）。
--
-- 设计原则：
--   - 主轨不动：绝不篡改 nova_tree 首选文字或 ctx.input；
--   - 红线守恒：输入含辅助码、或树中任一块已由用户选过（首字符 1）/聚焦（f）/辅助码（x）/错键（t）时一律退让；
--   - 单列优先：mount = "overview" 时优先挂在当前已带 o（概览列）的块上，保持面板只有一列备选；无 o 块时挂第 1 块；
--   - 整串替换：写入 `文字\31\31len\310`（from=0, to=len），nova_tree_keys.choose 选中后直接整串上屏。
local M = {}

local MAX_LABELS = 9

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

local function clean(v)
    return (v:gsub("[\0-\31\127]", ""))
end

-- 把整串备选 texts（字符串或字符串数组）挂进 nova_tree，覆盖范围 [0, len)。
-- opts:
--   mount:    "overview"（默认：优先已有 o 块，无 o 块则挂第 1 块）| "first"（固定第 1 块）
--   position: "head"（默认：插在目标块备选最前）| "tail"（追在目标块已有备选后）
--   max_add:  最多追加几条（可选）
-- 返回新树字符串；无需改动或不满足红线条件时返回 nil。
function M.inject_whole(tree, len, texts, opts)
    if type(texts) == "string" then texts = { texts } end
    if type(tree) ~= "string" or tree == "" or tree == "\n" then return nil end
    if type(texts) ~= "table" or #texts == 0 then return nil end
    if type(len) ~= "number" or len <= 0 then return nil end

    local lines = split(tree, "\n")
    local blocks, top = {}, {}
    local overview_idx = nil
    for i, line in ipairs(lines) do
        local fields = split(line, "\t")
        if #fields < 5 then return nil end
        local head = head_of(fields[1])
        if head:sub(1, 1) == "1" or head:find("[ftx]") then return nil end
        if not overview_idx and head:find("o", 1, true) then overview_idx = i end
        top[#top + 1] = fields[5]:match("^[^\31]*")
        blocks[#blocks + 1] = fields
    end

    local mount = (opts and opts.mount) or "overview"
    local position = (opts and opts.position) or "head"
    local max_add = opts and tonumber(opts.max_add) or nil
    local target_idx = (mount == "first") and 1 or (overview_idx or 1)
    local target = blocks[target_idx]

    local whole = table.concat(top)
    local list, wanted = {}, {}
    for _, raw_text in ipairs(texts) do
        if type(raw_text) == "string" then
            local text = clean(raw_text)
            if text ~= "" and text ~= whole and not wanted[text] then
                wanted[text] = true
                list[#list + 1] = text
                if max_add and #list >= max_add then break end
            end
        end
    end
    if #list == 0 then return nil end

    if position == "head" then
        local already = true
        for i, text in ipairs(list) do
            local alt = target[5 + i]
            if not alt or alt:match("^[^\31]*") ~= text then already = false; break end
        end
        if already then return nil end
        -- 别处已有的同一个词去掉，免得出现两次。
        for _, fields in ipairs(blocks) do
            for k = #fields, 6, -1 do
                if wanted[fields[k]:match("^[^\31]*")] then table.remove(fields, k) end
            end
        end
        for i, text in ipairs(list) do
            table.insert(target, 5 + i, table.concat({ text, "", tostring(len), "0" }, "\31"))
        end
    else
        local existing = {}
        for _, fields in ipairs(blocks) do
            for k = 6, #fields do
                existing[fields[k]:match("^[^\31]*")] = true
            end
        end
        local added = 0
        for _, text in ipairs(list) do
            if not existing[text] then
                existing[text] = true
                target[#target + 1] = table.concat({ text, "", tostring(len), "0" }, "\31")
                added = added + 1
            end
        end
        if added == 0 then return nil end
        list = nil  -- tail 模式下不做前缀保护，仅保证总编号不超 MAX_LABELS
    end

    -- 编号超过 MAX_LABELS 时从后面的块去掉多出来的备选（head 模式下保留刚插入的条目）。
    local labels = 0
    for i, fields in ipairs(blocks) do
        if head_of(fields[1]):find("o", 1, true) or i == target_idx then
            labels = labels + #fields - 5
        end
    end
    local protected = list and #list or 0
    for i = #blocks, 1, -1 do
        local fields = blocks[i]
        local floor = (i == target_idx) and (5 + protected) or 5
        while labels > MAX_LABELS and #fields > floor do
            table.remove(fields)
            labels = labels - 1
        end
    end

    for i, fields in ipairs(blocks) do
        local head, tail = head_of(fields[1])
        local has_o = head:find("o", 1, true) ~= nil
        if i == target_idx then
            if #fields > 5 and not has_o then
                fields[1] = head .. "o" .. tail
            elseif #fields == 5 and has_o then
                fields[1] = (head:gsub("o", "")) .. tail
            end
        elseif mount == "first" then
            if #fields > 5 and not has_o then
                fields[1] = head .. "o" .. tail
            elseif #fields == 5 and has_o then
                fields[1] = (head:gsub("o", "")) .. tail
            end
        else
            if #fields == 5 and has_o then
                fields[1] = (head:gsub("o", "")) .. tail
            end
        end
    end

    local out = {}
    for i, fields in ipairs(blocks) do out[i] = table.concat(fields, "\t") end
    return table.concat(out, "\n")
end

M.MAX_LABELS = MAX_LABELS

return M
