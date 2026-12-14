-- Regression tests for nova-windows#50:
--   1. Normal candidate list paging + digit/Space selection pins into Nova tree (keeps full sentence).
--   2. Tail segment (seg._start > 0) choose() does NOT commit_alternative / wipe confirmed prefix.
--   3. nova_sentences.lua does NOT reuse/freeze previous segment's blocks when seg._start changes.
--   4. Non-list tree mode out-of-range digits stay isolated from menu_choice (preserves nova-windows#40).
-- Run from nova-macos/: lua scripts/test-list-selection.lua (Lua 5.3+).
package.path = "nova-schema/lua/?.lua;" .. package.path

local errors = {}
log = {
    error = function(msg) errors[#errors + 1] = tostring(msg) end,
    warning = function(_) end,
    info = function(_) end,
}

local tmp_root = os.tmpname()
os.remove(tmp_root)
local shared_dir = tmp_root .. "/shared"
local user_dir = tmp_root .. "/user"
assert(os.execute('mkdir -p "' .. shared_dir .. '" "' .. user_dir .. '"'))
assert(os.execute('cp nova-schema/nova_quanpin.txt "' .. shared_dir .. '/"'))

rime_api = {
    get_shared_data_dir = function() return shared_dir end,
    get_user_data_dir = function() return user_dir end,
}

Candidate = function(kind, a, b, text, comment)
    return { type = kind, _start = a, _end = b, text = text, comment = comment or "" }
end
Segment = function(a, b) return { _start = a, _end = b } end
Set = function(t) return t end

local tree_keys = require("nova_tree_keys")
local sentences = require("nova_sentences")

local checks = 0
local function check(cond, msg)
    if not cond then error("FAIL: " .. tostring(msg), 2) end
    checks = checks + 1
end

local function make_key(code, mods)
    mods = mods or {}
    return {
        keycode = code,
        release = function() return mods.release == true end,
        super = function() return mods.super == true end,
        shift = function() return mods.shift == true end,
        alt = function() return mods.alt == true end,
        ctrl = function() return mods.ctrl == true end,
    }
end

local function make_env(opts)
    opts = opts or {}
    local props = {}
    for k, v in pairs(opts.props or {}) do props[k] = v end
    local options = { zrm = true }
    for k, v in pairs(opts.options or {}) do options[k] = v end

    local state = {
        committed = {},
        commit_calls = 0,
        clear_calls = 0,
        refresh_calls = 0,
        selected_indices = {},
    }

    local cands = opts.cands or {}
    local seg = {
        _start = opts.seg_start or 0,
        _end = opts.seg_end or #(opts.input or ""),
        selected_index = opts.selected_index or 0,
        menu = {
            prepare = function(_, n) return math.min(n, #cands) end,
            get_candidate_at = function(_, i) return cands[i + 1] end,
        },
    }

    local ctx = {
        input = opts.input or "",
        caret_pos = #(opts.input or ""),
        composition = { back = function() return seg end, empty = function() return false end },
        get_property = function(_, k) return props[k] or "" end,
        set_property = function(_, k, v) props[k] = v end,
        get_option = function(_, k) return options[k] or false end,
        set_option = function(_, k, v) options[k] = v end,
        is_composing = function(self) return self.input ~= "" end,
        commit = function() state.commit_calls = state.commit_calls + 1 end,
        clear = function(self)
            state.clear_calls = state.clear_calls + 1
            self.input = ""
        end,
        refresh_non_confirmed_composition = function()
            state.refresh_calls = state.refresh_calls + 1
        end,
        select = function(_, idx)
            state.selected_indices[#state.selected_indices + 1] = idx
            return true
        end,
        pop_input = function(self, n) self.input = self.input:sub(1, #self.input - n) end,
        push_input = function(self, s) self.input = self.input .. s end,
        get_commit_text = function() return "" end,
        commit_notifier = { connect = function() return { disconnect = function() end } end },
        update_notifier = { connect = function() return { disconnect = function() end } end },
    }

    local page_size = opts.page_size or 5
    local env = {
        enabled = true,
        engine = {
            context = ctx,
            commit_text = function(_, text) state.committed[#state.committed + 1] = text end,
            schema = {
                config = {
                    get_bool = function(_, k)
                        if k == "nova_tree/enabled" then return true end
                        return false
                    end,
                    get_int = function(_, k)
                        if k == "menu/page_size" then return page_size end
                        return nil
                    end,
                    get_string = function() return nil end,
                },
            },
        },
    }
    return env, ctx, seg, props, state
end

-- Exact menu and tree from nova-windows#50 logs (xqleyixw, page_size=5)
local issue50_cands = {
    { text = "修了一下", _start = 0, _end = 8 },
    { text = "休了一下", _start = 0, _end = 8 },
    { text = "锈了一下", _start = 0, _end = 8 },
    { text = "修了一夏", _start = 0, _end = 8 },
    { text = "休了一夏", _start = 0, _end = 8 },
    { text = "秀了一下", _start = 0, _end = 8 }, -- page 2, label 1 (index 5)
    { text = "修了",     _start = 0, _end = 4 }, -- page 2, label 2 (index 6)
    { text = "休了",     _start = 0, _end = 4 }, -- page 2, label 3 (index 7)
    { text = "锈了",     _start = 0, _end = 4 }, -- page 2, label 4 (index 8)
    { text = "修",       _start = 0, _end = 2 }, -- page 2, label 5 (index 9)
}
local issue50_tree = "0wa2\t0\t4\txqle\t修了\03190\n0wa0\t4\t8\tyixw\t一下\03179"

-- 1. Page 2 (selected_index=5), press '4' -> pins 锈了[0,4] instead of falling back to Rime selector
do
    local env, ctx, _, props, state = make_env({
        input = "xqleyixw",
        selected_index = 5,
        cands = issue50_cands,
        props = { nova_tree = issue50_tree, nova_list = "xqleyixw" },
    })
    local rc = tree_keys.func(make_key(string.byte("4")), env)
    check(rc == 1, "page2 digit 4 accepted by nova_tree_keys")
    check(state.refresh_calls == 1, "page2 digit 4 refreshes composition")
    check(state.clear_calls == 0 and #state.committed == 0, "page2 digit 4 does not commit/clear")
    check((props.nova_pins or ""):find("0:4:xqle:h:锈了\n", 1, true) ~= nil,
        "page2 digit 4 pins 锈了[0,4], got: " .. tostring(props.nova_pins))
end

-- 2. Page 2, press '5' -> short single-char candidate 修[0,2] (shorter than block [0,4]) also pins
do
    local env, _, _, props, state = make_env({
        input = "xqleyixw",
        selected_index = 5,
        cands = issue50_cands,
        props = { nova_tree = issue50_tree, nova_list = "xqleyixw" },
    })
    local rc = tree_keys.func(make_key(string.byte("5")), env)
    check(rc == 1, "page2 digit 5 accepted")
    check(state.refresh_calls == 1, "page2 digit 5 refreshes")
    check((props.nova_pins or ""):find("0:2:xq:h:修\n", 1, true) ~= nil,
        "page2 digit 5 pins short candidate 修[0,2], got: " .. tostring(props.nova_pins))
end

-- 3. Page 2, press '6' (> page_size=5) -> NOT accepted as page 3 candidate, returns 2
do
    local extra_cands = {}
    for i, c in ipairs(issue50_cands) do extra_cands[i] = c end
    extra_cands[11] = { text = "秀", _start = 0, _end = 2 }
    local env, _, _, props, state = make_env({
        input = "xqleyixw",
        selected_index = 5,
        cands = extra_cands,
        props = { nova_tree = issue50_tree, nova_list = "xqleyixw" },
    })
    local rc = tree_keys.func(make_key(string.byte("6")), env)
    check(rc == 2, "digit > page_size in normal list falls back to Rime (rc=2)")
    check(state.refresh_calls == 0 and (props.nova_pins or "") == "", "no pin on out-of-page digit")
end

-- 4. Page 2, press ';' -> NOT hijacked as candidate 1 in normal list
do
    local env, _, _, props, state = make_env({
        input = "xqleyixw",
        selected_index = 5,
        cands = issue50_cands,
        props = { nova_tree = issue50_tree, nova_list = "xqleyixw" },
    })
    local rc = tree_keys.func(make_key(0x3b), env)
    check(rc == 2, "semicolon in normal list returns 2")
    check(state.refresh_calls == 0 and #state.committed == 0, "semicolon does not choose in normal list")
end

-- 5. Page 2, selected_index=6 (修了[0,4]), press Space -> pins 修了[0,4] instead of splitting segment
do
    local env, _, _, props, state = make_env({
        input = "xqleyixw",
        selected_index = 6,
        cands = issue50_cands,
        props = { nova_tree = issue50_tree, nova_list = "xqleyixw" },
    })
    local rc = tree_keys.func(make_key(0x20), env)
    check(rc == 1, "Space on partial candidate in normal list accepted")
    check(state.refresh_calls == 1, "Space on partial candidate refreshes")
    check((props.nova_pins or ""):find("0:4:xqle:h:修了\n", 1, true) ~= nil,
        "Space on partial candidate pins 修了[0,4], got: " .. tostring(props.nova_pins))
end

-- 6. Page 2, selected_index=5 (秀了一下[0,8] full sentence), press Space -> returns 2 (Rime commits)
do
    local env, _, _, props, state = make_env({
        input = "xqleyixw",
        selected_index = 5,
        cands = issue50_cands,
        props = { nova_tree = issue50_tree, nova_list = "xqleyixw" },
    })
    local rc = tree_keys.func(make_key(0x20), env)
    check(rc == 2, "Space on full-sentence candidate in normal list returns 2 for Rime commit")
    check(state.refresh_calls == 0 and (props.nova_pins or "") == "", "full-sentence Space does not pin")
end

-- 7. Page 2, press '1' (秀了一下[0,8] full sentence) -> commits full sentence via commit_alternative
do
    local env, _, _, _, state = make_env({
        input = "xqleyixw",
        selected_index = 5,
        cands = issue50_cands,
        props = { nova_tree = issue50_tree, nova_list = "xqleyixw" },
    })
    local rc = tree_keys.func(make_key(string.byte("1")), env)
    check(rc == 1, "page2 digit 1 accepted")
    check(#state.selected_indices == 1 and state.selected_indices[1] == 5,
        "page2 digit 1 selects menu index 5 (秀了一下)")
end

-- 8. Tail segment (seg._start=4, seg._end=8): selecting alt covering [0,4] MUST NOT commit_text/clear
do
    local tail_tree = "0soua2\t0\t4\tyixw\t一夏\0310\t一下\031\0314\t以下\03121\0314"
    local env, ctx, _, props, state = make_env({
        input = "xqleyixw",
        seg_start = 4,
        seg_end = 8,
        selected_index = 0,
        cands = { { text = "一夏", _start = 4, _end = 8 }, { text = "以下", _start = 4, _end = 8 } },
        props = { nova_tree = tail_tree },
    })
    local rc = tree_keys.func(make_key(string.byte("1")), env)
    check(rc == 1, "tail segment digit 1 accepted")
    check(#state.committed == 0 and state.clear_calls == 0,
        "tail segment MUST NOT commit_text or clear confirmed prefix")
    check(ctx.input == "xqleyixw", "ctx.input preserved")
    check(state.refresh_calls == 1, "tail segment refreshes composition")
    check((props.nova_pins or ""):find("0:4:yixw:h:一下\n", 1, true) ~= nil,
        "tail segment pins 一下[0,4], got: " .. tostring(props.nova_pins))
end

-- 9. Normal tree mode (NOT list mode): out-of-range digit MUST NOT select invisible menu candidate
do
    local tree_no_alts = "0wa2\t0\t4\txqle\t修了\03190\n0wa0\t4\t8\tyixw\t一下\03179"
    local env, _, _, props, state = make_env({
        input = "xqleyixw",
        selected_index = 0,
        cands = issue50_cands,
        props = { nova_tree = tree_no_alts, nova_list = "" },
    })
    local rc = tree_keys.func(make_key(string.byte("2")), env)
    check(rc == 1, "tree mode out-of-range digit handled (raw fallback or swallowed)")
    check((props.nova_pins or "") == "" and #state.selected_indices == 0 and state.refresh_calls == 0,
        "tree mode MUST NOT pick invisible menu candidate 休了一下")
end

-- 10. nova_sentences.lua: segment transition seg[0,8] -> seg[4,8] MUST NOT freeze yixw as 修了
do
    require("nova_quanpin").pinyin_to_zrm("yi")
    local props = {
        nova_tree = "0wa2\t0\t4\txqle\t修了\03190\n0wa0\t4\t8\tyixw\t一下\03179",
        nova_tree_input = "xqleyixw",
    }
    local seg = { _start = 4, _end = 8, selected_index = 0, has_tag = function(_, tag) return tag == "abc" end }
    local ctx = {
        input = "xqleyixw",
        composition = { back = function() return seg end, empty = function() return false end },
        get_property = function(_, k) return props[k] or "" end,
        set_property = function(_, k, v) props[k] = v end,
        get_option = function(_, k) return k == "zrm" end,
    }
    local env = {
        tree_enabled = true,
        tree_debug = false,
        lm_enabled = false,
        lm_orange = false,
        word_penalty = 0.0,
        valid = {}, fixes = {},
        cache = {}, cache_size = 0, weights = {}, decoded = {},
        raw = {}, raw_size = 0, orig = {}, aux_chars = {},
        learned_gen = 0, alt = {}, alt_prop = "", fuzzy_sig = "",
        translator = {
            query = function(_, code)
                local dict = {
                    yixw = { "一下", "一夏", "以下" },
                    yi = { "一", "以" },
                    xw = { "下", "夏" },
                }
                local list = dict[code] or {}
                local i = 0
                return {
                    iter = function()
                        return function()
                            i = i + 1
                            if list[i] then
                                return { text = list[i], _start = 0, _end = #code, quality = 10 - i }
                            end
                        end
                    end,
                }
            end,
        },
        engine = {
            context = ctx,
            schema = {
                config = {
                    get_bool = function(_, k) return k == "nova_tree/enabled" end,
                    get_int = function() return nil end,
                    get_string = function() return nil end,
                },
            },
        },
    }

    local yielded = {}
    local orig_yield = yield
    yield = function(c) yielded[#yielded + 1] = c end
    local input_cands = {
        Candidate("sentence", 4, 8, "一下", ""),
        Candidate("sentence", 4, 8, "一夏", ""),
    }
    local input_iter = {
        iter = function()
            local i = 0
            return function()
                i = i + 1
                return input_cands[i]
            end
        end,
    }
    sentences.func(input_iter, env)
    yield = orig_yield

    check(#yielded >= 1, "nova_sentences yielded candidates for tail segment")
    check(yielded[1].text == "一下",
        "tail segment top candidate MUST be 一下 (not stale 修了), got: " .. tostring(yielded[1].text))
    check((props.nova_tree or ""):find("修了", 1, true) == nil,
        "tail segment nova_tree MUST NOT contain stale 修了, got: " .. tostring(props.nova_tree))
    check((props.nova_tree or ""):find("\t0\t4\tyixw\t一下", 1, true) ~= nil,
        "tail segment nova_tree has yixw -> 一下, got: " .. tostring(props.nova_tree))
    check(props.nova_tree_input == "4:8:xqleyixw",
        "nova_tree_input records segment bounds, got: " .. tostring(props.nova_tree_input))
end

os.execute('rm -rf "' .. tmp_root .. '"')
check(#errors == 0, "no log errors: " .. table.concat(errors, "; "))
print(string.format("PASS %d list-selection / segment-transition checks (nova-windows#50)", checks))
