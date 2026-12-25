-- Run from nova-macos root: lua scripts/test-dict-blocked.lua (Lua 5.3+).
-- 词库插件屏蔽表（nova_dict_blocked.txt）与两段式 Shift+Delete 单测：
--   1. 仅屏蔽词库插件词条（绝不碰内置词库），文件落盘为人类可读的「词<Tab>空格全拼」；
--   2. 按「词 + 读音」精准屏蔽：多音词屏蔽一个读音不误伤另一个读音；
--   3. 词库插件更新（words.tsv 覆盖 + nova_plugins_gen 递增）后已屏蔽词条不会复活；
--   4. 手动删行或删除 nova_dict_blocked.txt 可还原词条（兼容 BOM、# 注释、CRLF）；
--   5. nova_tree_keys 两段式 Shift+Delete：
--      - 树焦点块：已学词第 1 次仅删学词不拉黑，第 2 次写入屏蔽表并重解；
--      - PageDown 候选列表：高亮词库插件词条按 Shift+Delete 直接屏蔽并刷新，内置词放行。
package.path = "nova-schema/lua/?.lua;" .. package.path

local root = os.tmpname()
os.remove(root)
local user_dir = root .. "/user"
local shared_dir = root .. "/shared"
local dict_dir = root .. "/plugins/terms/"
assert(os.execute(string.format("mkdir -p '%s/plugin_settings' '%s' '%s'", user_dir, shared_dir, dict_dir)))
assert(os.execute(string.format("cp nova-schema/nova_quanpin.txt nova-schema/nova_lexicon.txt '%s/'", shared_dir)))

rime_api = {
    get_user_data_dir = function() return user_dir end,
    get_shared_data_dir = function() return shared_dir end,
}
log = { error = error, info = function() end, warning = function() end }

function Set(t) return t end
function Segment(s, e) return { _start = s, _end = e } end
function Candidate(tp, s, e, text, comment)
    return { type = tp, _start = s, _end = e, text = text, comment = comment or "", preedit = "" }
end

local function write_file(path, data)
    local f = assert(io.open(path, "wb"))
    f:write(data)
    f:close()
end

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("a")
    f:close()
    return data
end

local n = 0
local function check(cond, msg)
    if not cond then error(msg, 2) end
    n = n + 1
end
local function eq(got, want, msg)
    if got ~= want then error(string.format("%s\n  got:  %q\n  want: %q", msg, tostring(got), tostring(want)), 2) end
    n = n + 1
end

local function make_ctx()
    local ctx = {
        input = "",
        options = {},
        properties = { nova_user_lua_dir = user_dir .. "/" },
        refreshed = 0,
        composition = {
            _seg = nil,
            back = function(self) return self._seg end,
            empty = function(self) return self._seg == nil end,
        },
    }
    function ctx:get_option(k) return self.options[k] or false end
    function ctx:get_property(k) return self.properties[k] end
    function ctx:set_property(k, v) self.properties[k] = v end
    function ctx:is_composing() return self.input ~= "" end
    function ctx:refresh_non_confirmed_composition() self.refreshed = self.refreshed + 1 end
    return ctx
end

local function make_key(keycode, mods)
    mods = mods or {}
    return {
        keycode = keycode,
        release = function() return false end,
        shift = function() return mods.shift == true end,
        ctrl = function() return mods.ctrl == true end,
        alt = function() return mods.alt == true end,
        super = function() return mods.super == true end,
    }
end

-- 准备词库插件：含同音兄弟词、多音词、单字词
write_file(dict_dir .. "manifest.yaml", "id: terms\ntype: dict\nname: 专业词库\n")
write_file(dict_dir .. "words.tsv", table.concat({
    "切词器\tqie ci qi\t500",
    "切词机\tqie ci qi\t200",
    "重演\tchong yan\t300",
    "重演\tzhong yan\t300",
    "蕾姆\tlei mu\t100",
    "啲\tdi\t100",
}, "\n") .. "\n")
write_file(user_dir .. "/plugin_settings/terms.tsv", "boost\ttrue\n")

local blocked = require("nova_dict_blocked")
local dicts = require("nova_dicts")
local ctx = make_ctx()
ctx:set_property("nova_dicts", dict_dir)
ctx:set_property("nova_plugins_gen", "1")
check(dicts.sync(ctx) == true, "初始加载词库插件")
check(dicts.has_entry("qxciqi", "切词器") and dicts.has_entry("qxciqi", "切词机"), "初始两词都在")

