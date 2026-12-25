-- nova_dicts -- 词库插件（type: dict，docs/plugins.md）。
--
-- 会话属性 nova_dicts 列出当前启用的词库插件目录（每行一个，以 / 结尾）。
-- 每个插件含 words.tsv：每行 `词<Tab>空格分隔全拼[<Tab>权重]`（ü 写成 v）。
-- 加载时按 nova_quanpin.txt 把全拼转成 Nova 内部自然码，供 nova_sentences.lua 与 nova_pairs_filter.lua 使用；
-- 任何打法（全拼、自然码、小鹤、微软、搜狗及其他双拼插件）共用同一份词库插件，开关即时生效，无需重新编译主词库。
--
-- 出词方式（plugin_settings/<id>.tsv 的 boost 键，缺省 false；兼容旧版 priority=boost）：
--   - 默认（false / fallback）：仅作备选（0 抢词），不进入整句 beam / LM 重排 / 分词粘连；
--     在聚焦/单块备选与翻页列表可见，手选一次即写入当前 App 个人记忆按需提权。
--   - 优先出词（true / boost）：手动开启，参与首句解码（适合个人小词库、专名/术语表，仍受主词库高频词保护）。

local blocked = require("nova_dict_blocked")

local M = {}

local MAX_PER_CODE = 20
local MAX_WORD_SYLLABLES = 6  -- 与 nova_sentences.lua 一致；更长的词条在解码时查不到，加载时跳过省内存
local DEFAULT_WEIGHT = 100
local py2zrm = nil
local loaded_stamp = nil
local generation = 0
-- by_code[code] 紧凑存储：
--   - 仅 1 条默认权重(100)的 fallback 词时直接存字符串 word（大词库 >90% 编码零 table 分配）；
--   - 多条词 / 含 boost 词 / 非默认权重时存 { { word, weight, is_boost }, ... }（boost 在前、fallback 在后）。
local by_code = {}
local boost_by_code = {}
local word_set = {}
local boost_word_set = {}
local has_words = false
local has_boost = false
local has_fallback = false

local function find_file(name)
    for _, dir in ipairs({ rime_api.get_user_data_dir(), rime_api.get_shared_data_dir() }) do
        local f = io.open(dir .. "/" .. name, "r")
        if f then f:close() return dir .. "/" .. name end
    end
end

local function user_root_dir(ctx)
    local prop = ctx and ctx.get_property and (ctx:get_property("nova_user_lua_dir") or "") or ""
    if prop ~= "" then
        return prop:match("[/\\]$") and prop or (prop .. "/")
    end
    if rime_api and rime_api.get_user_data_dir then
        local d = rime_api.get_user_data_dir() or ""
        if d ~= "" then
            return d:match("[/\\]$") and d or (d .. "/")
        end
    end
    return nil
end

local function load_pinyin_map()
    if py2zrm then return py2zrm end
    py2zrm = {}
    local path = find_file("nova_quanpin.txt")
    if not path then return py2zrm end
    for line in io.lines(path) do
        local py, zrm = line:match("^s\t(%S+)\t(%S+)")
        if py and zrm then py2zrm[py] = zrm end
    end
    return py2zrm
end

local function is_en_dict(dir)
    local mf = io.open(dir .. "manifest.yaml", "rb")
    if not mf then return false end
    local text = mf:read("a") or ""
    mf:close()
    for line in text:gsub("\r", ""):gmatch("[^\n]+") do
        local lang = line:match("^lang:%s*['\"]?([%w_-]+)['\"]?")
        if lang then return lang == "en" end
    end
    return false
end

