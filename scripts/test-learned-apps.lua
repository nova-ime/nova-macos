-- Run from the repo root: lua scripts/test-learned-apps.lua (Lua 5.3+).
-- 学到的词按 App 加分（nova_learned_apps）的单测：
--   A. 存储：文件格式、次数、按 App 退回、删词删所有 App、加分和上限、非法输入；
--   B. nova_learn：learn 同时记 App；nova_learn_off=1 时不记新东西（learn、put_bound），退回、删词照做；
--   C. nova_undo：上屏后紧跟退格，按 App 记的也撤掉；
--   D. nova_pairs：nova_learn_off=1 时单字不配对；
--   E. nova_sentences 排序：当前 App 选过的词多加分，能在这个 App 里改变学到的词之间的先后；
--      没有 App（nova_lm_app 为空）、或这个 App 没选过时，和不装这个功能逐字一样。
-- rime_api 是桩，用户目录、共享目录是临时目录；os.time 是假时钟。
package.path = "nova-schema/lua/?.lua;" .. package.path
local root = os.tmpname()
os.remove(root)
local dir, shared = root .. "/user", root .. "/shared"
assert(os.execute("mkdir -p '" .. dir .. "' '" .. shared .. "'"))
assert(os.execute("cp nova-schema/nova_lexicon.txt '" .. shared .. "/'"))
rime_api = { get_user_data_dir = function() return dir end, get_shared_data_dir = function() return shared end }

local clock = 1000000
os.time = function() return clock end
local function tick(seconds) clock = clock + seconds end
log = { error = function(msg) error(msg) end, info = function() end, warning = function() end }

local L, A, B = "nova_learned.txt", "nova_learned_apps.txt", "nova_bounds.txt"
local function read(name)
    local f = io.open(dir .. "/" .. name, "rb")
    if not f then return nil end
    local data = f:read("a")
    f:close()
    return data
end
local function remove(name) os.remove(dir .. "/" .. name) end

local function restart()
    for name in pairs(package.loaded) do
        if name:match("^nova_") then package.loaded[name] = nil end
    end
    return require("nova_learned_apps")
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
local function near(got, want, msg)
    if math.abs(got - want) > 1e-9 then error(string.format("%s: got %.6f want %.6f", msg, got, want), 2) end
    n = n + 1
end

local X, Y = "com.example.x", "com.example.y"

