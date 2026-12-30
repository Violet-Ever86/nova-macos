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

-- 11. Unified column + custom nova_candidate_count across Engine 1.0 (nova_sentences + nova_tree_keys) & nova_table
do
    local function parse_tree_first_row(tree_str)
        local line = (tree_str or ""):match("^([^\n]+)")
        if not line then return nil end
        local fields = {}
        for part in (line .. "\t"):gmatch("(.-)\t") do fields[#fields + 1] = part end
        local alts = {}
        for i = 6, #fields do
            if fields[i] ~= "" then alts[#alts + 1] = fields[i] end
        end
        return { flags = fields[1] or "", alts = alts }
    end

    -- 11a. Engine 1.0 nova_sentences: overview & focus share all_alternatives with nova_candidate_count (3..9, clamp, label_start=2)
    local words_12 = { "测试", "侧室", "册式", "策士", "测视", "侧视", "策室", "测式", "厕室", "测事", "策事", "侧事" }
    local function run_s10(extra_props)
        local props = {}
        for k, v in pairs(extra_props or {}) do props[k] = v end
        local seg = { _start = 0, _end = 4, selected_index = 0, has_tag = function(_, tag) return tag == "abc" end }
        local ctx = {
            input = "ceui",
            composition = { back = function() return seg end, empty = function() return false end },
            get_property = function(_, k) return props[k] or "" end,
            set_property = function(_, k, v) props[k] = v end,
            get_option = function(_, k) return k == "zrm" end,
        }
        local env = {
            tree_enabled = true, tree_debug = false, lm_enabled = false, lm_orange = false,
            word_penalty = 0.0, valid = {}, fixes = {},
            cache = {}, cache_size = 0, weights = {}, decoded = {},
            raw = {}, raw_size = 0, deep_chars = {}, deep_chars_size = 0,
            orig = {}, aux_chars = {}, learned_gen = 0, alt = {}, alt_prop = "", fuzzy_sig = "",
            translator = {
                query = function(_, code)
                    local dict = {
                        ceui = words_12,
                        ce = { "测", "策", "侧", "册", "厕" },
                        ui = { "试", "是", "时", "事" },
                    }
                    local list = dict[code] or {}
                    local i = 0
                    return {
                        iter = function()
                            return function()
                                i = i + 1
                                if list[i] then
                                    return { text = list[i], _start = 0, _end = #code, quality = 20 - i }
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
        local orig_yield = yield
        yield = function(_) end
        local cands = { Candidate("sentence", 0, 4, "测试", "") }
        local iter = { iter = function() local i = 0; return function() i = i + 1; return cands[i] end end }
        sentences.func(iter, env)
        yield = orig_yield
        return parse_tree_first_row(props.nova_tree), props
    end

    for _, tc in ipairs({
        { count = "", want = 8 },
        { count = "bad", want = 8 },
        { count = "1", want = 3 },
        { count = "3", want = 3 },
        { count = "5", want = 5 },
        { count = "9", want = 9 },
        { count = "20", want = 9 },
    }) do
        local row_ov = run_s10({ nova_candidate_count = tc.count })
        check(row_ov and row_ov.flags:find("o", 1, true) and row_ov.flags:find("p1/", 1, true) and #row_ov.alts == tc.want,
            string.format("1.0 overview count=%q expected %d alts with o+p1/N, got flags=%s #%d",
                tc.count, tc.want, tostring(row_ov and row_ov.flags), row_ov and #row_ov.alts or -1))
        local row_f = run_s10({ nova_candidate_count = tc.count, nova_cursor = "4" })
        check(row_f and row_f.flags:find("f", 1, true) and row_f.flags:find("p1/", 1, true) and #row_f.alts == tc.want,
            string.format("1.0 focus count=%q expected %d alts with f+p1/N, got flags=%s #%d",
                tc.count, tc.want, tostring(row_f and row_f.flags), row_f and #row_f.alts or -1))
    end

    -- 1.0 number_one_commits (via keymap) caps nova_candidate_count=9 to 8
    local km_dir = tmp_root .. "/km_one/"
    assert(os.execute('mkdir -p "' .. km_dir .. '"'))
    local kf = assert(io.open(km_dir .. "keys.yaml", "w"))
    kf:write("number_one_commits: true\n")
    kf:close()
    local row_cap, props_cap = run_s10({ nova_candidate_count = "9", nova_keymap_dirs = km_dir, nova_plugins_gen = "ls-one" })
    check(props_cap.nova_alt_label_start == "2" and #row_cap.alts == 8 and row_cap.flags:find("p1/", 1, true),
        string.format("1.0 number_one_commits caps 9->8, got label_start=%s #%d (%s)",
            tostring(props_cap.nova_alt_label_start), #row_cap.alts, row_cap.flags))

    -- 11b. nova_tree_keys page_column: full-page overview + total>1 jumps straight to page 2; partial/1-page stays page 1
    local function make_ov_tree(n_alts, page_flag)
        local parts = { "0oa0" .. (page_flag or ""), "0", "4", "ceui", "测试\031" }
        for i = 1, n_alts do parts[#parts + 1] = "词" .. i .. "\031\0314" end
        return table.concat(parts, "\t")
    end
    do
        local env, ctx, _, props = make_env({
            input = "ceui",
            cands = { { text = "测试", _start = 0, _end = 4 } },
            props = { nova_tree = make_ov_tree(8, "p1/3") },
        })
        local rc = tree_keys.func(make_key(0xff56), env) -- PageDown
        check(rc == 1 and ctx:get_property("nova_cursor") == "4"
            and props.nova_alt_page == "1:4:ceui" and (props.nova_list or "") == "",
            "1.0 PageDown on full 8-alt p1/3 overview must focus and jump straight to page 2, got cursor="
                .. tostring(props.nova_cursor) .. " page=" .. tostring(props.nova_alt_page))
    end
    do
        local env, ctx, _, props = make_env({
            input = "ceui",
            cands = { { text = "测试", _start = 0, _end = 4 } },
            props = { nova_tree = make_ov_tree(5, "p1/2"), nova_candidate_count = "5" },
        })
        local rc = tree_keys.func(make_key(0xff56), env)
        check(rc == 1 and props.nova_alt_page == "1:4:ceui",
            "1.0 PageDown with custom count=5 on 5-alt p1/2 must jump straight to page 2, got " .. tostring(props.nova_alt_page))
    end
    do
        local env, _, _, props = make_env({
            input = "ceui",
            cands = { { text = "测试", _start = 0, _end = 4 } },
            props = { nova_tree = make_ov_tree(5, ""), nova_candidate_count = "5" },
        })
        local rc = tree_keys.func(make_key(0xff56), env)
        check(rc == 1 and props.nova_cursor == "4" and (props.nova_alt_page or "") == "",
            "1.0 PageDown on 1-page overview must focus on page 1, got page=" .. tostring(props.nova_alt_page))
    end

    -- 11c. Pure shape-code nova_table: single-block overview & focused block honor nova_candidate_count (3..9, clamp, label_start=2)
    local tbl_dir = tmp_root .. "/tbl/"
    assert(os.execute('mkdir -p "' .. tbl_dir .. '"'))
    local mf = assert(io.open(tbl_dir .. "manifest.yaml", "w"))
    mf:write("id: test-tbl\ntype: table\nname: 测试形码\nmax_code_len: 4\nalphabet: abcdefghijklmnopqrstuvwxy\ndelimiter: ';'\n")
    mf:close()
    local tf = assert(io.open(tbl_dir .. "table.tsv", "w"))
    for i = 1, 12 do tf:write("aaaa\t字" .. i .. "\n") end
    tf:close()

    local nova_table = require("nova_table")
    local function run_table(extra_props)
        local props = {
            nova_layout_type = "table",
            nova_layout = "test-tbl",
            nova_layout_dir = tbl_dir,
            nova_plugins_gen = "tbl-cc",
        }
        for k, v in pairs(extra_props or {}) do props[k] = v end
        local seg = { _start = 0, _end = 4, has_tag = function(_, t) return t == "nova_table" end }
        local ctx = {
            input = "aaaa", caret_pos = 4,
            composition = { back = function() return seg end, empty = function() return false end },
            get_property = function(_, k) return props[k] or "" end,
            set_property = function(_, k, v) props[k] = v end,
            get_option = function() return false end,
            is_composing = function() return true end,
            commit = function() end, clear = function() end,
            refresh_non_confirmed_composition = function() end,
        }
        local env = { engine = { context = ctx, commit_text = function() end } }
        local orig_yield = yield
        yield = function(_) end
        nova_table.func("aaaa", seg, env)
        yield = orig_yield
        return parse_tree_first_row(props.nova_tree), props
    end

    for _, tc in ipairs({
        { count = "", want = 8 },
        { count = "2", want = 3 },
        { count = "4", want = 4 },
        { count = "9", want = 9 },
        { count = "99", want = 9 },
    }) do
        local r_ov = run_table({ nova_candidate_count = tc.count })
        check(r_ov and r_ov.flags:find("o", 1, true) and #r_ov.alts == tc.want,
            string.format("nova_table overview count=%q expected %d alts, got #%d", tc.count, tc.want, r_ov and #r_ov.alts or -1))
        local r_f = run_table({ nova_candidate_count = tc.count, nova_table_focus = "1" })
        check(r_f and r_f.flags:find("f", 1, true) and #r_f.alts == tc.want,
            string.format("nova_table focus count=%q expected %d alts, got #%d", tc.count, tc.want, r_f and #r_f.alts or -1))
    end
    local r_tcap = run_table({ nova_candidate_count = "9", nova_keymap_dirs = km_dir, nova_plugins_gen = "tbl-one" })
    check(r_tcap and #r_tcap.alts == 8,
        "nova_table number_one_commits must cap 9->8, got #" .. tostring(r_tcap and #r_tcap.alts))
end

os.execute('rm -rf "' .. tmp_root .. '"')
check(#errors == 0, "no log errors: " .. table.concat(errors, "; "))
print(string.format("PASS %d list-selection / segment-transition checks (nova-windows#50)", checks))