-- 1. 屏蔽词库词条 & 校验人类可读 TSV 格式 & 不碰内置词
local gen_before = dicts.generation()
check(dicts.block(ctx, "qxciqi", "切词器") == true, "1 屏蔽词库词条返回 true")
check(dicts.generation() > gen_before, "1 屏蔽后 dicts.generation 递增")
check(not dicts.has_entry("qxciqi", "切词器"), "1 已屏蔽词条立刻消失")
check(dicts.has_entry("qxciqi", "切词机"), "1 同编码兄弟词不受影响")
eq(read_file(user_dir .. "/nova_dict_blocked.txt"), "切词器\tqie ci qi\n", "1 文件落盘为词<Tab>空格全拼")
check(dicts.block(ctx, "qxciqi", "切词器") == false, "1 重复屏蔽返回 false")
check(dicts.block(ctx, "ubdk", "收到") == false, "1 非词库插件词（内置词）拒绝屏蔽")
eq(read_file(user_dir .. "/nova_dict_blocked.txt"), "切词器\tqie ci qi\n", "1 拒绝屏蔽时不改文件")

-- 2. 多音词按「词 + 读音」精准屏蔽（chong yan = isyj, zhong yan = vsyj）
check(dicts.has_entry("isyj", "重演") and dicts.has_entry("vsyj", "重演"), "2 多音词两读音均加载")
check(dicts.block(ctx, "isyj", "重演") == true, "2 屏蔽 chong yan 读音")
check(not dicts.has_entry("isyj", "重演"), "2 chong yan 读音已屏蔽")
check(dicts.has_entry("vsyj", "重演"), "2 zhong yan 读音仍保留")

-- 3. 词库插件更新后已屏蔽词条不复活，新词正常加载
write_file(dict_dir .. "words.tsv", table.concat({
    "切词器\tqie ci qi\t999",
    "切词机\tqie ci qi\t200",
    "切词王\tqie ci wang\t400",
    "重演\tchong yan\t300",
    "重演\tzhong yan\t300",
    "蕾姆\tlei mu\t100",
    "啲\tdi\t100",
}, "\n") .. "\n")
ctx:set_property("nova_plugins_gen", "2")
check(dicts.sync(ctx) == true, "3 插件更新触发重载")
check(not dicts.has_entry("qxciqi", "切词器"), "3 词库更新后已屏蔽词条不复活")
check(not dicts.has_entry("isyj", "重演"), "3 词库更新后多音词已屏蔽读音不复活")
check(dicts.has_entry("qxciwh", "切词王"), "3 词库更新的新词正常加载")

-- 4. 手动编辑 nova_dict_blocked.txt（含 BOM、注释、CRLF、删行）还原词条
write_file(user_dir .. "/nova_dict_blocked.txt", "\xef\xbb\xbf# 用户屏蔽记录\r\n\r\n重演\tchong yan\r\n")
check(blocked.reload() == true, "4 手动编辑文件触发重载")
check(dicts.sync(ctx) == true, "4 dicts.sync 感知 blocked.generation 变化")
check(dicts.has_entry("qxciqi", "切词器"), "4 删行后「切词器」立即还原")
check(not dicts.has_entry("isyj", "重演"), "4 保留行「重演 chong yan」仍屏蔽")

-- 5. nova_tree_keys 两段式 Shift+Delete 测试
local learned = require("nova_learned")
local tree_keys = require("nova_tree_keys")
local env = { enabled = true, engine = { context = ctx } }
local DELETE = 0xffff

-- 5a. 树焦点块：已学词「蕾姆」（同时在词库插件里）第 1 次按 Shift+Delete 只删学词、不拉黑；第 2 次写入屏蔽表
learned.put("lzmu", "蕾姆", 1000)
check(learned.has("lzmu", "蕾姆"), "5a 初始已在 nova_learned")
ctx.input = "lzmu"
ctx:set_property("nova_tree", "0fa0\t0\t4\tlzmu\t蕾姆\31\n")
ctx:set_property("nova_tree_input", "lzmu")
ctx:set_property("nova_cursor", "4")
ctx.composition._seg = {
    _start = 0,
    _end = 4,
    selected_index = 0,
    menu = {
        prepare = function(_, k) return k >= 1 and 1 or 0 end,
        get_candidate_at = function() return Candidate("sentence", 0, 4, "蕾姆") end,
    },
}
eq(tree_keys.func(make_key(DELETE, { shift = true }), env), 1, "5a 第 1 次 Shift+Delete 已消费")
check(not learned.has("lzmu", "蕾姆"), "5a 第 1 次删掉学词记忆")
check(dicts.has_entry("lzmu", "蕾姆"), "5a 第 1 次不拉黑词库词条（防误杀）")
check(not blocked.is_blocked("lzmu", "蕾姆"), "5a 第 1 次不写屏蔽表")