-- A. 存储 -------------------------------------------------------------------
local function test_store()
    local apps = restart()
    remove(A)
    apps.refresh()
    check(not apps.has_any(), "A 空的")
    eq(apps.picks(X, "ubdk", "首道"), 0, "A 没选过是 0")
    eq(apps.bonus(X, "ubdk", "首道"), 0, "A 没选过不加分")

    local gen = apps.generation()
    apps.put(X, "ubdk", "首道")
    eq(read(A), X .. "\tubdk\t首道\t1\t1000000\n", "A put 格式")
    check(apps.generation() > gen, "A put 后 generation 变")
    eq(apps.picks(X, "ubdk", "首道"), 1, "A 选 1 次")
    eq(apps.picks(Y, "ubdk", "首道"), 0, "A 别的 App 不算")
    near(apps.bonus(X, "ubdk", "首道"), math.log(2) * 0.85, "A 加分 ln(1+1)×0.85")

    tick(5)
    apps.put(X, "ubdk", "首道")
    apps.put(Y, "ubdk", "首道")
    eq(read(A), X .. "\tubdk\t首道\t2\t1000005\n" .. Y .. "\tubdk\t首道\t1\t1000005\n", "A 再选：次数加一，移到末尾")

    -- 上限 3.4：ln(1+n)×0.85 ≥ 3.4 要 n ≥ 54。
    for _ = 1, 60 do apps.put(Y, "lqrs", "刘荣") end
    near(apps.bonus(Y, "lqrs", "刘荣"), 3.4, "A 加分有上限")

    -- 非法：空 App、编码不是小写字母、文字带控制字符，都不记。
    apps.put("", "ubdk", "首道")
    apps.put(X, "UB", "首道")
    apps.put(X, "ubdk", "首\t道")
    eq(apps.picks("", "ubdk", "首道"), 0, "A 空 App 不记")
    check(not read(A):find("UB", 1, true) and not read(A):find("首\t道", 1, true), "A 非法的不写")

    -- 退回：只记在这个 App 里（次数 0），别的 App 不动。
    check(apps.used_elsewhere(Y, "ubdk", "首道"), "A X 还在用")
    check(apps.reject(Y, "ubdk", "首道"), "A 退回写了")
    eq(apps.picks(Y, "ubdk", "首道"), 0, "A 退回后这个 App 不加分")
    check(apps.rejected(Y, "ubdk", "首道") and not apps.rejected(X, "ubdk", "首道"), "A 只在 Y 里算被退回")
    eq(apps.picks(X, "ubdk", "首道"), 2, "A 别的 App 不动")
    check(not apps.used_elsewhere(X, "ubdk", "首道"), "A 除了 X 没有别的 App 在用（Y 退回了）")
    check(not apps.reject(Y, "ubdk", "首道"), "A 已经是被退回时不写")
    -- 没选过的 App 里退回：也记下（这个 App 里按被退回排）。
    check(apps.reject("com.example.z", "ubdk", "首道"), "A 没选过的 App 里退回也记")
    check(apps.rejected("com.example.z", "ubdk", "首道"), "A 记成被退回")
    -- 被退回后在这个 App 里再选：从 1 重新数。
    apps.put(Y, "ubdk", "首道")
    eq(apps.picks(Y, "ubdk", "首道"), 1, "A 再选从 1 数")
    check(not apps.rejected(Y, "ubdk", "首道"), "A 再选后不算被退回")

    -- 删词：所有 App 都删。
    check(apps.remove("ubdk", "首道"), "A 删词删到了")
    eq(apps.picks(X, "ubdk", "首道") + apps.picks(Y, "ubdk", "首道"), 0, "A 删词删掉所有 App")
    check(not apps.remove("ubdk", "首道"), "A 没有时返回 false")

    -- 别的会话写的文件：重读。
    local f = assert(io.open(dir .. "/" .. A, "w"))
    f:write(X .. "\tbkdk\t报到\t3\t5\nbad line\n")
    f:close()
    apps = restart()
    apps.refresh()
    eq(apps.picks(X, "bkdk", "报到"), 3, "A 读文件；坏行跳过")
    remove(A)
end

-- B. nova_learn ---------------------------------------------------------------
local function context()
    local ctx = { properties = {} }
    function ctx:get_property(k) return self.properties[k] or "" end
    function ctx:set_property(k, v) self.properties[k] = v end
    return ctx
end

