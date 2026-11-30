-- nova_en_dict -- 全拼模式下直接打英文单词（开关 quanpin_english，设置 → 选项里打开，默认关）。
--
-- nova_quanpin 把打的拼音改写成自然码双拼（ctx.input），英文词库查不到；但它把用户真正按下的
-- 字母写在 nova_qp_raw 里。这里拿原始字母查英文词库，整串正好是一个英文词时出英文候选，
-- 不用任何前缀：
--   iphone  -> iPhone（中文候选照常在后面）
--   github  -> GitHub
--   nihao   -> 不是英文词，只出中文
-- 首选是英文时，nova_sentences 不出词块树，按普通列表显示。
--
-- 词库是雾凇拼音（rime-ice，GPL-3.0）的英文词表 dicts/rime_ice.en*.dict.yaml，第一次用到时载入。

local M = {}
local entries = nil

local FILES = { "dicts/rime_ice.en.dict.yaml", "dicts/rime_ice.en_ext.dict.yaml" }

local function find_file(name)
    for _, dir in ipairs({ rime_api.get_user_data_dir(), rime_api.get_shared_data_dir() }) do
        local f = io.open(dir .. "/" .. name, "r")
        if f then f:close() return dir .. "/" .. name end
    end
end

local function load()
    if entries then return entries end
    entries = {}
    for _, file in ipairs(FILES) do
        local path = find_file(file)
        if not path then
            log.error("nova_en_dict: " .. file .. " not found")
        else
            local body = false
            for line in io.lines(path) do
                -- YAML 头（--- 到 ...）之后才是词条。
                if not body then
                    body = line == "..."
                -- 跳过注释：词库里有 `# de\tde` 这类注释掉的短词。
                elseif line:sub(1, 1) ~= "#" then
                    -- 第三列权重可有可无（en_ext 里有 `Windows\tWindows\t999`）。
                    local word, code = line:match("^([^\t]+)\t([^\t]+)$")
                    if not word then word, code = line:match("^([^\t]+)\t([^\t]+)\t%d+$") end
                    if word and code then
                        local k = code:lower()
                        local list = entries[k]
                        if not list then list = {}; entries[k] = list end
                        local seen = false
                        for _, w in ipairs(list) do
                            if w == word then seen = true break end
                        end
                        if not seen then list[#list + 1] = word end
                    end
                end
            end
        end
    end
    return entries
end

-- 原始字母是否为词库里的英文词（大小写不敏感），是时返回所有写法。
function M.match(raw)
    if not raw or raw == "" then return nil end
    local k = raw:lower()
    if not k:match("^[a-z][a-z'%-]*$") then return nil end
    local list = load()[k]
    if not list or #list == 0 then return nil end
    return list
end

function M.func(input, seg, env)
    if not seg:has_tag("abc") then return end
    local ctx = env.engine.context
    if not ctx:get_option("quanpin") or not ctx:get_option("quanpin_english") then return end
    -- 只认整段输入：英文和拼音混在一段里时不出（切分归 nova_quanpin 管）。
    if seg.start ~= 0 or seg._end ~= #ctx.input then return end
    local list = M.match(ctx:get_property("nova_qp_raw") or "")
    if not list then return end
    for _, word in ipairs(list) do
        local cand = Candidate("nova_en", seg.start, seg._end, word, "")
        cand.quality = 1000
        yield(cand)
    end
end

return M
