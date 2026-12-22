-- 音节边界。分词器输出用单引号分隔的内部音节，每段前两键是自然码，
-- 后面零至两键是这个字的辅助码；简拼的第二键仍是 V，不带辅助码。
-- 例如「你」带 re 辅助码再打「好」是 nire'hk，三个音节「你热好」是 ni're'hk。
-- 分隔符只在这份记录里，不占引擎输入、词块或学词编码的字节位置。
local M = {}

-- 原始按键的分词结果已区分音节、辅助码和手打的隔音符，无须再从连续字母猜。
-- 未完成音节、错键、符号走既有的待定和纠错路径，不能当成完整的读音。
function M.mark(units)
    local parts, attach = {}, false
    for _, unit in ipairs(units) do
        if unit.kind == "s" or unit.kind == "j" then
            parts[#parts + 1] = unit.code
            attach = unit.kind == "s"
        elseif unit.kind == "d" then
            attach = false
        elseif unit.kind == "a" and attach and #parts[#parts] < 4 then
            parts[#parts] = parts[#parts] .. unit.code:lower()
        else
            return ""
        end
    end
    return table.concat(parts, "'")
end

-- 没有边界记录的原生双拼、局部重查、编辑和学词共用这一套紧凑编码规则。
function M.token(input, pos)
    return input:match("^[a-z][a-z][A-Z]?[A-Z]?", pos) or input:match("^[a-z]V", pos)
end

-- 整段拆音查词只用完整双拼，每个字恰好两键。
function M.mark_pairs(code)
    local parts = {}
    for pair in code:gmatch("[a-z][a-z]") do parts[#parts + 1] = pair end
    if table.concat(parts) ~= code then return nil end
    return table.concat(parts, "'")
end

-- 只解析分词器提供的边界记录，不直接解析用户的原始按键。大小写只在已知的辅助码位置归一化。
-- 对照本次引擎输入，防止复用上一键、其他段或另一种切分的边界。
function M.tokens(marked, expected)
    if not marked or marked == "" then return nil end
    local tokens = {}
    for part in (marked .. "'"):gmatch("([^']*)'") do
        local code = part:sub(1, 2) .. part:sub(3):upper()
        if M.token(code, 1) ~= code then return nil end
        tokens[#tokens + 1] = code
    end
    if expected and table.concat(tokens) ~= expected then return nil end
    return tokens
end

-- 词块坐标始终是紧凑编码上的半开区间 [from, to)，辅助码归前字。
function M.offsets(tokens)
    local offsets, at = {}, 0
    for i, token in ipairs(tokens) do
        offsets[i] = at
        at = at + #token
    end
    return offsets
end

function M.ranges(input)
    local ranges, pos = {}, 1
    while pos <= #input do
        local token = M.token(input, pos)
        if not token then break end
        ranges[#ranges + 1] = { pos - 1, pos - 1 + #token }
        pos = pos + #token
    end
    return ranges
end

return M