local function test_learn()
    restart()
    remove(L)
    remove(A)
    remove(B)
    local learn = require("nova_learn")
    local learned = require("nova_learned")
    local apps = require("nova_learned_apps")
    local ctx = context()
    local env = { engine = { context = ctx } }

    ctx.properties.nova_lm_app = X
    learn.run(env, { { op = "learn", code = "lqrs", text = "刘荣" } })
    check(learned.has("lqrs", "刘荣"), "B learn 记进 nova_learned")
    eq(apps.picks(X, "lqrs", "刘荣"), 1, "B learn 同时记 App")

    -- 没有 App（前端没设）：照旧学词，不记 App。
    ctx.properties.nova_lm_app = nil
    learn.run(env, { { op = "learn", code = "ubdk", text = "首道" } })
    check(learned.has("ubdk", "首道"), "B 没有 App 照旧学词")
    eq(read(A), X .. "\tlqrs\t刘荣\t1\t" .. clock .. "\n", "B 没有 App 不记 App")

    -- 不学词的地方：learn、put_bound 跳过。
    ctx.properties.nova_lm_app = Y
    ctx.properties.nova_learn_off = "1"
    learn.run(env, { { op = "learn", code = "bkdk", text = "报到" },
                     { op = "put_bound", left = "bk", ltext = "报", right = "dk", rtext = "到" } })
    check(not learned.has("bkdk", "报到"), "B learn_off 不学词")
    eq(apps.picks(Y, "bkdk", "报到"), 0, "B learn_off 不记 App")
    eq(read(B), nil, "B learn_off 不记切分")
    -- 「忘掉」照做：退回、删词。
    learn.run(env, { { op = "unlearn", code = "lqrs", text = "刘荣" } })
    check(not learned.has("lqrs", "刘荣"), "B learn_off 删词照做")
    eq(apps.picks(X, "lqrs", "刘荣"), 0, "B 删词删掉所有 App 的")
    check(ctx.properties.nova_lm_forget:find("刘荣", 1, true) ~= nil, "B 删词通知 nova_lm 忘掉")

    -- 退回，别的 App 还在用：只在当前 App 里退回，全局的不标、不通知 nova_lm 忘掉。
    ctx.properties.nova_learn_off = nil
    ctx.properties.nova_lm_forget = nil
    ctx.properties.nova_lm_app = X
    learn.run(env, { { op = "learn", code = "bkdk", text = "报到" } })
    ctx.properties.nova_lm_app = Y
    learn.run(env, { { op = "reject", code = "bkdk", text = "报到" } })
    check(apps.rejected(Y, "bkdk", "报到"), "B 退回记在当前 App")
    eq(apps.picks(X, "bkdk", "报到"), 1, "B 退回不动别的 App")
    check(learned.active("bkdk", "报到"), "B 别的 App 在用：全局不退回")
    eq(ctx.properties.nova_lm_forget, nil, "B 别的 App 在用：不通知 nova_lm 忘掉")
    -- 没有别的 App 在用：照旧全局退回、通知忘掉。
    ctx.properties.nova_lm_app = X
    learn.run(env, { { op = "reject", code = "bkdk", text = "报到" } })
    check(not learned.active("bkdk", "报到"), "B 没有别的 App 在用：全局退回")
    check((ctx.properties.nova_lm_forget or ""):find("报到", 1, true) ~= nil, "B 全局退回时通知 nova_lm")
    -- 没有 App（前端没设）：和以前一样全局退回。
    learn.run(env, { { op = "learn", code = "ubdk", text = "守道" } })
    ctx.properties.nova_lm_app = nil
    learn.run(env, { { op = "reject", code = "ubdk", text = "守道" } })
    check(not learned.active("ubdk", "守道"), "B 没有 App：全局退回")
    remove(L)
    remove(A)
    remove(B)
end

-- C. nova_undo ---------------------------------------------------------------
local function test_undo()
    restart()
    remove(L)
    remove(A)
    local undo = require("nova_undo")
    local learn = require("nova_learn")
    local learned = require("nova_learned")
    local apps = require("nova_learned_apps")
    local ctx = context()
    local env = { engine = { context = ctx } }
    ctx.properties.nova_lm_app = X
    undo.begin("s1")
    learn.run(env, { { op = "learn", code = "lqrs", text = "刘荣" } })
    undo.committed()
    eq(apps.picks(X, "lqrs", "刘荣"), 1, "C 学到")
    local files = undo.undo("s1")
    eq(files, 2, "C 两个文件都写回")
    check(not learned.has("lqrs", "刘荣"), "C nova_learned 撤掉")
    eq(apps.picks(X, "lqrs", "刘荣"), 0, "C nova_learned_apps 撤掉")
    remove(L)
    remove(A)
end

