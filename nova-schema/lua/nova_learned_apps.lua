-- nova_learned_apps -- 学到的词在哪个 App 里选过：同一个词在当前 App 里手动选得多，排序时多加一点分。
-- 只是 nova_learned 的附加信息，不单独决定学不学一个词：词还是记在 nova_learned.txt，这里只多记一份
-- 「App、编码、文字、次数、时间」。nova_learned.txt 的格式不动（旧版只认 5 列，加列会让降级的用户整行丢掉）。
-- 用户目录下的 nova_learned_apps.txt，每行：
--   App<Tab>编码<Tab>文字<Tab>次数<Tab>时间
-- App 是前端设的 nova_lm_app（macOS 是 Bundle ID）。时间是最近一次在这个 App 里手动选它的时刻（os.time()，秒）。
-- 次数是 0 表示在这个 App 里被退回过（换成了别的词）：这个 App 里按被退回排，别的 App 不受影响；
-- 在这个 App 里再手动选它时从 1 重新数。
-- 条目按最近一次选的先后排，最早的在前；超过上限丢最早的。同一个 App、编码、文字只留一行。
-- 删词（remove）时删掉所有 App 里的这一条。
-- 上屏后紧跟退格时，和 nova_learned 一起撤销，见 nova_undo。
-- 加分见 bonus：ln(1 + 次数) × APP_SCALE，最多 APP_CAP，单位和 nova_sentences 的偏好分一样（每多选一次 +1）。
local store = require("nova_store")
local undo = require("nova_undo")
local M = {}

local FILE = "nova_learned_apps.txt"
local CHECK_SECONDS = 3
local MAX_ENTRIES = 5000
local APP_SCALE = 0.85
local APP_CAP = 3.4

local by_key = {}       -- `App<Tab>编码<Tab>文字` → 次数
local count = 0
local generation = 0

local function key_of(app, code, text)
    return app .. "\t" .. code .. "\t" .. text
end

local function valid(app, code, text)
    return type(app) == "string" and app ~= "" and not app:find("[%c]")
        and type(code) == "string" and code:match("^%l+$") ~= nil
        and type(text) == "string" and text ~= "" and not text:find("[%c]")
end

local file = store.new({
    name = FILE,
    check_seconds = CHECK_SECONDS,
    max_entries = MAX_ENTRIES,
    parse = function(line)
        local app, code, text, picks, time = line:match("^([^\t]+)\t([^\t]+)\t([^\t]+)\t(%d+)\t(%d+)$")
        if app and valid(app, code, text) then
            return { app = app, code = code, text = text, picks = tonumber(picks), time = tonumber(time),
                     key = key_of(app, code, text) }
        end
    end,
    format = function(entry)
        return table.concat({ entry.app, entry.code, entry.text, tostring(entry.picks), tostring(entry.time) }, "\t")
    end,
    key = function(entry) return entry.key end,
    keep = "last",
})

local function reindex()
    by_key, count = {}, 0
    for _, entry in ipairs(file.entries) do
        by_key[entry.key] = entry.picks
        count = count + 1
    end
    generation = generation + 1
end

local function load(force)
    if file:load(force) then reindex() end
end

local function save()
    file:save()
    reindex()
end

local function find(key)
    for i, entry in ipairs(file.entries) do
        if entry.key == key then return i end
    end
    return nil
end

function M.refresh()
    load(false)
end

function M.has_any()
    return count > 0
end

function M.generation()
    return generation
end

-- 在 app 里手动选过这个词几次（没有、或在这个 App 里被退回过时是 0）。
function M.picks(app, code, text)
    if not app or app == "" then return 0 end
    return by_key[key_of(app, code, text)] or 0
end

-- 在 app 里被退回过（之后没再在这个 App 里选它）。
function M.rejected(app, code, text)
    if not app or app == "" then return false end
    return by_key[key_of(app, code, text)] == 0
end

-- 除了 app，还有别的 App 在用它（选过、没被退回）：在 app 里退回它时不该全局退回。
function M.used_elsewhere(app, code, text)
    local suffix = "\t" .. code .. "\t" .. text
    for key, picks in pairs(by_key) do
        if picks > 0 and key:sub(-#suffix) == suffix and key ~= key_of(app or "", code, text) then return true end
    end
    return false
end

-- 当前 App 的加分：没在这个 App 里选过时是 0。
function M.bonus(app, code, text)
    local n = M.picks(app, code, text)
    if n <= 0 then return 0 end
    return math.min(math.log(1 + n) * APP_SCALE, APP_CAP)
end

-- 在 app 里手动选了这个词并上屏：次数加一、刷新时间，移到末尾。
function M.put(app, code, text)
    if not valid(app, code, text) then return end
    load(true)
    undo.touch(FILE, file, reindex)
    local key = key_of(app, code, text)
    local entries = file.entries
    local old = find(key)
    local picks = 1
    if old then
        picks = entries[old].picks + 1  -- 被退回过（0）时从 1 重新数
        table.remove(entries, old)
    end
    entries[#entries + 1] = { app = app, code = code, text = text, picks = picks, time = os.time(), key = key }
    save()
end

-- 在 app 里被换成了别的词：记成这个 App 里被退回（次数 0），位置和时间不变。已经是被退回时不写文件。
function M.reject(app, code, text)
    if not valid(app, code, text) then return false end
    load(true)
    local key = key_of(app, code, text)
    local i = find(key)
    if i and file.entries[i].picks == 0 then return false end
    undo.touch(FILE, file, reindex)
    if i then
        local e = file.entries[i]
        file.entries[i] = { app = e.app, code = e.code, text = e.text, picks = 0, time = e.time, key = e.key }
    else
        file.entries[#file.entries + 1] = { app = app, code = code, text = text, picks = 0, time = os.time(), key = key }
    end
    save()
    return true
end

-- 删词：所有 App 里的这一条都删掉。删到了返回 true。
function M.remove(code, text)
    load(true)
    local kept, removed = {}, false
    for _, entry in ipairs(file.entries) do
        if entry.code == code and entry.text == text then removed = true else kept[#kept + 1] = entry end
    end
    if not removed then return false end
    undo.touch(FILE, file, reindex)
    file.entries = kept
    save()
    return true
end

return M
