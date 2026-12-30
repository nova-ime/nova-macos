-- Option+数字跳块（nova_tree_keys 的 option_digit / jump_to_block）：块号从 1 开始，Option+1…9 跳到第 1…9 块，
-- 单按 Option+0 不理会；按住不放接着按数字组成多位数（M 组，1、0 是第 10 块）；之后数字键选这一块的备选；插件绑了 alt+数字时按插件；
-- 不在输入中、形码、普通列表、带别的修饰键时不跳。
-- 按住 Option 时面板标序号由前端按修饰键判断，Lua 不写属性：单按 Option 不吃键、不改任何属性。
-- Run from nova-macos/: lua scripts/test-block-jump.lua (Lua 5.3+).
package.path = "nova-schema/lua/?.lua;" .. package.path

local errors = {}
log = {
    error = function(msg) errors[#errors + 1] = tostring(msg) end,
    warning = function(_) end,
    info = function(_) end,
}

local tmp_root = os.tmpname()
os.remove(tmp_root)
assert(os.execute('mkdir -p "' .. tmp_root .. '/shared" "' .. tmp_root .. '/user" "' .. tmp_root .. '/keymap"'))
local keymap_dir = tmp_root .. "/keymap/"
do
    local f = assert(io.open(keymap_dir .. "keys.yaml", "wb"))
    f:write("bindings:\n  alt+1: select_num:1\n")
    f:close()
end
rime_api = {
    get_shared_data_dir = function() return tmp_root .. "/shared" end,
    get_user_data_dir = function() return tmp_root .. "/user" end,
}
KeyEvent = function(repr) return { repr = repr } end

local tree_keys = require("nova_tree_keys")

local ALT_L, ALT_R, LEFT, TAB = 0xffe9, 0xffea, 0xff51, 0xff09

local function key(code, mods)
    mods = mods or {}
    return {
        keycode = code,
        release = function() return mods.release == true end,
        super = function() return mods.super == true end,
        shift = function() return mods.shift == true end,
        alt = function() return mods.alt == true end,
        ctrl = function() return mods.ctrl == true end,
    }
end

local SEP = string.char(31)
-- n 块，每块 4 个字母（两个音节），第 i 块的字是 "词i"，两个备选 "甲i" "乙i"。focus 是焦点块序号（nil 表示没有），
-- overview 是挂候选列的块。
local function make_tree(n, focus, overview)
    local lines = {}
    for i = 1, n do
        local flags = "0" .. (i == focus and "f" or "") .. (i == overview and not focus and "o" or "") .. "a0"
        local from, to = (i - 1) * 4, i * 4
        lines[#lines + 1] = table.concat({
            flags, tostring(from), tostring(to), string.rep("ab", 2),
            "词" .. i .. SEP,
            "甲" .. i .. SEP .. SEP .. to,
            "乙" .. i .. SEP .. SEP .. to,
        }, "\t")
    end
    return table.concat(lines, "\n")
end