-- 读取是否手动开启「优先出词」：优先认 boost=true/1/false/0，兼容旧版 priority=boost。
local function read_boost_setting(dir, uroot)
    if not uroot then return false end
    local id = dir:match("([^/\\]+)[/\\]?$")
    if not id or id == "" then return false end
    local f = io.open(uroot .. "plugin_settings/" .. id .. ".tsv", "rb")
    if not f then return false end
    local text = f:read("a") or ""
    f:close()
    local explicit, legacy = nil, false
    for line in text:gsub("\r", ""):gmatch("[^\n]+") do
        local k, v = line:match("^([^\t]+)\t(.*)$")
        if k == "boost" then
            explicit = (v == "true" or v == "1")
        elseif k == "priority" and v == "boost" then
            legacy = true
        end
    end
    if explicit ~= nil then return explicit end
    return legacy
end

local function load_dir(dir, uroot, merged)
    if is_en_dict(dir) then return end
    local path = dir .. "words.tsv"
    local is_boost = read_boost_setting(dir, uroot)
    local f = io.open(path, "r")
    if not f then return end
    local map = load_pinyin_map()
    local parts = {}
    for line in f:lines() do
        if line ~= "" and line:sub(1, 1) ~= "#" then
            local word, py, w = line:match("^([^\t]+)\t([^\t\r\n]+)\t?(%d*)")
            if word and py then
                local n, ok = 0, true
                for syl in py:gmatch("%S+") do
                    n = n + 1
                    if n > MAX_WORD_SYLLABLES then ok = false; break end
                    local code = map[syl]
                    if not code then ok = false; break end
                    parts[n] = code
                end
                if ok and n > 0 then
                    local key = table.concat(parts, "", 1, n)
                    if not blocked.is_blocked(key, word) then
                        local weight = tonumber(w) or DEFAULT_WEIGHT
                        local cur = merged[key]
                        if cur == nil then
                            if not is_boost and weight == DEFAULT_WEIGHT then
                                merged[key] = word
                            else
                                merged[key] = { [word] = { weight, is_boost } }
                            end
                        elseif type(cur) == "string" then
                            if cur == word then
                                if is_boost or weight > DEFAULT_WEIGHT then
                                    merged[key] = { [word] = { math.max(weight, DEFAULT_WEIGHT), is_boost } }
                                end
                            else
                                merged[key] = {
                                    [cur] = { DEFAULT_WEIGHT, false },
                                    [word] = { weight, is_boost },
                                }
                            end
                        else
                            local entry = cur[word]
                            if not entry then
                                cur[word] = { weight, is_boost }
                            else
                                if weight > entry[1] then entry[1] = weight end
                                if is_boost then entry[2] = true end
                            end
                        end
                    end
                end
            end
        end
    end
    f:close()
end

