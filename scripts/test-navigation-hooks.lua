-- Run from nova-macos root with Lua 5.3+.
package.path = "nova-schema/lua/?.lua;" .. package.path
local root = os.tmpname()
os.remove(root)
assert(os.execute('mkdir -p "' .. root .. '/user"'))
local function write(path, text)
    local f = assert(io.open(path, "wb")); f:write(text); f:close()
end
rime_api = { get_shared_data_dir = function() return "nova-schema" end,
    get_user_data_dir = function() return root .. "/user" end }
local messages, moves, checks = {}, {}, 0
log = { info = function(text) messages[#messages + 1] = text end, error = function() end }
package.loaded.nova_navigation = {
    snapshot = function(ctx)
        if ctx.input == "" or ctx:get_option("ascii_mode") then return nil end
        return { input = ctx.input, raw = ctx.input, cursor = 0, focused = false,
            segments = { {from = 0, to = #ctx.input} } }
    end,
    move = function(ctx, position, before)
        assert(debug.gethook() == nil, "navigation must execute after sandbox debug hook is restored")
        moves[#moves + 1] = {ctx, position, before}
        return not ctx.reject_move
    end,
}
local hooks = require("nova_hooks")
local function check(value, label) checks = checks + 1; assert(value, label) end
local serial = 0
local function notifier()
    local callbacks = {}
    return {connect=function(_, fn)
        callbacks[#callbacks+1]=fn
        return {disconnect=function() end}
    end, emit=function(_, ctx) for _, fn in ipairs(callbacks) do fn(ctx) end end}
end
local function session(body, denied, capture)
    serial = serial + 1
    local dir = root .. "/plugin" .. serial
    assert(os.execute('mkdir -p "' .. dir .. '"'))
    write(dir .. "/manifest.yaml", "id: plugin" .. serial .. "\ntype: hook\n" .. (denied and "" or capture and "capabilities: [navigation, capture_keys]\n" or "capabilities: navigation\n"))
    write(dir .. "/hook.lua", body)
    local ctx = { input = "nihcabc", props = {nova_hooks = dir, nova_plugins_gen = tostring(serial), nova_navigation_trace = "1"},
        update_notifier=notifier(), commit_notifier=notifier() }
    function ctx:get_commit_text() return "" end
    function ctx:get_property(k) return self.props[k] or "" end
    function ctx:set_property(k, v) self.props[k] = v end
    function ctx:get_option(k) return self.ascii == true end
    local env = {engine = {context = ctx}}
    hooks.processor.init(env)
    return ctx, env
end
local key = {keycode = 97, modifier = 4, release = function() return false end}
local ctx, env = session([[return {on_key = function(key, ctx)
    assert(nova.navigation(ctx).raw == ctx.input)
    assert(nova.navigation({}) == nil)
    assert(not nova.move_cursor({}, 0, true))
    assert(not nova.move_cursor(ctx, -1, true))
    assert(not nova.move_cursor(ctx, 1.5, true))
    assert(not nova.move_cursor(ctx, 1, true))
    assert(nova.move_cursor(ctx, 0, true))
    assert(not nova.move_cursor(ctx, 0, true))
    return nil
end}]])
check(hooks.processor.func(key, env) == 1, "queued navigation forces accepted even when plugin returns nil")
check(#moves == 1 and moves[1][1] == ctx and moves[1][2] == 0, "exact context and target")
local failed, failed_env = session([[return {on_key = function(key, ctx)
    assert(nova.move_cursor(ctx, 0, true)); error("reject request")
end}]])
check(hooks.processor.func(key, failed_env) == 2 and #moves == 1, "failed callback discards navigation")
local rejected, rejected_env = session([[return {on_key = function(key, ctx)
    assert(nova.move_cursor(ctx, 0, true))
    return true
end}]])
rejected.reject_move = true
local result = hooks.processor.func(key, rejected_env)
check(#moves == 2 and moves[2][1] == rejected, "queued move attempted once")
check(result == 0, "failed move must override true with kRejected, got " .. tostring(result))
local stale, stale_env = session([[return {on_key = function(key, ctx)
    assert(nova.move_cursor(ctx, 0, true))
    assert(nova.commit_text("x"))
    return 1
end}]])
function stale_env.engine:commit_text() stale.input = "changed" end
check(hooks.processor.func(key, stale_env) == 0 and #moves == 2, "stale request rejects without moving")
local _, denied = session([[return {on_key = function(key, ctx)
    assert(not nova.navigation(ctx) and not nova.move_cursor(ctx, 0))
    assert(not nova.capture_keys and not nova.trace)
    return 1
end}]], true)
check(hooks.processor.func(key, denied) == 1, "navigation requires capability")
-- 只在声明两种权限、回调正常结束且当前会话仍匹配时交付快捷键。
local capture = require("nova_capture")
for _, options in ipairs({
    {modifier=12,scope=0,mask=1}, {modifier=4,scope=2,mask=1},
    {modifier=8,scope=1,mask=-1}, {modifier=4,scope=0,mask=0x4000000},
    {modifier=4,scope=0,mask=1.5}, {modifier=4,scope=0,mask=1,hook=true},
}) do check(capture.request(options) == nil, "reject invalid declaration") end
local sessions = require("nova_navigation_session")
local function filter(e)
    hooks.filter.func({iter=function() return function() return nil end end}, e)
end
local function captured(after)
    local c, e = session([[
        return {on_filter=function(_,ctx)
            assert(not nova.capture_keys({}, nil))
            assert(nova.capture_keys(ctx, {modifier=4,scope=0,mask=1}))
    ]] .. after .. [[
        end, on_key=function(k,ctx)
            assert(not nova.capture_keys(ctx,nil))
            return nova.move_cursor(ctx,0,true)
        end}
    ]], false, true)
    sessions.attach(c, "tree", e)
    filter(e)
    return c, e
end
local cancelled = captured("assert(nova.capture_keys(ctx,nil))")
check(cancelled:get_property("nova_key_capture") == "", "cancel within callback")
local broken = captured("error('cancel')")
check(broken:get_property("nova_key_capture") == "", "failed filter cannot publish")
local main, owner = captured("")
check(main:get_property("nova_key_capture") == ":4a:", "exact host mask")
local before = #moves
for _, k in ipairs({
    {keycode=98, modifier=4}, {keycode=97,modifier=8}, {keycode=97,modifier=5},
    {keycode=97, modifier=4,release=function() return true end},
    {keycode=97,modifier=0}, {keycode=97, modifier=12}
}) do check(hooks.processor.func(k,owner)==2 and #moves==before,"unmatched key falls through") end
local other = {input=main.input, props={nova_hooks=main.props.nova_hooks,nova_plugins_gen=main.props.nova_plugins_gen}}
setmetatable(other, {__index=main})
local otherenv = {engine={context=other}}
sessions.attach(other,"tree",otherenv)
check(hooks.processor.func(key,otherenv)==2 and #moves==before,"no cross-session capture")
check(hooks.processor.func(key,owner)==1 and #moves==before+1,"registered letter delivered once")
main.input = "changed"
check(hooks.processor.func(key,owner)==2 and main.props.nova_key_capture=="","stale input expires")
filter(owner)
main.ascii = true
check(hooks.processor.func(key,owner)==2 and main.props.nova_key_capture=="","ASCII mode expires")
main.ascii = false
filter(owner)
main.props.nova_tree = "different"
check(hooks.processor.func(key,owner)==2 and main.props.nova_key_capture=="","stale tree expires")
filter(owner)
main.props.nova_hooks = ""
check(hooks.processor.func(key,owner)==2 and main.props.nova_key_capture=="","disabled plugin expires")
os.execute('rm -rf "' .. root .. '"')
print("PASS " .. checks .. " navigation hook transaction checks")
