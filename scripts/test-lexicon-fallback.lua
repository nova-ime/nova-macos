-- Run from the repo root: lua scripts/test-lexicon-fallback.lua (Lua 5.3+).
-- 词库缺词时退化成单字输入：整块聚焦时用各音节首选单字拼出同长备选（tice 只有「体测/体侧」时给「提测」）。
package.path = "nova-schema/lua/?.lua;" .. package.path

local root = os.tmpname()
os.remove(root)
local dir, shared = root .. "/user", root .. "/shared"
assert(os.execute("mkdir -p '" .. dir .. "' '" .. shared .. "'"))
rime_api = { get_user_data_dir = function() return dir end, get_shared_data_dir = function() return shared end }
log = { error = function(msg) error(msg) end, info = function() end, warning = function() end }

local L = "nova_learned.txt"
local function write(name, data)
    local f = assert(io.open(dir .. "/" .. name, "wb"))
    f:write(data)
    f:close()
end

Segment = function(a, b) return { _start = a, _end = b } end
Set = function(t) return t end
Candidate = function(kind, a, b, text) return { type = kind, _start = a, _end = b, text = text } end

local DATA = {}
Component = { Translator = function() return { query = function(_, key)
    local list, i = DATA[key] or {}, 0
    return { iter = function()
        return function()
            i = i + 1
            local c = list[i]
            if c then return { text = c[1], _end = c[2], quality = c[3], type = c[4] or "phrase" } end
        end, nil
    end }
end } end }
local function notifier() return { connect = function() return { disconnect = function() end } end } end

local learned = require("nova_learned")
local sentences = require("nova_sentences")
local ctx = { input = "", properties = {}, options = {} }
ctx.commit_notifier, ctx.update_notifier = notifier(), notifier()
function ctx:get_property(k) return self.properties[k] end
function ctx:set_property(k, v) self.properties[k] = v end
function ctx:get_option(k) return self.options[k] or false end
local env = { engine = { context = ctx, schema = { config = {
    get_double = function() return nil end, get_bool = function() return false end } } } }
sentences.init(env)

local checks = 0
local function check(cond, msg)
    if not cond then error("FAIL: " .. tostring(msg), 2) end
    checks = checks + 1
end
local function names(list)
    local out = {}
    for _, item in ipairs(list) do
        out[#out + 1] = item.text .. (item.from and ("@" .. item.from .. "-" .. item.to) or "")
    end
    return table.concat(out, ",")
end
local function find(list, text)
    for i, item in ipairs(list) do
        if item.text == text then return i, item end
    end
end
local function fresh(input, tokens)
    ctx.input = input
    env.cache, env.cache_size, env.raw, env.raw_size, env.orig, env.aux_chars = {}, 0, {}, 0, {}, {}
    env.weights, env.decoded = {}, {}
    learned.refresh()
    local offsets = {}
    for i, tok in ipairs(tokens) do offsets[i] = offsets[i - 1] and (offsets[i - 1] + #tokens[i - 1]) or 0 end
    return offsets
end

-- 主词库只有「体测/体侧」，没有「提测」：整块聚焦时应用各音节首选单字拼出「提测」(from=0,to=4) 并放进第一页。
do
    write(L, "")
    learned.refresh()
    local tokens = { "ti", "ce" }
    local offsets = fresh("tice", tokens)
    DATA.tice = { { "体测", 4, 1.0010 }, { "体侧", 4, 0.8000 } }
    DATA.ti = { { "提", 2, 1.0000 }, { "体", 2, 0.9000 }, { "题", 2, 0.8000 }, { "替", 2, 0.7000 } }
    DATA.ce = { { "测", 2, 1.0000 }, { "车", 2, 0.9000 }, { "策", 2, 0.8000 } }
    local block = { first = 1, last = 2, text = "体测" }
    local alts = sentences._alternatives(env, tokens, offsets, block, nil)
    local idx, item = find(alts, "提测")
    check(idx ~= nil, "整块聚焦的备选应含单字拼接「提测」：" .. names(alts))
    check(idx <= 6, "「提测」应在第一页（MAX_ALTS=6），实际第 " .. tostring(idx) .. " 位：" .. names(alts))
    check(item.to == 4, "「提测」范围应到 to=4，实际 " .. tostring(item.to))
    check(find(alts, "体侧") ~= nil, "同长词仍在：" .. names(alts))
    local all = sentences._all_alternatives(env, tokens, offsets, block, nil, true)
    local all_idx, all_item = find(all, "提测")
    check(all_idx ~= nil and all_idx <= 6, "翻页列表的首页也应含「提测」：" .. names(all))
    check(all_item.from == 0 and all_item.to == 4, "翻页列表「提测」范围应是 from=0,to=4，实际 "
        .. tostring(all_item.from) .. "," .. tostring(all_item.to))
    check(find(all, "提") ~= nil, "首字单字「提」仍应在：" .. names(all))
    -- 光标在块中间时由 char_alternatives 逐字替换，不重复生成整块拼接。
    local mid = sentences._alternatives(env, tokens, offsets, block, 1)
    check(find(mid, "提测") == nil, "光标在块中间时不生成整块拼接：" .. names(mid))
    -- 带辅助码的块不展开拼接。
    local aux = sentences._alternatives(env, tokens, offsets,
        { first = 1, last = 2, text = "体测", aux_words = true }, nil)
    check(find(aux, "提测") == nil, "带辅助码的块不生成拼接：" .. names(aux))
end

os.execute("rm -rf '" .. root .. "'")
print(string.format("ALL %d lexicon-fallback checks PASSED", checks))
