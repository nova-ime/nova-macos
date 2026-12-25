-- 全拼旁路。顶点是原串字节位置，边为 [from, to)，[sound_end, to) 是辅码。
-- 手打隔音符只在边之间跳过，不占编码位置。图不持有引擎或会话。
local M = {}

function M.new(raw, codes, aliases)
    if type(raw) ~= "string" or #raw > 32 or not raw:match("^[a-z][a-z']*$")
        or raw:sub(-1) == "'" or raw:find("''", 1, true) then return nil end
    local graph = { raw = raw, edges = {} }
    -- 按需建边，局部重切只访问原音节附近的顶点。
    function graph:at(pos)
        if self.edges[pos] then return self.edges[pos] end
        local out = {}
        self.edges[pos] = out
        for j = pos + 1, math.min(#raw, pos + 6) do
            if raw:sub(j, j) == "'" then break end
            local s = raw:sub(pos + 1, j)
            local code = codes[aliases[s] or s]
            if code then
                out[#out + 1] = { from = pos, sound_end = j, to = j, code = code }
            end
        end
        return out
    end
    return graph
end

-- 为已有拆音备选投影两条相接的边。顺序与按原串从左向右尝试切点一致。
function M.pairs(g, from, to, visit)
    for _, a in ipairs(g:at(from)) do
        if a.to >= to then break end
        for _, b in ipairs(g:at(a.to)) do
            if b.to == to then visit(a.code .. b.code); break end
        end
    end
end

-- 仅供只读实验钩子。先枚举无辅码路径，再枚举恰好一处 1–2 键辅码。
-- 限制每一路径的深度、每轮扩展次数，避免长串短音节造成指数爆炸。
function M.paths(g, with_aux, visit, target)
    local raw, path, budget = g.raw, {}, 96
    local function walk(pos, query, reading, used)
        if budget <= 0 or (target and target:sub(1, #reading) ~= reading) then return end
        budget = budget - 1
        if pos == #raw then
            if used == with_aux and visit(query, reading, path) then budget = 0 end
            return
        end
        if #path >= 5 then return end
        if raw:sub(pos + 1, pos + 1) == "'" then pos = pos + 1 end
        local edges = g:at(pos)
        for i = #edges, 1, -1 do
            local edge = edges[i]
            for n = 0, (with_aux and not used) and 2 or 0 do
                local last = edge.to + n
                local aux = raw:sub(edge.to + 1, last)
                if last > #raw or aux:find("'", 1, true) then break end
                path[#path + 1] = n == 0 and edge or {
                    from = pos, sound_end = edge.to, to = last, code = edge.code, aux = aux }
                walk(last, query .. edge.code .. aux:upper(), reading .. edge.code, used or n > 0)
                path[#path] = nil
                if budget <= 0 then return end
            end
        end
    end
    walk(0, "", "", false)
end

-- 主路径直接取自分词器，包括双拼转码、别名、简拼和手动辅助码，不反推拼写。
-- 每条边另存引擎编码区间；未完成的尾段交给原来的显示边界。
function M.primary(units)
    local path, raw, code, attach = {}, 0, 0, false
    for _, u in ipairs(units) do
        local last, stop = raw + #u.raw, code + #u.code
        if u.kind == "s" or u.kind == "j" then
            path[#path+1] = { from = raw, sound_end = last, to = last, code = u.code,
                code_from = code, code_to = stop }
            attach = u.kind == "s"
        elseif u.kind == "a" and attach then
            local edge = path[#path]
            edge.to, edge.code_to = last, stop
            edge.aux = (edge.aux or "") .. u.raw
        elseif u.kind == "d" then
            attach = false
        else
            return nil
        end
        raw, code = last, stop
    end
    return #path > 0 and path or nil
end

-- 只解析用户已经明确高亮的整段读音，不因候选列表里出现另一条路径就改变跳转点。
function M.resolve(g, reading, with_aux)
    if not g then return nil end
    local selected
    M.paths(g, with_aux, function(_, code, path)
        if code ~= reading then return end
        selected = {table.unpack(path)}
        return true
    end, reading)
    return selected
end

return M
