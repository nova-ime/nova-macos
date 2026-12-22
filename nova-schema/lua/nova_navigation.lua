-- Trusted navigation only: target matching, key bindings and cycling belong to plugins.
local layouts = require("nova_layout")
local quanpin = require("nova_quanpin")
local tree_keys = require("nova_tree_keys")
local graph = require("nova_qp_graph")
local M = {}

local function trace(ctx, event, detail)
    if ctx and ctx.get_property and ctx:get_property("nova_navigation_trace") == "1" and log and log.info then
        log.info("nova_navigation " .. event .. " " .. detail)
    end
end

local function reject(ctx, reason)
    trace(ctx, "snapshot.reject", reason)
    return nil
end

local function lower(c) return c:match("^[a-z;]$") ~= nil end
local function upper(c) return c:match("^[A-Z]$") ~= nil end

-- Match nova-ui LetterBreaks; explicit separators also delimit navigable ranges.
local function segments(input, raw, map, tree, path, selected)
    local breaks, blocks, n = {}, {}, #input
    local function add(p)
        local at = map and map[math.min(math.max(p, 0), #map - 1) + 1] or p
        if not at or at <= 0 or at >= #raw then return end
        local left, right = raw:sub(at, at), raw:sub(at + 1, at + 1)
        if left == "'" or left == " " or right == "'" or right == " " then return end
        breaks[at] = true
    end
    for line in tree:gmatch("[^\n]+") do
        local flags, from, to, text = line:match("^([^\t]*)\t(%d+)\t(%d+)\t[^\t]*\t([^\t]*)")
        if flags then
            from, to = math.max(0, tonumber(from)), math.min(n, tonumber(to))
            local head = flags:match("^[^a]*")
            blocks[#blocks + 1] = { from = from, to = to,
                opaque = head:find("[et]") ~= nil, uncertain = head:find("u", 1, true) ~= nil,
                low = head:find("c", 1, true) ~= nil, ratio = tonumber(text:match("\31([^\31]+)") or ""),
                left = map and map[from + 1] or from, right = map and map[to + 1] or to }
            if not selected and from > 0 then add(from) end
            if not selected and to > from and to < n then add(to) end
            -- 无转码单元的原生双拼、未完成输入仍沿用面板的分界规则。
            if not path and not head:find("[et]") then
                local i = from
                while i < to do
                    if not lower(input:sub(i + 1, i + 1)) then i = i + 1
                    else
                        if i > from then add(i) end
                        local j = i + 1
                        local c = input:sub(j + 1, j + 1)
                        if j < to and (lower(c) or c == "V") then j = j + 1 end
                        while j < to and upper(input:sub(j + 1, j + 1)) do j = j + 1 end
                        if j < to and input:sub(j + 1, j + 1) == "`" then
                            j = j + 1
                            for _ = 1, 2 do
                                if j < to and input:sub(j + 1, j + 1):match("^[a-z]$") then j = j + 1 else break end
                            end
                        end
                        i = j
                    end
                end
            end
        end
    end
    if path then
        local i = 1
        for _, edge in ipairs(path) do
            while blocks[i] and blocks[i].right <= edge.from do i = i + 1 end
            local b = blocks[i]
            if edge.from > 0 and not (b and b.opaque and b.left < edge.from) then
                breaks[edge.from] = true
            end
        end
    end
    local points = { 0 }
    for p in pairs(breaks) do points[#points + 1] = p end
    table.sort(points)
    if #raw > 0 then points[#points + 1] = #raw end
    local out = {}
    for i = 2, #points do
        local from, to = points[i - 1], points[i]
        while from < to do
            local a, b = raw:find("[^' ]+", from + 1)
            if not a or a > to then break end
            b = math.min(b, to)
            out[#out + 1] = { from = a - 1, to = b }
            from = b
        end
    end
    -- Raw spelling boundaries and internal tree offsets differ for full pinyin.
    local i = 1
    for _, segment in ipairs(out) do
        while blocks[i] and blocks[i].right <= segment.from do i = i + 1 end
        local block = blocks[i]
        if block and block.left <= segment.from and segment.to <= block.right then
            segment.block_from, segment.block_to = block.from, block.to
            segment.tree_from, segment.tree_to = block.from, block.to
            segment.uncertain, segment.low, segment.ratio = block.uncertain, block.low, block.ratio
        end
    end
    return out
end

local function snapshot(ctx)
    if not ctx or not ctx.get_option or not ctx.get_property or not ctx.is_composing
        or not ctx:is_composing() or ctx:get_option("ascii_mode")
        or not tree_keys.navigation_enabled(ctx) then return reject(ctx, "inactive") end
    local input = ctx.input or ""
    if input == "" or not input:match("^[a-zA-Z;' `]+$") then return reject(ctx, "input") end
    local layout = layouts.resolve(ctx)
    if layout.kind == "table" then return reject(ctx, "table") end
    local composition = ctx.composition
    local seg = composition and composition:back()
    if not seg or seg._start ~= 0 then return reject(ctx, "composition") end
    local qp = quanpin.navigation_snapshot(ctx)
    if not qp and (layout.transcoded or (ctx:get_property("nova_qp_raw") or "") ~= "") then return reject(ctx, "converter") end
    local raw = qp and qp.raw or input
    local saved_cursor = ctx:get_property("nova_cursor") or ""
    local cursor = tonumber(saved_cursor)
    if saved_cursor ~= "" and (not cursor or cursor ~= math.floor(cursor) or cursor < 0 or cursor > #input) then return reject(ctx, "cursor") end
    if raw == "" or not raw:match("^[a-zA-Z;' `]+$") then return reject(ctx, "raw") end
    local focused = cursor ~= nil
    cursor = qp and qp.cursor or math.min(math.max(cursor or #input, 0), #input)
    if qp then focused = qp.focused end
    local tree = ctx:get_property("nova_tree") or ""
    if (ctx:get_property("nova_tree_input") or "") ~= input then tree = "" end
    local path, cycle = qp and qp.path, nil
    if qp and tree ~= "" and ctx:get_option("quanpin") then
        local code, aux, index = tree_keys.navigation_reading(ctx, seg, tree)
        if code then
            local chosen = graph.resolve(quanpin.qp_graph(raw), code, aux)
            if chosen then path, cycle = chosen, index end
        end
    end
    return { input = input, raw = raw, cursor = cursor, focused = focused,
        segments = segments(input, raw, qp and qp.map, tree, path, cycle) }, cycle
end

function M.snapshot(ctx)
    return (snapshot(ctx))
end

function M.move(ctx, position, before)
    trace(ctx, "move.request", "position=" .. (type(position) == "number" and tostring(position) or "invalid")
        .. " before=" .. tostring(before == true))
    if type(position) ~= "number" or position ~= math.floor(position)
        or (before ~= nil and type(before) ~= "boolean") then
        trace(ctx, "move.reject", "arguments")
        return false
    end
    local state, cycle = snapshot(ctx)
    if not state or position < 0 or position > #state.raw or not ctx.refresh_non_confirmed_composition then
        trace(ctx, "move.reject", "state-or-range")
        return false
    end
    if before then
        local found = false
        for _, segment in ipairs(state.segments) do
            if segment.from == position then found = true break end
        end
        if not found or not state.raw:sub(position + 1, position + 1):match("^[a-zA-Z]$") then
            trace(ctx, "move.reject", "before-boundary")
            return false
        end
    end
    if not quanpin.navigation_move(ctx, position) then tree_keys.set_cursor(ctx, position, true) end
    local cursor = ctx:get_property("nova_cursor") or ""
    ctx:set_property("nova_jump_before", before and (state.input .. "|" .. cursor) or "")
    -- 轮选中的整段拆音词仍由原来的列表确认；只迁移光标签名，不改写输入。
    ctx:set_property("nova_cycle", cycle and (cycle .. ":" .. cursor .. ":" .. state.input) or "")
    ctx:set_property("nova_focus_next", "")
    ctx:set_property("nova_list", "")
    trace(ctx, "move.apply", "input_length=" .. #state.input .. " raw_length=" .. #state.raw
        .. " raw_cursor=" .. position .. " code_cursor=" .. cursor .. " before=" .. tostring(before == true))
    ctx:refresh_non_confirmed_composition()
    return true
end

return M
