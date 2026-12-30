-- Input-Box 内置留框暂存（nova_input_box=1）全套单测。
-- Run from nova-macos/: lua scripts/test-input-box.lua (Lua 5.3+).
package.path = "nova-schema/lua/?.lua;" .. package.path

local tmp_root = os.tmpname()
os.remove(tmp_root)
local user_dir = tmp_root .. "/user"
local km_dir = tmp_root .. "/keymap/"
assert(os.execute('mkdir -p "' .. user_dir .. '" "' .. km_dir .. '"'))

local function cleanup()
    os.execute('rm -rf "' .. tmp_root .. '"')
end

rime_api = {
    get_user_data_dir = function() return user_dir end,
    get_shared_data_dir = function() return "." end,
}
log = { info = function() end, warning = function() end, error = function() end }
KeyEvent = function(b) return { byte = b } end

local function write_file(p, content)
    local f = assert(io.open(p, "wb"))
    f:write(content)
    f:close()
end

write_file(km_dir .. "keys.yaml", "pending_punctuation: true\n")

local pend = require("nova_pending_punctuation")
local raw_keys = require("nova_raw_keys")
local quanpin = require("nova_quanpin")
local ps = require("nova_phonoshape")
local learned = require("nova_learned")

local BACKSPACE, ESCAPE, RETURN, SPACE = 0xff08, 0xff1b, 0xff0d, 0x20
local TAB, END_KEY = 0xff09, 0xff57

local passed = 0
local function check(cond, msg)
    if not cond then
        cleanup()
        error("FAIL: " .. tostring(msg), 2)
    end
    passed = passed + 1
end

local function make_key(code, mods)
    mods = mods or {}
    return {
        keycode = code,
        release = function() return mods.release == true end,
        shift = function() return mods.shift == true end,
        alt = function() return mods.alt == true end,
        ctrl = function() return mods.ctrl == true end,
        super = function() return mods.super == true end,
    }
end

local HALF_PUNCT = {
    [","] = "，", ["."] = "。", ["?"] = "？", ["!"] = "！",
    [":"] = "：", [";"] = "；", ["\\"] = "、",
}
local FULL_PUNCT = {
    [","] = "，", ["."] = "。", ["?"] = "？", ["!"] = "！",
    [":"] = "：", [";"] = "；", ["\\"] = "＼",
}

