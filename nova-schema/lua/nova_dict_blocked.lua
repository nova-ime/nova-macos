-- nova_dict_blocked -- 词库插件屏蔽记录（Shift+Delete 删词库词条用）。
--
-- 用户目录下的 nova_dict_blocked.txt，UTF-8 TSV，每行：`词<Tab>空格分隔全拼`（如 `切词器	qie ci qi`）。
-- 独立于词库插件目录存放：词库更新/重装时自动排除已屏蔽词条；误删时删掉对应行（或整个文件）即可还原。
-- 仅作用于外部词库插件（nova_dicts），绝不触碰内置主词库 nova_wx 与主解码图。
-- 文件读写沿用 nova_store：隔 2 秒重读（支持手动编辑后热恢复）、先写临时文件再改名。
local store = require("nova_store")
local M = {}

local FILE = "nova_dict_blocked.txt"
local CHECK_SECONDS = 2
local MAX_ENTRIES = 10000
local MAX_SYLLABLES = 6

local py2zrm = nil
local zrm2py = nil
local blocked_set = {}
local count = 0
local generation = 0

local function find_file(name)
    for _, dir in ipairs({ rime_api.get_user_data_dir(), rime_api.get_shared_data_dir() }) do
        if dir and dir ~= "" then
            local f = io.open(dir .. "/" .. name, "r")
            if f then f:close() return dir .. "/" .. name end
        end
    end
end

local function load_pinyin_maps()
    if py2zrm and zrm2py then return py2zrm, zrm2py end
    py2zrm, zrm2py = {}, {}
    local best_freq = {}
    local path = find_file("nova_quanpin.txt")
    if not path then return py2zrm, zrm2py end
    for line in io.lines(path) do
        local py, zrm, freq = line:match("^s\t(%S+)\t(%S+)\t?(%d*)")
        if py and zrm then
            py2zrm[py] = zrm
            local f = tonumber(freq) or 0
            if not zrm2py[zrm] or f > (best_freq[zrm] or -1) then
                zrm2py[zrm] = py
                best_freq[zrm] = f
            end
        end
    end
    return py2zrm, zrm2py
end

local function key_of(code, word)
    return code .. "\t" .. word
end

local function valid_word(word)
    return type(word) == "string" and word ~= "" and not word:find("[\0-\31\127]")
end

local function pinyin_to_code(py)
    if type(py) ~= "string" then return nil, nil end
    local p2z = load_pinyin_maps()
    local codes, norm = {}, {}
    local n = 0
    for syl in py:lower():gmatch("%S+") do
        n = n + 1
        if n > MAX_SYLLABLES then return nil, nil end
        local z = p2z[syl]
        if not z then return nil, nil end
        codes[n] = z
        norm[n] = syl
    end
    if n == 0 then return nil, nil end
    return table.concat(codes), table.concat(norm, " ")
end

local function code_to_pinyin(code)
    if type(code) ~= "string" or #code < 2 or #code > MAX_SYLLABLES * 2
        or #code % 2 ~= 0 or not code:match("^%l+$") then
        return nil
    end
    local _, z2p = load_pinyin_maps()
    local parts = {}
    for i = 1, #code, 2 do
        local py = z2p[code:sub(i, i + 1)]
        if not py then return nil end
        parts[#parts + 1] = py
    end
    return table.concat(parts, " ")
end

local file = store.new({
    name = FILE,
    check_seconds = CHECK_SECONDS,
    max_entries = MAX_ENTRIES,
    parse = function(line)
        line = line:gsub("^\xef\xbb\xbf", "")
        if line == "" or line:sub(1, 1) == "#" then return nil end
        local word, py = line:match("^([^\t]+)\t([^\t\r\n]+)")
        if not word or not py or not valid_word(word) then return nil end
        local code, norm_py = pinyin_to_code(py)
        if not code then return nil end
        return { word = word, py = norm_py, code = code, key = key_of(code, word) }
    end,
    format = function(entry)
        return entry.word .. "\t" .. entry.py
    end,
    key = function(entry) return entry.key end,
    keep = "last",
})

local function reindex()
    blocked_set, count = {}, 0
    for _, entry in ipairs(file.entries) do
        blocked_set[entry.key] = true
        count = count + 1
    end
    generation = generation + 1
end

local function load(force)
    if file:load(force) then
        reindex()
        return true
    end
    return false
end

local function save()
    file:save()
    reindex()
end

-- 隔几秒检查文件是否被手动修改（如删行还原）；内容变化时重建索引并返回 true。
function M.refresh()
    return load(false)
end

-- 强制立刻重读文件（供测试或主动重载用）。
function M.reload()
    return load(true)
end

function M.generation()
    return generation
end

function M.has_any()
    return count > 0
end

function M.is_blocked(code, word)
    if count == 0 or not code or not word then return false end
    return blocked_set[key_of(code, word)] == true
end

-- 按内部自然码 + 词条写入屏蔽记录（文件里落盘为人类可读的空格全拼）。已存在时返回 false。
function M.block_code(code, word)
    if not valid_word(word) then return false end
    local py = code_to_pinyin(code)
    if not py then return false end
    load(false)
    local key = key_of(code, word)
    if blocked_set[key] then return false end
    file.entries[#file.entries + 1] = { word = word, py = py, code = code, key = key }
    save()
    return true
end

-- 从屏蔽记录中移除（还原用）。删到了返回 true，没有时不写文件。
function M.unblock_code(code, word)
    if not code or not word then return false end
    load(false)
    local key = key_of(code, word)
    if not blocked_set[key] then return false end
    for i = #file.entries, 1, -1 do
        if file.entries[i].key == key then
            table.remove(file.entries, i)
        end
    end
    save()
    return true
end

return M