-- 第 2 次按 Shift+Delete：已无学词，进入第 2 段屏蔽词库词条
local refreshed_before = ctx.refreshed
eq(tree_keys.func(make_key(DELETE, { shift = true }), env), 1, "5a 第 2 次 Shift+Delete 已消费")
check(not dicts.has_entry("lzmu", "蕾姆"), "5a 第 2 次屏蔽词库词条")
check(blocked.is_blocked("lzmu", "蕾姆"), "5a 第 2 次写入屏蔽表")
check(ctx.refreshed > refreshed_before, "5a 屏蔽后触发重新解码刷新")

-- 5b. 树焦点块：内置词（非学词、非词库插件）按 Shift+Delete 不写屏蔽表、不刷新
refreshed_before = ctx.refreshed
ctx.input = "ubdk"
ctx:set_property("nova_tree", "0fa0\t0\t4\tubdk\t收到\31\n")
ctx:set_property("nova_tree_input", "ubdk")
ctx:set_property("nova_cursor", "4")
ctx.composition._seg = {
    _start = 0,
    _end = 4,
    selected_index = 0,
    menu = {
        prepare = function(_, k) return k >= 1 and 1 or 0 end,
        get_candidate_at = function() return Candidate("sentence", 0, 4, "收到") end,
    },
}
eq(tree_keys.func(make_key(DELETE, { shift = true }), env), 1, "5b 内置词树模式吞掉按键")
check(not blocked.is_blocked("ubdk", "收到"), "5b 内置词不写入屏蔽表")
eq(ctx.refreshed, refreshed_before, "5b 内置词无改动不刷新")

-- 5c. PageDown 候选列表：高亮词库插件词条（如 fallback/dict 候选「切词机」）按 Shift+Delete 屏蔽并刷新
refreshed_before = ctx.refreshed
ctx.input = "qxciqi"
ctx:set_property("nova_tree", "0a0\t0\t6\tqxciqi\t切瓷器\31\n")
ctx:set_property("nova_tree_input", "qxciqi")
ctx:set_property("nova_cursor", "")
ctx:set_property("nova_list_open", "qxciqi")
ctx.composition._seg = {
    _start = 0,
    _end = 6,
    selected_index = 1,
    menu = {
        prepare = function() return 2 end,
        get_candidate_at = function(_, i)
            if i == 0 then return Candidate("sentence", 0, 6, "切瓷器") end
            return Candidate("nova_dict", 0, 6, "切词机")
        end,
    },
}
eq(tree_keys.func(make_key(DELETE, { shift = true }), env), 1, "5c 列表高亮词库词条被处理")
check(not dicts.has_entry("qxciqi", "切词机"), "5c 列表词库词条已被屏蔽")
check(blocked.is_blocked("qxciqi", "切词机"), "5c 列表词库词条已写入屏蔽表")
check(ctx.refreshed > refreshed_before, "5c 屏蔽后刷新列表")

-- 5d. PageDown 候选列表：高亮内置词返回 2（交回 Rime），不写屏蔽表
ctx.composition._seg = {
    _start = 0,
    _end = 6,
    selected_index = 1,
    menu = {
        prepare = function() return 2 end,
        get_candidate_at = function(_, i)
            if i == 0 then return Candidate("sentence", 0, 6, "切瓷器") end
            return Candidate("phrase", 0, 6, "切瓷器")
        end,
    },
}
eq(tree_keys.func(make_key(DELETE, { shift = true }), env), 2, "5d 列表高亮内置词交回 Rime")
check(not blocked.is_blocked("qxciqi", "切瓷器"), "5d 列表内置词不写入屏蔽表")

os.execute(string.format("rm -rf '%s'", root))
print(string.format("ok (%d assertions)", n))