local function make_env(opts)
    opts = opts or {}
    local input = opts.input or string.rep("ab", 2 * (opts.blocks or 3))
    local cands = { { text = "整句", _start = 0, _end = #input } }
    local seg = {
        _start = 0, _end = #input, selected_index = opts.selected_index or 0,
        menu = {
            prepare = function(_, n) return math.min(n, opts.empty_menu and 0 or #cands) end,
            get_candidate_at = function(_, i) return cands[i + 1] end,
        },
    }
    local refresh = 0
    local ctx = {
        input = input, caret_pos = #input,
        properties = { nova_keymap_dirs = opts.keymap and keymap_dir .. "\n" or "", nova_plugins_gen = "1" },
        options = { zrm = true },
        composition = { back = function() return seg end },
    }
    function ctx:get_property(k) return self.properties[k] end
    function ctx:set_property(k, v) self.properties[k] = v end
    function ctx:get_option(k) return self.options[k] == true end
    function ctx:set_option(k, v) self.options[k] = v end
    function ctx:is_composing() return self.input ~= "" end
    function ctx:refresh_non_confirmed_composition() refresh = refresh + 1 end
    function ctx:clear() self.input = "" end
    function ctx:commit() self.input = "" end
    function ctx:select() end
    local env = {
        enabled = true,
        engine = { context = ctx, commit_text = function() end, process_key = function() end },
    }
    if opts.tree ~= false then
        ctx.properties.nova_tree = opts.tree or make_tree(opts.blocks or 3, opts.focus, opts.overview)
    end
    if opts.cursor then ctx.properties.nova_cursor = tostring(opts.cursor) end
    return env, ctx, { refresh = function() return refresh end, seg = seg }
end

local passed, failed = 0, 0
local function check(cond, msg)
    if cond then passed = passed + 1 else failed = failed + 1 io.stderr:write("FAIL: " .. msg .. "\n") end
end
local function cursor(ctx) return ctx:get_property("nova_cursor") or "" end

-- J1 没有焦点时 Option+1/2/3 跳到第 1/2/3 块末尾（和 Tab 一样：nova_cursor = 块的 to）。
for n = 1, 3 do
    local env, ctx, st = make_env({ blocks = 3, overview = 2 })
    local rc = tree_keys.func(key(0x30 + n, { alt = true }), env)
    check(rc == 1, "J1 Option+" .. n .. " rc=1, got " .. tostring(rc))
    check(cursor(ctx) == tostring(n * 4), "J1 Option+" .. n .. " cursor=" .. n * 4 .. ", got '" .. cursor(ctx) .. "'")
    check(st.refresh() == 1, "J1 Option+" .. n .. " refreshed once")
end

-- J2 已有焦点（第 3 块）时 Option+1 换到第 1 块；备选页码、↓/↑ 记录跟着重置。
do
    local env, ctx = make_env({ blocks = 4, focus = 3, cursor = 12 })
    ctx.properties.nova_alt_page = "1:12:" .. ctx.input
    ctx.properties.nova_qp_caret = "5:9"
    check(tree_keys.func(key(0x31, { alt = true }), env) == 1, "J2 rc=1")
    check(cursor(ctx) == "4", "J2 cursor=4, got '" .. cursor(ctx) .. "'")
    check((ctx:get_property("nova_alt_page") or "") == "", "J2 alt page reset")
    check((ctx:get_property("nova_qp_caret") or "") == "", "J2 qp caret reset")
end

-- J3 跳到最后一块：焦点留在最后一块（nova_cursor = 输入长度，和 Tab 到最后一块一样，不是取消焦点）。
do
    local env, ctx = make_env({ blocks = 3 })
    tree_keys.func(key(0x33, { alt = true }), env)
    check(cursor(ctx) == "12", "J3 last block cursor=12 (focused at end), got '" .. cursor(ctx) .. "'")
end

-- J4 没有这一块：吞掉、不动焦点、不刷新。
do
    local env, ctx, st = make_env({ blocks = 3, focus = 2, cursor = 8 })
    check(tree_keys.func(key(0x39, { alt = true }), env) == 1, "J4 Option+9 on 3 blocks swallowed")
    check(cursor(ctx) == "8" and st.refresh() == 0, "J4 Option+9 no move, cursor='" .. cursor(ctx) .. "'")
    local env2, ctx2 = make_env({ blocks = 3 })
    check(tree_keys.func(key(0x30, { alt = true }), env2) == 1 and cursor(ctx2) == "", "J4 Option+0 on 3 blocks no-op")
end

-- J5 单按 Option+0 不理会（12 块也不跳第 10 块）：吞掉、不动焦点、不刷新、不记位；12 块时 Option+9 是第 9 块。
do
    local env, ctx, st = make_env({ blocks = 12 })
    check(tree_keys.func(key(0x30, { alt = true }), env) == 1, "J5 Option+0 swallowed")
    check(cursor(ctx) == "" and st.refresh() == 0, "J5 Option+0 alone ignored (no jump to block 10), got '" .. cursor(ctx) .. "'")
    tree_keys.func(key(0x39, { alt = true }), env)
    check(cursor(ctx) == "36", "J5 Option+9 -> block 9 (cursor 36), got '" .. cursor(ctx) .. "'")
    -- 已有焦点时单按 0 也不动焦点。
    local env2, ctx2, st2 = make_env({ blocks = 12, focus = 3, cursor = 12 })
    check(tree_keys.func(key(0x30, { alt = true }), env2) == 1 and cursor(ctx2) == "12" and st2.refresh() == 0,
        "J5 Option+0 with focus on block 3 keeps focus, got '" .. cursor(ctx2) .. "'")
end

-- J6 跳块之后数字键选焦点块的备选：Option+2 再按 1 = 第 2 块换成「甲2」。
do
    local env, ctx = make_env({ blocks = 3, overview = 3 })
    tree_keys.func(key(0x32, { alt = true }), env)
    -- nova_sentences 会按新光标重画树（焦点 f 落在第 2 块）；这里直接给出重画后的树。
    ctx.properties.nova_tree = make_tree(3, 2)
    check(tree_keys.func(key(0x31), env) == 1, "J6 digit 1 after jump rc=1")
    local pins = ctx:get_property("nova_pins") or ""
    check(pins:find("4:8:abab:h:甲2", 1, true) ~= nil, "J6 block 2 pinned to 甲2, pins=" .. pins)
    check(pins:find("0:4:abab:s:词1", 1, true) ~= nil, "J6 block 1 kept, pins=" .. pins)
end

-- J7 插件给 Option+1 绑了动作（select_num:1）时按插件：选候选列第 1 个备选，不跳块。
do
    local env, ctx = make_env({ blocks = 3, overview = 2, keymap = true })
    check(tree_keys.func(key(0x31, { alt = true }), env) == 1, "J7 plugin binding rc=1")
    local pins = ctx:get_property("nova_pins") or ""
    check(pins:find("甲2", 1, true) ~= nil, "J7 plugin select_num picked overview alt 甲2, pins=" .. pins)
    -- 没绑的 Option+2 仍然跳块。
    local env2, ctx2 = make_env({ blocks = 3, overview = 2, keymap = true })
    tree_keys.func(key(0x32, { alt = true }), env2)
    check(cursor(ctx2) == "8", "J7 unbound Option+2 still jumps, got '" .. cursor(ctx2) .. "'")
end

-- J8 不在输入中：交给应用（和现在一样，Option+1 在正文里打出 ¡）。
do
    local env, ctx = make_env({ input = "", tree = false })
    check(tree_keys.func(key(0x31, { alt = true }), env) == 2, "J8 idle Option+1 passes through")
end

-- J9 输入中但没有树、菜单空、普通列表（翻过页 / 移过高亮）：吞掉、不动焦点。
do
    local env, ctx = make_env({ tree = "" })
    check(tree_keys.func(key(0x31, { alt = true }), env) == 1 and cursor(ctx) == "", "J9 no tree swallowed")
    local env2, ctx2 = make_env({ empty_menu = true })
    check(tree_keys.func(key(0x31, { alt = true }), env2) == 1 and cursor(ctx2) == "", "J9 empty menu swallowed")
    local env3, ctx3 = make_env({ selected_index = 2 })
    check(tree_keys.func(key(0x31, { alt = true }), env3) == 1 and cursor(ctx3) == "", "J9 highlighted list swallowed")
    local env4, ctx4 = make_env({})
    ctx4.properties.nova_list = ctx4.input
    check(tree_keys.func(key(0x31, { alt = true }), env4) == 1 and cursor(ctx4) == "", "J9 open list swallowed")
end

-- J10 形码（nova_layout_type=table）不管，和现在一样交给后面。
do
    local env, ctx = make_env({})
    ctx.properties.nova_layout_type = "table"
    check(tree_keys.func(key(0x31, { alt = true }), env) == 2 and cursor(ctx) == "", "J10 table layout untouched")
end

-- J11 其他组合不算：Ctrl+Option+1、Option+Shift+1（Squirrel 发的是 '!'）、Command+Option+1。
do
    local env, ctx = make_env({})
    check(tree_keys.func(key(0x31, { alt = true, ctrl = true }), env) == 2 and cursor(ctx) == "", "J11 ctrl+alt+1 untouched")
    check(tree_keys.func(key(0x21, { alt = true, shift = true }), env) == 2 and cursor(ctx) == "", "J11 alt+shift+1 untouched")
    check(tree_keys.func(key(0x31, { alt = true, super = true }), env) == 2 and cursor(ctx) == "", "J11 cmd+alt+1 untouched")
end

-- J12 不带 Option 的数字照旧：没有焦点时 2 选候选列（第 2 块）的第 2 个备选。
do
    local env, ctx = make_env({ blocks = 3, overview = 2 })
    tree_keys.func(key(0x32), env)
    local pins = ctx:get_property("nova_pins") or ""
    check(pins:find("乙2", 1, true) ~= nil and cursor(ctx) ~= "4", "J12 plain digit still selects overview alt, pins=" .. pins)
end

-- J13 Tab 仍按原规则（从候选列起跳到右边一块）。
do
    local env, ctx = make_env({ blocks = 4, overview = 2 })
    tree_keys.func(key(TAB), env)
    check(cursor(ctx) == "12", "J13 Tab from overview 2 -> block 3, got '" .. cursor(ctx) .. "'")
end

-- H1 单按 Option（左右都算）：按下、松开都交给后面（返回 2），不改任何属性，也不刷新。
--    序号由前端画，Lua 里没有要在松开时清掉的状态（小鹤、全拼下松开事件可能被 nova_quanpin 先处理掉）。
local function snapshot(ctx)
    local copy = {}
    for k, v in pairs(ctx.properties) do copy[k] = v end
    return copy
end
local function same_props(a, b)
    for k, v in pairs(a) do if b[k] ~= v then return false end end
    for k, v in pairs(b) do if a[k] ~= v then return false end end
    return true
end
for _, code in ipairs({ ALT_L, ALT_R }) do
    local env, ctx, st = make_env({ blocks = 3, overview = 2 })
    local before = snapshot(ctx)
    check(tree_keys.func(key(code, { alt = true }), env) == 2, "H1 alt press passes through")
    check(tree_keys.func(key(code, { release = true }), env) == 2, "H1 alt release passes through")
    check(same_props(before, ctx.properties) and st.refresh() == 0,
        "H1 alt press/release leaves properties untouched for " .. string.format("%x", code))
end

-- H2 跳块只动光标（nova_cursor 和随它重置的页码、全拼光标），不留别的属性。
do
    local env, ctx = make_env({ blocks = 3 })
    local before = snapshot(ctx)
    tree_keys.func(key(0x32, { alt = true }), env)
    for k, v in pairs(ctx.properties) do
        if k ~= "nova_cursor" and k ~= "nova_alt_page" and k ~= "nova_qp_caret" and k ~= "nova_jump_digits" then
            check(before[k] == v, "H2 jump touched only cursor properties, changed " .. k)
        end
    end
    check(ctx.properties.nova_block_hint == nil, "H2 no nova_block_hint property")
end

-- H3 按住 Option 时 Option+← 照旧按音节移动（不被跳块截走）。
do
    local env, ctx = make_env({ blocks = 3, focus = 3, cursor = 12 })
    local rc = tree_keys.func(key(LEFT, { alt = true }), env)
    check(rc == 1 and cursor(ctx) ~= "12" and cursor(ctx) ~= "", "H3 Option+Left still moves by syllable, got '" .. cursor(ctx) .. "'")
end

-- H4 模块关掉（nova_tree/enabled=false）时什么都不做。
do
    local env, ctx = make_env({})
    env.enabled = false
    check(tree_keys.func(key(ALT_L, { alt = true }), env) == 2, "H4 disabled: alt passes through")
    check(tree_keys.func(key(0x31, { alt = true }), env) == 2 and cursor(ctx) == "", "H4 disabled: no jump")
end

-- M 组：按住 Option 连续按数字组成多位数。nova_option_hold 是前端写的「这次按住的序号」（macOS：只按着 Option 时
-- 每次按下换一个序号，松开时为空），模拟时直接改属性；不写时只靠 Lua 收到的 Alt_L/Alt_R 事件清缓冲。
local function alt_digit(env, d) return tree_keys.func(key(0x30 + d, { alt = true }), env) end
local function hold(ctx, id) ctx.properties.nova_option_hold = id end

-- M1 13 块：1 1 → 第 11 块，1 2 → 第 12 块，1 3 → 第 13 块；第一位按下时立即跳到第 1 块。
do
    local env, ctx = make_env({ blocks = 13 })
    hold(ctx, "1")
    alt_digit(env, 1)
    check(cursor(ctx) == "4", "M1 first digit 1 -> block 1 immediately, got '" .. cursor(ctx) .. "'")
    check(alt_digit(env, 1) == 1 and cursor(ctx) == "44", "M1 1,1 -> block 11 (cursor 44), got '" .. cursor(ctx) .. "'")
    for i, d in ipairs({ 2, 3 }) do
        hold(ctx, tostring(i + 1))
        alt_digit(env, 1)
        alt_digit(env, d)
        check(cursor(ctx) == tostring((10 + d) * 4), "M1 1," .. d .. " -> block " .. (10 + d) .. ", got '" .. cursor(ctx) .. "'")
    end
end

-- M2 两位数对应的块不存在：忽略这个数字，焦点留在第一位的块；前面的位不变，接着按能成立的数字仍然跳。
do
    local env, ctx = make_env({ blocks = 13 })
    hold(ctx, "1")
    alt_digit(env, 2)
    check(cursor(ctx) == "8", "M2 first digit 2 -> block 2")
    check(alt_digit(env, 5) == 1 and cursor(ctx) == "8", "M2 2,5 (no block 25) ignored, stays at block 2, got '" .. cursor(ctx) .. "'")
    alt_digit(env, 1)
    check(cursor(ctx) == "8", "M2 2,1 (no block 21) ignored, got '" .. cursor(ctx) .. "'")
    local env2, ctx2, st2 = make_env({ blocks = 5 })
    hold(ctx2, "1")
    alt_digit(env2, 1)
    alt_digit(env2, 1)
    check(cursor(ctx2) == "4" and st2.refresh() == 1, "M2 5 blocks: 1,1 stays at block 1 and does not refresh again")
    -- 第一位就没有这一块：不动；接着按的数字和它组成的多位数也不存在，照样忽略。
    local env3, ctx3 = make_env({ blocks = 3 })
    hold(ctx3, "1")
    alt_digit(env3, 5)
    alt_digit(env3, 1)
    check(cursor(ctx3) == "", "M2 3 blocks: 5 then 1 (51) no move, got '" .. cursor(ctx3) .. "'")
end

-- M3 松开再按（前端换了按住的序号）：从第一位重新开始，1 再 1 是第 1 块，不是第 11 块。
do
    local env, ctx = make_env({ blocks = 13 })
    hold(ctx, "1")
    alt_digit(env, 1)
    hold(ctx, "")   -- 松开（Lua 没收到松开事件也一样）
    hold(ctx, "2")  -- 重新按下
    alt_digit(env, 1)
    check(cursor(ctx) == "4", "M3 re-pressed Option: 1 again -> block 1, got '" .. cursor(ctx) .. "'")
    alt_digit(env, 2)
    check(cursor(ctx) == "48", "M3 then 2 -> block 12, got '" .. cursor(ctx) .. "'")
end

-- M4 前端不写 nova_option_hold（Windows、回放）：靠 Alt_L/Alt_R 的按下、松开清缓冲；这两个键不吃。
for _, ev in ipairs({ { ALT_L, { release = true } }, { ALT_R, { alt = true } } }) do
    local env, ctx = make_env({ blocks = 13 })
    alt_digit(env, 1)
    alt_digit(env, 1)
    check(cursor(ctx) == "44", "M4 no hold property: 1,1 -> block 11")
    check(tree_keys.func(key(ev[1], ev[2]), env) == 2, "M4 alt event passes through")
    alt_digit(env, 1)
    check(cursor(ctx) == "4", "M4 after alt event 1 starts over -> block 1, got '" .. cursor(ctx) .. "'")
end

-- M5 0：不能当第一位，单按不理会、不跳、不记位，接着按的 1 仍是第一位；1、0 是第 10 块，2、0 是第 20 块。
local function digits_of(ctx) return ctx:get_property("nova_jump_digits") or "" end
do
    local env, ctx, st = make_env({ blocks = 13 })
    hold(ctx, "1")
    check(alt_digit(env, 0) == 1 and cursor(ctx) == "" and st.refresh() == 0, "M5 0 alone ignored, got '" .. cursor(ctx) .. "'")
    check(not digits_of(ctx):find("%d$"), "M5 0 alone not buffered, got '" .. digits_of(ctx) .. "'")
    alt_digit(env, 0)
    check(cursor(ctx) == "", "M5 0,0 still ignored")
    alt_digit(env, 1)
    check(cursor(ctx) == "4", "M5 0 then 1 -> block 1 (1 is the first digit), got '" .. cursor(ctx) .. "'")
    alt_digit(env, 0)
    check(cursor(ctx) == "40", "M5 (0,)1,0 -> block 10, got '" .. cursor(ctx) .. "'")
    check(digits_of(ctx) == "1:10", "M5 buffer 10, got '" .. digits_of(ctx) .. "'")
    -- 第 10 块之后的 0：100 不存在，忽略，留在第 10 块。
    alt_digit(env, 0)
    check(cursor(ctx) == "40" and digits_of(ctx) == "1:10", "M5 1,0,0 (no block 100) stays at block 10")
    -- 重新按住：1、0 直接到第 10 块。
    hold(ctx, "2")
    alt_digit(env, 1)
    check(cursor(ctx) == "4", "M5 re-pressed: 1 -> block 1")
    alt_digit(env, 0)
    check(cursor(ctx) == "40", "M5 re-pressed: 1,0 -> block 10, got '" .. cursor(ctx) .. "'")
end
-- 有焦点时按住 Option 单按 0：焦点不动，接着 1、0 照常到第 10 块。
do
    local env, ctx = make_env({ blocks = 13, focus = 5, cursor = 20 })
    hold(ctx, "1")
    alt_digit(env, 0)
    check(cursor(ctx) == "20", "M5 focus 5: 0 alone keeps focus, got '" .. cursor(ctx) .. "'")
    alt_digit(env, 1)
    alt_digit(env, 0)
    check(cursor(ctx) == "40", "M5 focus 5: 0,1,0 -> block 10, got '" .. cursor(ctx) .. "'")
end
-- 只有 9 块：1、0 的第 10 块不存在，焦点留在第 1 块，缓冲还是 1（接着按的 0 仍不成立）。
do
    local env, ctx, st = make_env({ blocks = 9 })
    hold(ctx, "1")
    alt_digit(env, 1)
    check(alt_digit(env, 0) == 1 and cursor(ctx) == "4", "M5 9 blocks: 1,0 stays at block 1, got '" .. cursor(ctx) .. "'")
    check(digits_of(ctx) == "1:1" and st.refresh() == 1, "M5 9 blocks: buffer unchanged, no extra refresh")
    -- 缓冲没变：再按 0 仍是 10（不存在）；换一次按住后 9 照常。
    alt_digit(env, 0)
    check(cursor(ctx) == "4", "M5 9 blocks: 1,0,0 stays at block 1")
    hold(ctx, "2")
    alt_digit(env, 9)
    check(cursor(ctx) == "36", "M5 9 blocks: re-pressed 9 -> block 9")
end
-- 2、0：20 块时到第 20 块；19 块时第 20 块不存在，留在第 2 块。
do
    local env, ctx = make_env({ blocks = 20 })
    hold(ctx, "1")
    alt_digit(env, 2)
    check(cursor(ctx) == "8", "M5 20 blocks: 2 -> block 2")
    alt_digit(env, 0)
    check(cursor(ctx) == "80", "M5 20 blocks: 2,0 -> block 20, got '" .. cursor(ctx) .. "'")
    local env2, ctx2 = make_env({ blocks = 19 })
    hold(ctx2, "1")
    alt_digit(env2, 2)
    alt_digit(env2, 0)
    check(cursor(ctx2) == "8", "M5 19 blocks: 2,0 (no block 20) stays at block 2, got '" .. cursor(ctx2) .. "'")
    -- 19 块：1、9 是第 19 块。
    hold(ctx2, "2")
    alt_digit(env2, 1)
    alt_digit(env2, 9)
    check(cursor(ctx2) == "76", "M5 19 blocks: 1,9 -> block 19, got '" .. cursor(ctx2) .. "'")
end
-- 5 块：1、3 的第 13 块不存在，焦点留在第 1 块（不是第 3 块）。
do
    local env, ctx = make_env({ blocks = 5 })
    hold(ctx, "1")
    alt_digit(env, 1)
    alt_digit(env, 3)
    check(cursor(ctx) == "4", "M5 5 blocks: 1,3 stays at block 1, got '" .. cursor(ctx) .. "'")
end
-- 三位数：120 块时 1、0、0 是第 100 块，1、1、2 是第 112 块，1、2、0 是第 120 块；第四位不理会。
do
    local env, ctx = make_env({ blocks = 120 })
    hold(ctx, "1")
    alt_digit(env, 1)
    alt_digit(env, 0)
    check(cursor(ctx) == "40", "M5 120 blocks: 1,0 -> block 10")
    alt_digit(env, 0)
    check(cursor(ctx) == "400", "M5 120 blocks: 1,0,0 -> block 100, got '" .. cursor(ctx) .. "'")
    alt_digit(env, 5)
    check(cursor(ctx) == "400" and digits_of(ctx) == "1:100", "M5 120 blocks: 4th digit ignored")
    for i, seq in ipairs({ { 1, 1, 2, 112 }, { 1, 2, 0, 120 } }) do
        hold(ctx, tostring(i + 1))
        for j = 1, 3 do alt_digit(env, seq[j]) end
        check(cursor(ctx) == tostring(seq[4] * 4), "M5 120 blocks: " .. seq[1] .. seq[2] .. seq[3] .. " -> block " .. seq[4] .. ", got '" .. cursor(ctx) .. "'")
    end
    -- 1、2、1 的第 121 块不存在：留在第 12 块。
    hold(ctx, "4")
    for _, d in ipairs({ 1, 2, 1 }) do alt_digit(env, d) end
    check(cursor(ctx) == "48", "M5 120 blocks: 1,2,1 (no block 121) stays at block 12, got '" .. cursor(ctx) .. "'")
end
-- 前端不写 nova_option_hold 时：0 单按同样不理会，Alt_L 松开后 0 仍不能当第一位。
do
    local env, ctx = make_env({ blocks = 13 })
    alt_digit(env, 1)
    alt_digit(env, 0)
    check(cursor(ctx) == "40", "M5 no hold property: 1,0 -> block 10")
    tree_keys.func(key(ALT_L, { release = true }), env)
    alt_digit(env, 0)
    check(cursor(ctx) == "40" and digits_of(ctx) == ":", "M5 no hold property: after release 0 alone ignored, got '" .. digits_of(ctx) .. "'")
    alt_digit(env, 3)
    check(cursor(ctx) == "12", "M5 no hold property: then 3 -> block 3")
end

-- M6 中间按了别的键（Tab、插件绑定的 Option+数字）：从第一位重新开始。
do
    local env, ctx = make_env({ blocks = 13 })
    hold(ctx, "1")
    alt_digit(env, 1)
    tree_keys.func(key(TAB), env)
    alt_digit(env, 1)
    check(cursor(ctx) == "4", "M6 Tab in between: 1 starts over -> block 1, got '" .. cursor(ctx) .. "'")
    local env2, ctx2 = make_env({ blocks = 13, keymap = true })  -- 插件把 alt+1 绑成 select_num:1
    hold(ctx2, "1")
    alt_digit(env2, 2)
    alt_digit(env2, 1)
    check((ctx2:get_property("nova_jump_digits") or "") == "", "M6 plugin-bound alt+1 resets the digits")
    alt_digit(env2, 3)
    check(cursor(ctx2) == "12", "M6 after plugin key 3 is a fresh first digit -> block 3, got '" .. cursor(ctx2) .. "'")
end

-- M7 上屏、清空输入时缓冲一定清掉（init 接的 commit/update 通知调 clear）。
do
    local env, ctx = make_env({ blocks = 13 })
    local handlers = {}
    local function notifier(name)
        return { connect = function(_, fn) handlers[name] = fn return { disconnect = function() end } end }
    end
    ctx.commit_notifier, ctx.update_notifier = notifier("commit"), notifier("update")
    env.engine.schema = { config = { get_bool = function() return true end } }
    tree_keys.init(env)
    hold(ctx, "1")
    alt_digit(env, 1)
    check((ctx:get_property("nova_jump_digits") or "") == "1:1", "M7 digits recorded with hold id, got '" .. (ctx:get_property("nova_jump_digits") or "") .. "'")
    ctx.input = ""
    handlers.update(ctx)
    check((ctx:get_property("nova_jump_digits") or "") == "", "M7 cleared when input becomes empty")
    ctx.input = string.rep("ab", 26)
    alt_digit(env, 1)
    ctx.get_commit_text = function() return "整句" end
    ctx.properties.nova_pending_prefix = ""
    handlers.commit(ctx)
    check((ctx:get_property("nova_jump_digits") or "") == "", "M7 cleared on commit")
end

for _, e in ipairs(errors) do io.stderr:write("log.error: " .. e .. "\n") end
os.execute('rm -rf "' .. tmp_root .. '"')
if failed > 0 or #errors > 0 then
    print(string.format("FAIL block-jump: passed=%d failed=%d log_errors=%d", passed, failed, #errors))
    os.exit(1)
end
print(string.format("PASS %d block-jump checks", passed))