-- 同步当前启用的词库插件；列表、屏蔽表、用户目录或代数变化时重载并返回 true。
function M.sync(ctx)
    blocked.refresh()
    local dirs = ctx:get_property("nova_dicts") or ""
    local gen = ctx:get_property("nova_plugins_gen") or ""
    local uroot = user_root_dir(ctx)
    local stamp = gen .. "\n" .. tostring(blocked.generation()) .. "\n" .. (uroot or "") .. "\n" .. dirs
    if stamp == loaded_stamp then return false end
    loaded_stamp = stamp
    generation = generation + 1
    by_code = {}
    boost_by_code = {}
    word_set = {}
    boost_word_set = {}
    has_words = false
    has_boost = false
    has_fallback = false
    if dirs == "" then return true end
    local merged = {}
    for dir in dirs:gmatch("[^\r\n]+") do
        if dir ~= "" then load_dir(dir, uroot, merged) end
    end
    for code, slot in pairs(merged) do
        if type(slot) == "string" then
            by_code[code] = slot
            word_set[slot] = true
            has_words = true
            has_fallback = true
        else
            local list = {}
            for word, info in pairs(slot) do
                list[#list + 1] = { word, info[1], info[2] }
                word_set[word] = true
                if info[2] then boost_word_set[word] = true end
            end
            table.sort(list, function(a, b)
                if a[3] ~= b[3] then return a[3] end
                if a[2] ~= b[2] then return a[2] > b[2] end
                return a[1] < b[1]
            end)
            while #list > MAX_PER_CODE do table.remove(list) end
            if #list == 1 and not list[1][3] and list[1][2] == DEFAULT_WEIGHT then
                by_code[code] = list[1][1]
                has_words = true
                has_fallback = true
            else
                by_code[code] = list
                has_words = true
                if list[1][3] then
                    local blist = {}
                    for _, item in ipairs(list) do
                        if not item[3] then break end
                        blist[#blist + 1] = item
                    end
                    boost_by_code[code] = blist
                    has_boost = true
                end
                if not list[#list][3] then
                    has_fallback = true
                end
            end
        end
    end
    return true
end

function M.has_any()
    return has_words
end

function M.has_boost()
    return has_boost
end

function M.has_fallback()
    return has_fallback
end

function M.lookup(code)
    if not has_words then return nil end
    local v = by_code[code]
    if not v then return nil end
    if type(v) == "string" then return { { v, DEFAULT_WEIGHT, false } } end
    return v
end

function M.lookup_boost(code)
    return has_boost and boost_by_code[code] or nil
end

function M.has_entry(code, word)
    if not has_words or not code or not word then return false end
    local v = by_code[code]
    if not v then return false end
    if type(v) == "string" then return v == word end
    for _, item in ipairs(v) do
        if item[1] == word then return true end
    end
    return false
end

function M.has_word(word)
    return has_words and word_set[word] == true or false
end

function M.has_boost_word(word)
    return has_boost and boost_word_set[word] == true or false
end

local function matches_in(table_by_code, tokens, max_len, from, to)
    local lim = max_len or MAX_WORD_SYLLABLES
    local lo, hi = from or 1, to or #tokens
    for i = lo, hi do
        local zrm = ""
        for j = i, math.min(hi, i + lim - 1) do
            local t = tokens[j]
            if #t < 2 or not t:sub(1, 2):match("^[a-z][a-z]$") then break end
            zrm = zrm .. t:sub(1, 2)
            if table_by_code[zrm] then return true end
        end
    end
    return false
end

-- tokens[from..to] 中是否有任意连续音节段命中词库插件。
function M.matches_tokens(tokens, max_len, from, to)
    if not has_words then return false end
    return matches_in(by_code, tokens, max_len, from, to)
end

-- tokens[from..to] 中是否有任意连续音节段命中 boost（优先出词）词库插件。
function M.matches_boost_tokens(tokens, max_len, from, to)
    if not has_boost then return false end
    return matches_in(boost_by_code, tokens, max_len, from, to)
end

-- tokens[from..to] 中是否有任意连续音节段命中 fallback（仅备选）词库插件。
function M.matches_fallback_tokens(tokens, max_len, from, to)
    if not has_fallback then return false end
    local lim = max_len or MAX_WORD_SYLLABLES
    local lo, hi = from or 1, to or #tokens
    for i = lo, hi do
        local zrm = ""
        for j = i, math.min(hi, i + lim - 1) do
            local t = tokens[j]
            if #t < 2 or not t:sub(1, 2):match("^[a-z][a-z]$") then break end
            zrm = zrm .. t:sub(1, 2)
            local v = by_code[zrm]
            if v and (type(v) == "string" or (v[#v] and not v[#v][3])) then return true end
        end
    end
    return false
end

function M.generation()
    return generation
end

-- 屏蔽当前词库插件中的指定「编码 + 词条」，写入 nova_dict_blocked.txt 并立即重载生效。
-- 仅对当前已加载词库插件中存在的词条生效，不触碰内置主词库。
function M.block(ctx, code, word)
    if ctx then M.sync(ctx) end
    if not M.has_entry(code, word) then return false end
    if not blocked.block_code(code, word) then return false end
    if ctx then M.sync(ctx) end
    return true
end

M.MAX_WORD_SYLLABLES = MAX_WORD_SYLLABLES

return M
