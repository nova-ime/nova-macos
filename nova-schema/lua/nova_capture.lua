-- 仅匹配输入法当前会话已经收到的组合键。宿主只用公开的键名集合归一化大小写，
-- 不负责决定是否吞键。有效期从本次过滤结束到下次过滤、上屏或会话失效。
local sessions = require("nova_navigation_session")
local M = {}
local active = setmetatable({}, { __mode = "k" })
local function owner(ctx) return sessions.lookup(ctx, "tree") end

local function publish(ctx, keys)
    if (ctx:get_property("nova_key_capture") or "") ~= keys then
        ctx:set_property("nova_key_capture", keys)
    end
end

function M.clear(ctx)
    local slot = owner(ctx)
    if slot then active[slot] = nil end
    publish(ctx, "")
end

-- 在沙盒回调内只复制经检查的标量；不保留插件提供的表或运行其元方法。
function M.request(options)
    if options == nil then return false end
    if type(options) ~= "table" or getmetatable(options) ~= nil then return nil end
    local mod, scope, mask = options.modifier, options.scope, options.mask
    if (mod ~= 4 and mod ~= 8) or (scope ~= 0 and scope ~= 1)
        or type(mask) ~= "number" or mask < 0 or mask > 0x3ffffff or mask ~= math.floor(mask)
        or (options.hook ~= nil and options.hook ~= false) then return nil end
    return {modifier = mod, mask = scope == 1 and 0x3ffffff or math.tointeger(mask)}
end

function M.finish(ctx, requests, state, stamp)
    local slot = owner(ctx)
    if not slot or not state or not requests or ctx:get_property("nova_learn_off") == "1" then
        M.clear(ctx)
        return
    end
    local keys, matches = {}, {}
    for _, r in ipairs(requests) do
        if not r.plugin.disabled and r.raw == state.raw and r.input == state.input then
            for bit = 0, 25 do
                if r.mask & (1 << bit) ~= 0 then
                    local id = r.modifier .. string.char(97 + bit)
                    if not matches[id] then
                        matches[id] = r.plugin
                        keys[#keys+1] = id
                    end
                end
            end
        end
    end
    if #keys == 0 then M.clear(ctx); return end
    active[slot] = {matches = matches, input = state.input, raw = state.raw, stamp = stamp,
        tree = ctx:get_property("nova_tree")}
    publish(ctx, ":" .. table.concat(keys, ":") .. ":")
end

function M.match(ctx, key, stamp, navigation)
    local slot = owner(ctx)
    local live = slot and active[slot]
    if not live then return nil end
    if live.stamp ~= stamp or live.input ~= ctx.input or ctx:get_option("ascii_mode")
        or ctx:get_property("nova_learn_off") == "1" then M.clear(ctx); return nil end
    local mod, code = key.modifier, key.keycode
    if (mod ~= 4 and mod ~= 8) or not code or code < 97 or code > 122
        or (key.release and key:release()) then return nil end
    local plugin = live.matches[mod .. string.char(code)]
    if not plugin then return nil end
    local state = navigation().snapshot(ctx)
    if plugin.disabled or not state or state.raw ~= live.raw or live.tree ~= ctx:get_property("nova_tree") then
        M.clear(ctx)
        return nil
    end
    return plugin
end

return M