local function make_harness()
    local commits, replayed = {}, {}
    local update_cbs, option_cbs, commit_cbs = {}, {}, {}

    local ctx = {
        input = "",
        caret_pos = 0,
        clause_text = "",
        properties = {},
        options = { zrm = true },
        top_cand = nil,
    }

    local function fire_update()
        for _, cb in ipairs(update_cbs) do cb(ctx) end
    end

    ctx.update_notifier = {
        connect = function(_, cb)
            update_cbs[#update_cbs + 1] = cb
            return { disconnect = function() end }
        end,
    }
    ctx.option_update_notifier = {
        connect = function(_, cb)
            option_cbs[#option_cbs + 1] = cb
            return { disconnect = function() end }
        end,
    }
    ctx.commit_notifier = {
        connect = function(_, cb)
            commit_cbs[#commit_cbs + 1] = cb
            return { disconnect = function() end }
        end,
    }

    ctx.composition = {
        empty = function() return ctx.input == "" end,
        back = function()
            if ctx.input == "" then return nil end
            local cand = ctx.top_cand or { text = ctx.clause_text, _end = #ctx.input, start = 0, _start = 0 }
            return {
                start = 0,
                _start = 0,
                _end = #ctx.input,
                selected_index = 0,
                has_tag = function(_, tag) return tag == "nova_ps" end,
                menu = {
                    prepare = function(_, n) return cand.text ~= "" and 1 or 0 end,
                    get_candidate_at = function(_, i) return i == 0 and cand or nil end,
                },
            }
        end,
    }

    function ctx:get_property(k) return self.properties[k] or "" end
    function ctx:set_property(k, v) self.properties[k] = v end
    function ctx:get_option(k) return self.options[k] == true end
    function ctx:set_option(k, v)
        self.options[k] = v == true
        for _, cb in ipairs(option_cbs) do cb(self, k) end
    end
    function ctx:is_composing()
        return self.input ~= "" or self:get_property("nova_pending_prefix") ~= ""
    end
    function ctx:get_commit_text()
        local prefix = self:get_property("nova_pending_prefix")
        local body = self.input ~= "" and self.clause_text or ""
        return prefix .. body
    end
    function ctx:clear()
        self.properties["nova_pending_prefix"] = ""
        self.input = ""
        self.caret_pos = 0
        self.clause_text = ""
        fire_update()
    end
    function ctx:commit()
        local text = self:get_commit_text()
        for _, cb in ipairs(commit_cbs) do cb(self) end
        commits[#commits + 1] = text
        self:clear()
    end
    function ctx:push_input(s)
        self.input = self.input .. s
        self.caret_pos = #self.input
    end
    function ctx:pop_input(n)
        self.input = self.input:sub(1, math.max(0, #self.input - n))
        self.caret_pos = #self.input
    end
    function ctx:refresh_non_confirmed_composition() end

    local engine = {
        context = ctx,
        schema = {
            config = {
                get_string = function(_, path)
                    local shape, ch = path:match("^punctuator/(%a+_shape)/(.+)$")
                    if not shape then return nil end
                    ch = ch:gsub("/commit$", "")
                    return shape == "full_shape" and FULL_PUNCT[ch] or HALF_PUNCT[ch]
                end,
                get_bool = function() return true end,
            },
        },
        commit_text = function(_, text)
            local pending = ctx:get_property("nova_pending_prefix")
            if pending ~= "" then
                text = pending .. text
                ctx:set_property("nova_pending_prefix", "")
            end
            commits[#commits + 1] = text
        end,
        process_key = function(_, ev)
            replayed[#replayed + 1] = ev.byte
            ctx.input = ctx.input .. ev.byte
            ctx.caret_pos = #ctx.input
            return true
        end,
    }

    local env = { engine = engine }
    pend.init(env)

    local function set_clause(input, text, qp_raw)
        ctx.input = input
        ctx.caret_pos = #input
        ctx.clause_text = text
        ctx:set_property("nova_qp_raw", qp_raw or "")
    end

    local function press(code, mods)
        return pend.func(make_key(code, mods), env)
    end

    return {
        ctx = ctx,
        env = env,
        commits = commits,
        replayed = replayed,
        set_clause = set_clause,
        press = press,
        finish = function() pend.fini(env) end,
    }
end

-- =========================================================================
-- 1. Default mode (nova_input_box != "1", pending_punctuation plugin OFF)
-- =========================================================================
do
    local h = make_harness()
    h.ctx:set_property("nova_input_box", "0")
    h.ctx:set_property("nova_keymap_dirs", "")
    h.ctx:set_property("nova_plugins_gen", "box-default-1")
    h.set_clause("nihk", "你好")

    -- Punctuation passes through (return 2)
    for _, ch in ipairs({ ",", ".", "?", "!", ":", ";", "\\" }) do
        check(h.press(string.byte(ch)) == 2, "default mode passes punct " .. ch)
        check(h.ctx:get_property("nova_pending_prefix") == "", "default mode does not stage " .. ch)
    end
    -- Digits (main + keypad) pass through
    for d = 0, 9 do
        check(h.press(0x30 + d) == 2, "default mode passes main digit " .. d)
        check(h.press(0xffb0 + d) == 2, "default mode passes keypad digit " .. d)
    end
    -- '@' passes through
    check(h.press(0x40) == 2, "default mode passes @")
    -- nova_raw_keys still turns '0' into raw mode when nova_input_box != "1"
    h.set_clause("abc", "啊不错")
    check(raw_keys.func(make_key(0x30), h.env) == 1, "default mode raw_keys enters raw on 0")
    check(h.ctx.input == "abc0" and h.ctx:get_property("nova_raw_str") == "abc0", "default mode raw_keys set abc0")
    h.finish()
end

-- =========================================================================
-- 2. Existing pending-punctuation plugin (nova_input_box=0, plugin ON)
-- =========================================================================
do
    local h = make_harness()
    h.ctx:set_property("nova_input_box", "0")
    h.ctx:set_property("nova_keymap_dirs", km_dir)
    h.ctx:set_property("nova_plugins_gen", "box-plugin-only-1")

    -- Punctuation stages
    h.set_clause("nihk", "你好")
    check(h.press(string.byte(",")) == 1, "plugin-only stages comma")
    check(h.ctx:get_property("nova_pending_prefix") == "你好，", "plugin-only prefix is 你好，")

    -- Digits do NOT stage (neither after prefix nor during clause)
    check(h.press(0x31) == 2, "plugin-only passes digit 1 with prefix only")
    check(h.press(0xffb1) == 2, "plugin-only passes keypad 1 with prefix only")
    h.set_clause("jintian", "今天")
    check(h.press(0x33) == 2, "plugin-only passes digit 3 during clause")
    check(h.press(0x30) == 2, "plugin-only passes digit 0 during clause")

    -- phonoshape en_prose / code still yields to nova_raw_keys when box_mode is off
    h.ctx:set_property("nova_layout_type", "phonoshape")
    h.ctx:set_property("nova_ctx_mode", "en_prose")
    h.set_clause("hello", "hello")
    check(h.press(string.byte(".")) == 2, "plugin-only yields en_prose period to nova_raw_keys")
    h.ctx:set_property("nova_ctx_mode", "code")
    check(h.press(string.byte("(")) == 2, "plugin-only yields code '(' to nova_raw_keys")

    -- Default-mode regression checks: box_mode-only guards must NOT alter plugin-only behavior
    h.ctx:set_property("nova_layout_type", "")
    h.ctx:set_property("nova_ctx_mode", "zh")
    h.ctx:clear()
    h.set_clause("jintian", "今天")
    h.ctx:set_property("nova_list", "jintian")
    check(h.press(string.byte(",")) == 1 and h.ctx:get_property("nova_pending_prefix") == "今天，",
        "plugin-only default mode still stages comma when nova_list == input")
    h.ctx:set_property("nova_list", "")
    h.ctx:clear()
    h.set_clause("john.smith", "john.smith")
    h.ctx:set_property("nova_raw_str", "john.")
    check(h.press(string.byte(".")) == 1 and h.ctx:get_property("nova_pending_prefix") == "john.smith。",
        "plugin-only default mode still stages period even when nova_raw_str is active")
    h.ctx:set_property("nova_raw_str", "")
    h.ctx:clear()
    h.ctx:set_property("nova_ps_focus", "1")
    h.set_clause("abc", "啊不错")
    check(raw_keys.func(make_key(0x30), h.env) == 1 and h.ctx.input == "abc0",
        "default mode raw_keys does not gate 0 on nova_ps_focus when box_mode is off")
    h.ctx:set_property("nova_ps_focus", "")
    h.ctx:set_property("nova_raw_str", "")
    h.finish()
end

-- =========================================================================
-- 3. Input-Box mode: Punctuation staging & exclusions
-- =========================================================================
do
    local h = make_harness()
    h.ctx:set_property("nova_input_box", "1")
    h.ctx:set_property("nova_keymap_dirs", "")
    h.ctx:set_property("nova_plugins_gen", "box-punct-1")

    -- Standalone punct with empty box passes through
    check(h.press(string.byte(",")) == 2, "box_mode passes standalone comma")
    check(h.press(string.byte(".")) == 2, "box_mode passes standalone period")

    -- Stage all standard marks in zh mode
    h.set_clause("nihk", "你好")
    check(h.press(string.byte(",")) == 1, "box_mode stages comma")
    check(h.ctx:get_property("nova_pending_prefix") == "你好，" and h.ctx.input == "", "staged 你好，")
    h.set_clause("shijie", "世界")
    check(h.press(string.byte("!")) == 1, "box_mode stages exclamation")
    check(h.ctx:get_property("nova_pending_prefix") == "你好，世界！", "staged 你好，世界！")
    -- Consecutive punctuation when input == "" and prefix ~= ""
    check(h.press(string.byte("?")) == 1, "box_mode stages consecutive ?")
    check(h.ctx:get_property("nova_pending_prefix") == "你好，世界！？", "staged consecutive ?")
    -- Backspace removes only consecutive ? without replaying
    check(h.press(BACKSPACE) == 1, "bs pops consecutive ?")
    check(h.ctx:get_property("nova_pending_prefix") == "你好，世界！" and h.ctx.input == "", "bs left 你好，世界！")

    -- Space commits all once
    check(h.press(SPACE) == 1, "space commits staged prefix")
    check(h.commits[#h.commits] == "你好，世界！" and h.ctx:get_property("nova_pending_prefix") == "", "committed once")

    -- ascii_punct stages ASCII punctuation
    h.ctx:set_option("ascii_punct", true)
    h.set_clause("nihk", "你好")
    check(h.press(string.byte(",")) == 1 and h.ctx:get_property("nova_pending_prefix") == "你好,", "ascii_punct comma")
    h.ctx:set_option("ascii_punct", false)
    h.ctx:clear()

    -- Exclusions: semicolon in mspy / sogou / table
    quanpin.active_layout(h.ctx)
    h.ctx:set_option("zrm", false)
    h.ctx:set_option("mspy", true)
    h.ctx:set_property("nova_layout", "mspy")
    h.set_clause("b", "不", "b")
    check(h.press(string.byte(";")) == 2, "mspy semicolon excluded")
    h.ctx:set_option("mspy", false)
    h.ctx:set_option("sogou", true)
    h.ctx:set_property("nova_layout", "sogou")
    check(h.press(string.byte(";")) == 2, "sogou semicolon excluded")
    h.ctx:set_option("sogou", false)
    h.ctx:set_option("zrm", true)
    h.ctx:set_property("nova_layout", "zrm")
    h.ctx:set_property("nova_layout_type", "table")
    check(h.press(string.byte(";")) == 2, "table semicolon excluded")
    h.ctx:set_property("nova_layout_type", "")

    -- Exclusions: URLs and active email
    h.set_clause("www", "www")
    check(h.press(string.byte(".")) == 2, "www. excluded")
    for _, scheme in ipairs({ "http", "https", "ftp", "mailto", "file" }) do
        h.set_clause(scheme, scheme)
        check(h.press(string.byte(":")) == 2, scheme .. ": excluded")
    end
    h.set_clause("user@gmail", "user@gmail")
    check(h.press(string.byte(".")) == 2, "email domain dot excluded")
    h.set_clause("www.example", "www.example")
    check(h.press(string.byte(".")) == 2, "www.example. excluded")

    -- Exclusions: cursor not at end
    h.set_clause("nihk", "你好")
    h.ctx.caret_pos = 2
    check(h.press(string.byte(",")) == 2, "caret mid-input excludes punct")
    h.ctx.caret_pos = 4

    -- Exclusions: Engine 2.0 internal keys (/ ; [ ` ') during active composition
    h.ctx:set_property("nova_layout_type", "phonoshape")
    h.set_clause("nihk", "你好")
    for _, kc in ipairs({ 0x2f, 0x3b, 0x5b, 0x60, 0x27 }) do
        check(h.press(kc) == 2, string.format("Engine 2.0 internal key 0x%02x excluded while composing", kc))
    end

    -- Engine 2.0 en_prose & code ASCII punctuation staged inside input box
    h.ctx:set_property("nova_ctx_mode", "en_prose")
    h.set_clause("hello", "hello")
    check(h.press(string.byte(",")) == 1 and h.ctx:get_property("nova_pending_prefix") == "hello,", "en_prose stages ASCII comma")
    check(h.press(string.byte("-")) == 1 and h.ctx:get_property("nova_pending_prefix") == "hello,-", "en_prose stages ASCII hyphen after prefix")
    -- Engine 2.0 apostrophe protected during active composition (let's)
    h.set_clause("let", "let")
    check(h.press(string.byte("'")) == 2, "en_prose protects apostrophe during active clause")
    h.ctx:clear()

    h.ctx:set_property("nova_ctx_mode", "code")
    h.set_clause("foo", "foo")
    check(h.press(string.byte("(")) == 1 and h.ctx:get_property("nova_pending_prefix") == "foo(", "code stages ASCII '('")
    h.set_clause("bar", "bar")
    check(h.press(string.byte(")")) == 1 and h.ctx:get_property("nova_pending_prefix") == "foo(bar)", "code stages ASCII ')'")
    check(h.press(string.byte("=")) == 1 and h.ctx:get_property("nova_pending_prefix") == "foo(bar)=", "code stages ASCII '='")
    check(h.press(string.byte("]")) == 1 and h.ctx:get_property("nova_pending_prefix") == "foo(bar)=]", "code stages ASCII ']' when unfocused")
    -- Verify nova_raw_keys does NOT prematurely commit in code/en_prose when box_mode is on
    local commits_before = #h.commits
    check(raw_keys.func(make_key(string.byte(".")), h.env) == 2, "raw_keys does not commit prefix+punct in box_mode")
    check(#h.commits == commits_before, "no premature commit by raw_keys")
    h.set_clause("baz", "baz")
    check(raw_keys.func(make_key(string.byte("=")), h.env) == 2, "raw_keys does not commit active clause punct in code box_mode")
    check(#h.commits == commits_before, "still no premature commit by raw_keys")
    -- C: drive letter stages ASCII colon in box_mode
    h.ctx:clear()
    h.ctx:set_property("nova_ctx_mode", "zh")
    h.set_clause("C", "C")
    check(h.press(string.byte(":")) == 1 and h.ctx:get_property("nova_pending_prefix") == "C:", "C: stages ASCII colon in box_mode")
    h.finish()
end

-- =========================================================================
-- 4. Input-Box mode: Digits 0-9 & Keypad 0xffb0..0xffb9
-- =========================================================================
do
    local h = make_harness()
    h.ctx:set_property("nova_input_box", "1")
    h.ctx:set_property("nova_keymap_dirs", "")
    h.ctx:set_property("nova_plugins_gen", "box-digits-1")

    -- Standalone digits pass through when box is empty
    for d = 0, 9 do
        check(h.press(0x30 + d) == 2, "box_mode empty passes main digit " .. d)
        check(h.press(0xffb0 + d) == 2, "box_mode empty passes keypad digit " .. d)
    end

    -- jintian + 3 + dian + Space => "今天3点" (even with overview candidate column in nova_tree!)
    h.set_clause("jintian", "今天", "jintian")
    h.ctx:set_property("nova_tree", "0oa0\t0\t7\tjintian\t今天\031\t进天\031\0317\0310")
    check(h.press(string.byte("3")) == 1, "box_mode stages digit 3 despite overview column")
    check(h.ctx:get_property("nova_pending_prefix") == "今天3" and h.ctx.input == "", "prefix is 今天3")
    check(#h.commits == 0, "no commit on digit 3")
    h.set_clause("dian", "点", "dian")
    h.ctx:commit()
    check(h.commits[#h.commits] == "今天3点", "commit produced 今天3点")
    check(h.ctx:get_property("nova_pending_prefix") == "", "prefix cleared after commit")

    -- Consecutive digits 2026 (mix main & keypad including 0)
    h.set_clause("jintian", "今天")
    check(h.press(0x32) == 1, "stage 2")
    check(h.press(0x30) == 1, "stage 0")
    check(h.press(0xffb2) == 1, "stage keypad 2")
    check(h.press(0xffb6) == 1, "stage keypad 6")
    check(h.ctx:get_property("nova_pending_prefix") == "今天2026", "consecutive digits 今天2026")
    check(#h.commits == 1, "consecutive digits never prematurely commit")
    -- Punctuation after consecutive digits
    check(h.press(string.byte(",")) == 1, "comma after digits stages")
    check(h.ctx:get_property("nova_pending_prefix") == "今天2026，", "prefix is 今天2026，")
    -- Enter commits all once
    check(h.press(RETURN) == 1, "Enter commits staged digits+punct")
    check(h.commits[#h.commits] == "今天2026，", "Enter committed 今天2026，")

    -- Main keyboard 0 during clause stages (and nova_raw_keys does NOT hijack 0 in box_mode)
    h.set_clause("abc", "啊不错")
    check(raw_keys.func(make_key(0x30), h.env) == 2, "raw_keys yields 0 in box_mode")
    check(h.press(0x30) == 1 and h.ctx:get_property("nova_pending_prefix") == "啊不错0", "box_mode stages 0")
    h.ctx:clear()

    -- Digits during active email / URL / nova_raw_str / table literal pass through
    h.set_clause("zhangsan123@", "zhangsan123@")
    check(h.press(0x31) == 2, "digit in email domain passes through")
    h.set_clause("http://", "http://")
    check(h.press(0x31) == 2, "digit in URL passes through")
    h.set_clause("john.smith", "john.smith")
    h.ctx:set_property("nova_raw_str", "john.")
    check(h.press(0x32) == 2, "digit in active nova_raw_str passes through")
    h.ctx:set_property("nova_raw_str", "")
    h.ctx:set_property("nova_layout_type", "table")
    h.set_clause("`v", "`v")
    check(h.press(0x32) == 2, "digit inside table backtick literal passes through")
    h.ctx:set_property("nova_layout_type", "")
    h.finish()
end

-- =========================================================================
-- 5. Focused block digit selection (Engine 1.0, Engine 2.0, Table)
-- =========================================================================
do
    local h = make_harness()
    h.ctx:set_property("nova_input_box", "1")
    h.ctx:set_property("nova_plugins_gen", "box-focus-1")
    h.set_clause("jintian", "今天")

    -- Unfocused: is_block_focused is false -> digit stages
    check(pend.is_block_focused(h.ctx) == false, "unfocused initially")

    -- Engine 1.0 focus via nova_cursor
    h.ctx:set_property("nova_cursor", "4")
    check(pend.is_block_focused(h.ctx) == true, "Engine 1.0 nova_cursor focused")
    for d = 1, 9 do
        check(h.press(0x30 + d) == 2, "Engine 1.0 focused passes digit " .. d)
        check(h.press(0xffb0 + d) == 2, "Engine 1.0 focused passes keypad " .. d)
    end
    check(h.press(string.byte(",")) == 2, "Engine 1.0 focused passes comma")
    check(h.ctx:get_property("nova_pending_prefix") == "", "focused digit did not stage")
    h.ctx:set_property("nova_cursor", "")

    -- Engine 1.0 open candidate list via nova_list
    h.ctx:set_property("nova_list", "jintian")
    check(pend.is_block_focused(h.ctx) == true, "nova_list open treated as focused")
    check(h.press(0x32) == 2, "nova_list open passes digit 2")
    h.ctx:set_property("nova_list", "")

    -- Engine 2.0 focus via nova_ps_focus (even if nova_cursor is empty!)
    h.ctx:set_property("nova_layout_type", "phonoshape")
    h.ctx:set_property("nova_ps_focus", "1")
    check(pend.is_block_focused(h.ctx) == true, "Engine 2.0 nova_ps_focus focused")
    check(h.press(0x32) == 2, "Engine 2.0 focused passes digit 2")
    check(h.press(0xffb2) == 2, "Engine 2.0 focused passes keypad 2")
    check(h.press(string.byte(",")) == 2, "Engine 2.0 focused passes comma")
    h.ctx:set_property("nova_ps_focus", "")
    check(pend.is_block_focused(h.ctx) == false, "Engine 2.0 focus cleared")

    -- Verify real nova_phonoshape.keys Tab sets nova_ps_focus & End/Escape clears it
    h.set_clause("nihk", "你好")
    h.ctx:set_property("nova_tree", "0a0\t0\t2\tni\t你\031\t拟\031\0312\0310\n0a0\t2\t4\thk\t好\031\t号\031\0314\0312")
    check(ps.keys(make_key(TAB), h.ctx) == 1, "phonoshape Tab accepted")
    check(h.ctx:get_property("nova_ps_focus") == "1" and pend.is_block_focused(h.ctx) == true,
        "phonoshape Tab makes is_block_focused true")
    check(h.press(0x31) == 2, "digit 1 passes through after phonoshape Tab")
    check(ps.keys(make_key(END_KEY), h.ctx) == 1, "phonoshape End accepted")
    check(h.ctx:get_property("nova_ps_focus") == "" and h.ctx:get_property("nova_cursor") == ""
        and pend.is_block_focused(h.ctx) == false,
        "phonoshape End clears focus")
    check(h.press(0x33) == 1 and h.ctx:get_property("nova_pending_prefix") == "你好3",
        "digit 3 stages again after phonoshape End")
    h.ctx:clear()

    -- Table focus via nova_table_focus
    h.ctx:set_property("nova_layout_type", "table")
    h.set_clause("abcd", "测试")
    h.ctx:set_property("nova_table_focus", "1")
    check(pend.is_block_focused(h.ctx) == true, "table focus detected")
    check(h.press(0x31) == 2, "table focused passes digit 1")
    h.finish()
end

-- =========================================================================
-- 6. Email '@' restoration (#83)
-- =========================================================================
do
    local h = make_harness()
    h.ctx:set_property("nova_input_box", "1")
    h.ctx:set_property("nova_plugins_gen", "box-email-1")

    -- Case A1: zhangsan123@ (ZRM / direct)
    h.set_clause("zhangsan", "张三")
    check(h.press(0x31) == 1 and h.press(0x32) == 1 and h.press(0x33) == 1, "stage zhangsan123")
    check(h.ctx:get_property("nova_pending_prefix") == "张三123", "staged 张三123")
    check(h.press(0x40) == 1, "email @ restores zhangsan123@")
    check(h.ctx:get_property("nova_pending_prefix") == "", "prefix rewound to empty")
    check(h.ctx.input == "zhangsan123@" and h.ctx:get_property("nova_raw_str") == "zhangsan123@",
        "raw_keys entered zhangsan123@")
    -- Domain digits and dot pass through to recognizer
    check(h.press(0x31) == 2 and h.press(string.byte(".")) == 2, "domain 1 and . pass through")
    h.ctx:clear()
    h.ctx:set_property("nova_raw_str", "")

    -- Case A2: quanpin zhangsan123@ uses nova_qp_raw (not internal double-pinyin code)
    h.ctx:set_option("zrm", false)
    h.ctx:set_option("quanpin", true)
    h.set_clause("vhsv", "张三", "zhangsan")
    check(h.press(0x31) == 1 and h.press(0x32) == 1 and h.press(0x33) == 1, "qp stage 123")
    check(h.press(0x40) == 1, "qp email @ restores")
    check(h.ctx.input == "zhangsan123@" and h.ctx:get_property("nova_pending_prefix") == "",
        "qp restored raw zhangsan123@ not vhsv123@")
    h.ctx:clear()
    h.ctx:set_property("nova_raw_str", "")
    h.ctx:set_option("quanpin", false)
    h.ctx:set_option("zrm", true)

    -- Case A3a: 发给zhangsan123@ (earlier Chinese prefix in nova_pending_prefix)
    h.ctx:set_property("nova_pending_prefix", "发给")
    h.set_clause("zhangsan", "张三")
    check(h.press(0x31) == 1 and h.press(0x32) == 1 and h.press(0x33) == 1, "stage after 发给")
    check(h.ctx:get_property("nova_pending_prefix") == "发给张三123", "prefix is 发给张三123")
    check(h.press(0x40) == 1, "email @ restores with 发给 preserved")
    check(h.ctx:get_property("nova_pending_prefix") == "发给", "preserved earlier Chinese prefix 发给")
    check(h.ctx.input == "zhangsan123@", "restored zhangsan123@")
    h.ctx.clause_text = "zhangsan123@qq.com"
    h.ctx:commit()
    check(h.commits[#h.commits] == "发给zhangsan123@qq.com", "final commit is 发给zhangsan123@qq.com")
    h.ctx:set_property("nova_raw_str", "")

    -- Case A3b: 发给，zhangsan123@ (earlier clause+punct in env.previous stays intact for Backspace!)
    h.set_clause("fagei", "发给")
    check(h.press(string.byte(",")) == 1, "stage 发给，")
    h.set_clause("zhangsan", "张三")
    check(h.press(0x31) == 1 and h.press(0x32) == 1 and h.press(0x33) == 1, "stage 张三123 after 发给，")
    check(h.press(0x40) == 1, "restore zhangsan123@ after 发给，")
    check(h.ctx:get_property("nova_pending_prefix") == "发给，", "prefix restored to 发给，")
    check(h.ctx.input == "zhangsan123@", "input is zhangsan123@")
    check(#h.env.previous == 1 and h.env.previous[1].raw == "fagei", "earlier env.previous entry preserved")
    h.ctx:clear()
    h.ctx:set_property("nova_raw_str", "")

    -- Case A4: 今天3 + zhangsan123@ does NOT swallow earlier 今天3
    h.set_clause("jintian", "今天")
    check(h.press(0x33) == 1, "stage 今天3")
    h.set_clause("zhangsan", "张三")
    check(h.press(0x31) == 1 and h.press(0x32) == 1, "stage 张三12")
    check(h.press(0x40) == 1, "restore zhangsan12@ after 今天3")
    check(h.ctx:get_property("nova_pending_prefix") == "今天3", "今天3 preserved")
    check(h.ctx.input == "zhangsan12@", "only zhangsan12@ restored")
    h.ctx:clear()
    h.ctx:set_property("nova_raw_str", "")

    -- Case A5: abc0@
    h.set_clause("abc", "啊不错")
    check(h.press(0x30) == 1 and h.press(0x40) == 1, "abc0@ restores")
    check(h.ctx.input == "abc0@" and h.ctx:get_property("nova_pending_prefix") == "", "abc0@ exact")
    h.ctx:clear()
    h.ctx:set_property("nova_raw_str", "")

    -- Case A6 (negative): 发给， + 123 + @ (no ASCII clause before digits)
    h.set_clause("fagei", "发给")
    check(h.press(string.byte(",")) == 1, "stage 发给，")
    check(h.press(0x31) == 1 and h.press(0x32) == 1, "stage 12 after comma")
    check(h.press(0x40) == 2, "@ does not restore when no ASCII clause precedes digits")
    check(h.ctx:get_property("nova_pending_prefix") == "发给，12", "prefix untouched")
    h.ctx:clear()

    -- Case A7 (negative): zhangsan123 + , + @ (punctuation breaks digit run)
    h.set_clause("zhangsan", "张三")
    check(h.press(0x31) == 1 and h.press(string.byte(",")) == 1, "stage 张三1，")
    check(h.press(0x40) == 2, "@ does not restore across punctuation")
    check(h.ctx:get_property("nova_pending_prefix") == "张三1，", "prefix untouched")
    h.ctx:clear()

    -- Case B: zhangsan@ with ctx.input ~= "" preserves earlier nova_pending_prefix
    h.set_clause("fagei", "发给")
    check(h.press(string.byte(",")) == 1, "stage 发给，")
    h.ctx:set_option("zrm", false)
    h.ctx:set_option("quanpin", true)
    h.set_clause("vhsv", "张三", "zhangsan")
    check(h.press(0x40) == 2, "Case B passes @ to nova_raw_keys")
    check(raw_keys.func(make_key(0x40), h.env) == 1, "nova_raw_keys handles Case B @")
    check(h.ctx.input == "zhangsan@" and h.ctx:get_property("nova_pending_prefix") == "发给，",
        "Case B kept 发给， and entered zhangsan@")
    h.finish()
end

-- =========================================================================
-- 7. Backspace undo, Escape clear, ascii_mode switch, learning prefix strip
-- =========================================================================
do
    local h = make_harness()
    h.ctx:set_property("nova_input_box", "1")
    h.ctx:set_property("nova_plugins_gen", "box-edit-1")

    -- Backspace step-by-step undo across consecutive digits + clause
    h.set_clause("jintian", "今天")
    check(h.press(0x32) == 1 and h.press(0x30) == 1 and h.press(0x32) == 1 and h.press(0x36) == 1, "stage 2026")
    check(h.ctx:get_property("nova_pending_prefix") == "今天2026", "prefix 今天2026")
    check(h.press(BACKSPACE) == 1 and h.ctx:get_property("nova_pending_prefix") == "今天202" and h.ctx.input == "", "bs1 -> 今天202")
    check(h.press(BACKSPACE) == 1 and h.ctx:get_property("nova_pending_prefix") == "今天20" and h.ctx.input == "", "bs2 -> 今天20")
    check(h.press(BACKSPACE) == 1 and h.ctx:get_property("nova_pending_prefix") == "今天2" and h.ctx.input == "", "bs3 -> 今天2")
    local replay_start = #h.replayed
    check(h.press(BACKSPACE) == 1 and h.ctx:get_property("nova_pending_prefix") == "", "bs4 pops clause")
    local replayed_str = table.concat(h.replayed, "", replay_start + 1)
    check(replayed_str == "jintian" and h.ctx.input == "jintian", "bs4 replayed jintian")

    -- Escape clears BOTH current clause AND nova_pending_prefix AND env.previous
    h.set_clause("jintian", "今天")
    check(h.press(0x33) == 1, "stage 今天3")
    h.set_clause("dian", "点")
    check(h.press(ESCAPE) == 1, "Escape accepted")
    check(h.ctx.input == "" and h.ctx:get_property("nova_pending_prefix") == "" and #h.env.previous == 0,
        "Escape cleared clause, prefix, and undo stack")
    check(#h.commits == 0, "Escape did not commit")

    -- Switching ascii_mode commits staged prefix without loss
    h.set_clause("jintian", "今天")
    check(h.press(0x33) == 1, "stage 今天3 before ascii toggle")
    h.ctx:set_option("ascii_mode", true)
    check(h.commits[#h.commits] == "今天3" and h.ctx:get_property("nova_pending_prefix") == "",
        "ascii_mode switch committed staged prefix")
    h.ctx:set_option("ascii_mode", false)

    -- Engine 2.0 commit strips nova_pending_prefix before learning (never learns prefix)
    h.ctx:set_property("nova_layout_type", "phonoshape")
    h.ctx:set_property("nova_pending_prefix", "今天3")
    h.set_clause("ceshi", "测试")
    h.ctx:set_property("nova_tree_input", "ceshi")
    h.ctx:set_property("nova_tree", "1a0\t0\t5\tce shi\t测试\31")
    h.ctx:set_property("nova_ps_pick", "1")
    h.ctx:set_property("nova_ps_text_1", "测试")
    h.ctx:set_property("nova_ps_manual", "1")
    h.ctx:set_property("nova_ps_pins", "0:5:测试")
    h.ctx:set_property("nova_ps_blocks_1", "0\t5\tceui\t测试\t1\t")
    h.ctx:set_property("nova_ps_proof_1", "")
    ps.commit(h.ctx)
    check(learned.has("ceui", "测试"), "Engine 2.0 learned current clause after stripping nova_pending_prefix")
    check(not learned.has("ceui", "今天3测试"), "Engine 2.0 did NOT learn nova_pending_prefix")

    -- Engine 1.0 (nova_tree_keys) commit strips nova_pending_prefix before learning
    local tree_keys = require("nova_tree_keys")
    local h1 = make_harness()
    tree_keys.init(h1.env)
    h1.ctx:set_property("nova_layout_type", "")
    h1.ctx:set_property("nova_pending_prefix", "今天3")
    h1.set_clause("niho", "拟好")
    h1.ctx:set_property("nova_tree", "1a0\t0\t4\tniho\t拟好\031")
    h1.ctx:set_property("nova_tree_input", "niho")
    h1.ctx:commit()
    check(h1.commits[#h1.commits] == "今天3拟好", "Engine 1.0 committed prefix + clause once")
    check(learned.has("niho", "拟好"), "Engine 1.0 learned current clause after stripping nova_pending_prefix")
    check(not learned.has("niho", "今天3拟好"), "Engine 1.0 did NOT learn nova_pending_prefix")
    tree_keys.fini(h1.env)
    h1.finish()
    h.finish()
end

cleanup()
print(string.format("ALL %d input-box Lua tests PASSED", passed))