-- D. nova_pairs ---------------------------------------------------------------
local function test_pairs()
    restart()
    local pairs_store = require("nova_pairs")
    local function notifier()
        local list = {}
        return { connect = function(_, f)
            list[#list + 1] = f
            return { disconnect = function() end }
        end, fire = function(c) for _, f in ipairs(list) do f(c) end end }
    end
    local ctx = context()
    ctx.input = ""
    ctx.commit_notifier, ctx.update_notifier = notifier(), notifier()
    function ctx:is_composing() return self.input ~= "" end
    function ctx:get_commit_text() return self.text end
    local env = { engine = { context = ctx } }
    pairs_store.init(env)
    local function commit(input, text)
        ctx.input, ctx.text = input, text
        ctx.commit_notifier.fire(ctx)
    end
    ctx.properties.nova_learn_off = "1"
    commit("lq", "刘")
    commit("rs", "荣")
    eq(pairs_store._chain(), nil, "D learn_off 不配对，链断开")
    ctx.properties.nova_learn_off = nil
    commit("lq", "刘")
    check(pairs_store._chain() ~= nil, "D 平常照旧接链")
end

-- E. nova_sentences 排序 -------------------------------------------------------
local function test_positions()
    restart()
    remove(L)
    remove(A)
    local learned = require("nova_learned")
    local apps = require("nova_learned_apps")
    local sentences = require("nova_sentences")
    local DATA = {}
    Segment = function(a, b) return { _start = a, _end = b } end
    Set = function(t) return t end
    Candidate = function(kind, a, b, text) return { type = kind, _start = a, _end = b, text = text } end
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
    local ctx = { input = "", properties = {}, options = {} }
    ctx.commit_notifier, ctx.update_notifier = notifier(), notifier()
    function ctx:get_property(k) return self.properties[k] end
    function ctx:set_property(k, v) self.properties[k] = v end
    function ctx:get_option(k) return self.options[k] or false end
    local env = { engine = { context = ctx, schema = { config = {
        get_double = function() return nil end, get_bool = function() return false end } } } }
    sentences.init(env)
    local function words(app)
        ctx.input = "ubdk"
        env.learned_app = app
        env.cache, env.cache_size, env.raw, env.raw_size, env.orig, env.aux_chars = {}, 0, {}, 0, {}, {}
        learned.refresh()
        apps.refresh()
        local list = {}
        for _, item in ipairs(sentences._words_from(env, { "ub", "dk" }, 1)[2] or {}) do list[#list + 1] = item[1] end
        return table.concat(list, ",")
    end
    DATA.ubdk = { { "收到", 4, 1.0008 }, { "受到", 4, 1.0005 }, { "瘦到", 4, 1.0 }, { "守道", 4, 1.0 }, { "首道", 4, 1.0 } }

    -- 偏好分（见 test-learned.lua）：收到 3.26；首道 1.49 + 次数；守道 0 + 次数。
    -- 首道选 1 次（2.49），守道选 2 次（2）：全局首道在守道前面，都在收到后面。
    learned.put("ubdk", "首道")
    learned.put("ubdk", "守道")
    learned.put("ubdk", "守道")
    local base = words("")
    eq(base, "收到,首道,守道,受到,瘦到", "E 全局先后")
    -- 没有 App、没在这个 App 选过：和全局一样。
    eq(words(X), base, "E 这个 App 没选过：不变")
    -- 守道在 Y 里选过 2 次：2 + ln(3)×0.85 = 2.93 > 2.49，在 Y 里排到首道前面；X 里不变。
    apps.put(Y, "ubdk", "守道")
    apps.put(Y, "ubdk", "守道")
    eq(words(Y), "收到,守道,首道,受到,瘦到", "E 在 Y 里选得多：Y 里排前面")
    eq(words(X), base, "E 别的 App 不受影响")
    eq(words(""), base, "E 没有 App 不受影响")
    -- 首道在 X 里又选了 3 次（全局 1.49 + 4 = 5.49 > 收到 3.26）：
    -- X 里排第 1；Y 里从未选过，跨 App 隔离钳制在原首选后（不抢 Y 的第 1 位，保留在第 2 位）。
    for _ = 1, 3 do learned.put("ubdk", "首道"); apps.put(X, "ubdk", "首道") end
    eq(words(X), "首道,收到,守道,受到,瘦到", "E 首道在 X 里选多了：X 里第 1")
    eq(words(Y), "收到,首道,守道,受到,瘦到", "E 跨 App 真隔离：Y 里没选过不抢第 1，仅留第 2")
    -- 在 Y 里也手选 1 次后，解除跨 App 钳制，Y 里也能排第 1。
    apps.put(Y, "ubdk", "首道")
    eq(words(Y), "首道,收到,守道,受到,瘦到", "E 在 Y 里手选 1 次后：Y 里也第 1")
    -- 在 Y 里把首道换掉（只在 Y 里退回）：Y 里首道退到原首选和学到的词后面；X 里照旧第 1，不会两边来回跳。
    apps.reject(Y, "ubdk", "首道")
    eq(words(Y), "收到,守道,首道,受到,瘦到", "E Y 里退回：首道排到被退回的位置")
    eq(words(X), "首道,收到,守道,受到,瘦到", "E X 里不受 Y 的退回影响")
    -- build_tree 校验 w 标记：X 里带 w，Y 里被退回后不带 w、也不走 apply_learned 抢首选。
    ctx.input = "ubdk"
    ctx.composition = { empty = function() return false end, back = function() return { _start = 0, _end = 4, has_tag = function() return true end } end }
    env.learned_app = X
    env.cache, env.cache_size, env.raw, env.raw_size, env.orig, env.aux_chars = {}, 0, {}, 0, {}, {}
    local tree_x = sentences._build_tree(env, { "ub", "dk" }, { _start = 0, _end = 4 }, Candidate("sentence", 0, 4, "收到"), 4, false)
    local head_x = (tree_x:match("^([^\t]*)") or ""):match("^(.-)a%d+") or ""
    check(tree_x:find("\t首道", 1, true) ~= nil and head_x:find("w", 1, true) ~= nil, "E X 里 build_tree 提权首道并带 w 标记：" .. tree_x)
    env.learned_app = Y
    env.cache, env.cache_size, env.raw, env.raw_size, env.orig, env.aux_chars = {}, 0, {}, 0, {}, {}
    local tree_y = sentences._build_tree(env, { "ub", "dk" }, { _start = 0, _end = 4 }, Candidate("sentence", 0, 4, "收到"), 4, false)
    local head_y = (tree_y:match("^([^\t]*)") or ""):match("^(.-)a%d+") or ""
    check(tree_y:find("\t收到", 1, true) ~= nil and head_y:find("w", 1, true) == nil, "E Y 里退回后不提权、不带 w 标记：" .. tree_y)
    -- 新 App Z 从未选过首道：跨 App 隔离不提权、不带 w。
    env.learned_app = "com.example.z"
    env.cache, env.cache_size, env.raw, env.raw_size, env.orig, env.aux_chars = {}, 0, {}, 0, {}, {}
    local tree_z = sentences._build_tree(env, { "ub", "dk" }, { _start = 0, _end = 4 }, Candidate("sentence", 0, 4, "收到"), 4, false)
    local head_z = (tree_z:match("^([^\t]*)") or ""):match("^(.-)a%d+") or ""
    check(tree_z:find("\t收到", 1, true) ~= nil and head_z:find("w", 1, true) == nil, "E 新 App Z 里不跨 App 抢首选、不带 w：" .. tree_z)
    -- 跨 App 防碾压：即使首道在 X 里累计选了 20 次、在 Y 里仅偶选 1 次，守道在 Y 里选到 3 次仍能反超首道。
    for _ = 1, 17 do learned.put("ubdk", "首道"); apps.put(X, "ubdk", "首道") end
    learned.put("ubdk", "首道"); apps.put(Y, "ubdk", "首道")
    learned.put("ubdk", "守道"); apps.put(Y, "ubdk", "守道")
    eq(words(Y), "守道,首道,收到,受到,瘦到", "E 跨 App 防碾压：X 的 20 次不压垮 Y 里选 3 次的守道")
    eq(words(X), "首道,收到,守道,受到,瘦到", "E 跨 App 防碾压：X 里仍是首道第 1")
    remove(L)
    remove(A)
end

local ok, err = pcall(function()
    test_store()
    test_learn()
    test_undo()
    test_pairs()
    test_positions()
end)
os.execute("rm -rf '" .. root .. "'")
if not ok then error(err, 0) end
print(string.format("PASS %d learned-apps checks (nova_learned_apps, nova_learn, nova_undo, nova_pairs, 排序)", n))
