-- librime-lua Context wrappers have neither stable identity nor __eq.
-- A host-only context property binds component envs without retaining engines.
local M = {}
local PROPERTY = "nova_navigation_session"
local serial, sessions = 0, {}
local owners = setmetatable({}, { __mode = "k" })

function M.canonical_session(ctx)
    local token = ctx and ctx:get_property(PROPERTY) or ""
    local slots = sessions[token]
    if slots and next(slots) then return token end
    return nil
end

function M.attach(ctx, kind, env)
    for token, slots in pairs(sessions) do
        if not next(slots) then sessions[token] = nil end
    end
    local token = M.canonical_session(ctx)
    if not token then
        serial = serial + 1
        token = "nova-navigation-" .. serial
        sessions[token] = setmetatable({}, { __mode = "v" })
        ctx:set_property(PROPERTY, token)
    end
    sessions[token][kind] = env
    owners[env] = token
    return token
end

function M.lookup(ctx, kind)
    local token = M.canonical_session(ctx)
    return token and sessions[token][kind] or nil
end

function M.release(ctx, kind, env)
    local token = owners[env]
    local slots = token and sessions[token]
    if not slots or slots[kind] ~= env then return end
    slots[kind], owners[env] = nil, nil
    if not next(slots) then
        sessions[token] = nil
        if ctx:get_property(PROPERTY) == token then ctx:set_property(PROPERTY, "") end
    end
end

return M
