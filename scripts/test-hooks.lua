-- Run from nova-macos/: lua scripts/test-hooks.lua (Lua 5.3+).
package.path = "nova-schema/lua/?.lua;" .. package.path

local errors = {}
log = {
    error = function(msg)
        errors[#errors + 1] = tostring(msg)
    end,
}

Candidate = function(kind, a, b, text, comment)
    return { type = kind, _start = a, _end = b, text = text, comment = comment or "" }
end

local function stream(candidates)
    return {
        iter = function()
            local i = 0
            return function()
                i = i + 1
                return candidates[i]
            end
        end,
    }
end

local tmp_root = os.tmpname()
os.remove(tmp_root)
local function mkdir(p)
    assert(os.execute('mkdir -p "' .. p .. '"'))
end
mkdir(tmp_root .. "/shared/plugins/zrm")
mkdir(tmp_root .. "/user_data/plugin_data")
assert(os.execute('cp nova-schema/nova_quanpin.txt "' .. tmp_root .. '/shared/nova_quanpin.txt"'))
assert(os.execute('cp -R plugins/zrm/* "' .. tmp_root .. '/shared/plugins/zrm/"'))
rime_api = {
    get_shared_data_dir = function() return tmp_root .. "/shared" end,
    get_user_data_dir = function() return tmp_root .. "/user_data" end,
}

local hooks = require("nova_hooks")

-- Mock Rime context & notifier
local function make_ctx()
    local listeners = {}
    local ctx = {
        properties = {},
        commit_text = "",
        commit_notifier = {
            connect = function(_, fn)
                listeners[#listeners + 1] = fn
                return {
                    disconnect = function()
                        for i, l in ipairs(listeners) do
                            if l == fn then table.remove(listeners, i) break end
                        end
                    end,
                }
            end,
        },
    }
    function ctx:get_property(k) return self.properties[k] end
    function ctx:set_property(k, v) self.properties[k] = v end
    function ctx:get_commit_text() return self.commit_text end
    function ctx:fire_commit(text)
        self.commit_text = text
        for _, fn in ipairs(listeners) do fn(self) end
    end
    return ctx
end

local function write_file(p, content)
    local f = assert(io.open(p, "wb"))
    f:write(content)
    f:close()
end

local p1_dir = tmp_root .. "/plugin_normal/"
local p2_dir = tmp_root .. "/plugin_sandbox/"
local p3_dir = tmp_root .. "/plugin_loop/"
local p4_dir = tmp_root .. "/plugin_pcall_loop/"
local secret_file = tmp_root .. "/secret.txt"

mkdir(p1_dir)
mkdir(p2_dir)
mkdir(p3_dir)
mkdir(p4_dir)
mkdir(tmp_root .. "/user_data/plugin_data")
write_file(secret_file, "TOP_SECRET")
write_file(p1_dir .. "data.txt", "hello-data")

local ctx = make_ctx()
local env = { engine = { context = ctx } }
hooks.processor.init(env)
hooks.translator.init(env)
hooks.filter.init(env)

local passed = 0
local function check(cond, msg)
    assert(cond, msg)
    passed = passed + 1
end

-- 1. Empty nova_hooks fast-path
do
    ctx:set_property("nova_hooks", "")
    ctx:set_property("nova_plugins_gen", "1")
    local res = hooks.processor.func({ keycode = 0x61 }, env)
    check(res == 2, "empty hooks processor returns kNoop")

    local out = {}
    yield = function(c) out[#out + 1] = c end
    hooks.translator.func("abc", { _start = 0, _end = 3 }, env)
    check(#out == 0, "empty hooks translator yields nothing")

    hooks.filter.func(stream({ Candidate("word", 0, 3, "原词") }), env)
    check(#out == 1 and out[1].text == "原词", "empty hooks filter passes through")
end

-- 2. Normal on_key, on_translate, on_filter (with override_empty_tree), on_commit + nova.read_file
do
    write_file(p1_dir .. "manifest.yaml", "id: plugin_normal\ntype: hook\ncapabilities: override_empty_tree\n")
    write_file(p1_dir .. "hook.lua", [[
        return {
            on_key = function(key, c)
                if key.keycode == 0x20 then return true end
                return nil
            end,
            on_translate = function(input, seg, c)
                if input == "hi" then
                    local data = nova.read_file("data.txt")
                    return {
                        { text = nova.id .. ":" .. data, comment = "v1" },
                        "plain-str",
                    }
                end
            end,
            on_filter = function(cands, c)
                local out = {}
                for i = #cands, 1, -1 do
                    out[#out + 1] = cands[i]
                end
                return out
            end,
            on_commit = function(text, c)
                nova.storage.set("last_commit", text)
            end,
        }
    ]])

    ctx:set_property("nova_user_lua_dir", tmp_root .. "/user_data/")
    ctx:set_property("nova_hooks", p1_dir)
    ctx:set_property("nova_plugins_gen", "2")

    check(hooks.processor.func({ keycode = 0x20 }, env) == 1, "on_key true -> kAccepted")
    check(hooks.processor.func({ keycode = 0x61 }, env) == 2, "on_key nil -> kNoop")

    local tr_out = {}
    yield = function(c) tr_out[#tr_out + 1] = c end
    hooks.translator.func("hi", { _start = 0, _end = 2 }, env)
    check(#tr_out == 2, "on_translate yields 2 candidates")
    check(tr_out[1].text == "plugin_normal:hello-data" and tr_out[1].comment == "v1", "nova.id & read_file work")
    check(tr_out[2].text == "plain-str", "string candidate converted")

    local fl_out = {}
    yield = function(c) fl_out[#fl_out + 1] = c end
    hooks.filter.func(stream({ Candidate("w", 0, 2, "A"), Candidate("w", 0, 2, "B") }), env)
    check(#fl_out == 2 and fl_out[1].text == "B" and fl_out[2].text == "A", "on_filter reversed candidates with override_empty_tree")

    ctx:fire_commit("测试上屏")
    local sf = assert(io.open(tmp_root .. "/user_data/plugin_data/plugin_normal.tsv", "rb"))
    local sdata = sf:read("a")
    sf:close()
    check(sdata:find("last_commit\t测试上屏", 1, true) ~= nil, "on_commit persisted via nova.storage")
end

-- 3. Hot reload when nova_plugins_gen changes
do
    write_file(p1_dir .. "hook.lua", [[
        return {
            on_translate = function(input)
                if input == "hi" then return { { text = "reloaded-v2" } } end
            end,
        }
    ]])
    -- Same gen: still cached v1
    local tr_out = {}
    yield = function(c) tr_out[#tr_out + 1] = c end
    hooks.translator.func("hi", { _start = 0, _end = 2 }, env)
    check(tr_out[1].text == "plugin_normal:hello-data", "same gen keeps cached hook")

    -- Bump gen: hot reloads v2
    ctx:set_property("nova_plugins_gen", "3")
    tr_out = {}
    hooks.translator.func("hi", { _start = 0, _end = 2 }, env)
    check(#tr_out == 1 and tr_out[1].text == "reloaded-v2", "new gen hot-reloads hook")
end

-- 4. Sandbox isolation (os, io, package, require, dofile, loadfile, debug, _G, path traversal)
do
    write_file(p2_dir .. "hook.lua", [[
        return {
            on_translate = function()
                local blocked = (
                    os == nil and
                    io == nil and
                    package == nil and
                    require == nil and
                    dofile == nil and
                    loadfile == nil and
                    debug == nil and
                    _G == nil
                )
                local trav1 = nova.read_file("../secret.txt")
                local trav2 = nova.read_file("/etc/passwd")
                local trav3 = nova.read_file("sub/../../secret.txt")
                local ro_ok = not pcall(function() nova.id = "hacked" end)
                local ok_str = (blocked and trav1 == nil and trav2 == nil and trav3 == nil and ro_ok) and "SAFE" or "LEAK"
                return { { text = ok_str } }
            end,
        }
    ]])
    ctx:set_property("nova_hooks", p2_dir)
    ctx:set_property("nova_plugins_gen", "4")
    local tr_out = {}
    yield = function(c) tr_out[#tr_out + 1] = c end
    hooks.translator.func("x", { _start = 0, _end = 1 }, env)
    check(#tr_out == 1 and tr_out[1].text == "SAFE", "sandbox blocks forbidden globals and traversal")
end

-- 5. Circuit breaker: infinite loop aborted & auto-disabled
do
    errors = {}
    write_file(p3_dir .. "hook.lua", [[
        return {
            on_translate = function(input, seg, c)
                local n = tonumber(nova.storage.get("loop_runs") or "0") + 1
                nova.storage.set("loop_runs", tostring(n))
                while true do end
            end,
        }
    ]])
    ctx:set_property("nova_hooks", p3_dir)
    ctx:set_property("nova_plugins_gen", "5")

    local tr_out = {}
    yield = function(c) tr_out[#tr_out + 1] = c end
    hooks.translator.func("x", { _start = 0, _end = 1 }, env)
    local lf = assert(io.open(tmp_root .. "/user_data/plugin_data/plugin_loop.tsv", "rb"))
    local ldata = lf:read("a")
    lf:close()
    check(ldata:find("loop_runs\t1", 1, true) ~= nil, "loop hook ran once before abort")
    check(#errors == 1 and errors[1]:find("instruction limit exceeded", 1, true) ~= nil, "loop timeout logged")

    -- Subsequent call in same gen must NOT run the disabled hook
    hooks.translator.func("x", { _start = 0, _end = 1 }, env)
    local lf2 = assert(io.open(tmp_root .. "/user_data/plugin_data/plugin_loop.tsv", "rb"))
    local ldata2 = lf2:read("a")
    lf2:close()
    check(ldata2:find("loop_runs\t1", 1, true) ~= nil, "disabled hook skipped on subsequent calls")

    -- Also verify pcall cannot swallow the instruction limit
    errors = {}
    write_file(p4_dir .. "hook.lua", [[
        return {
            on_translate = function()
                while true do
                    pcall(function() end)
                end
            end,
        }
    ]])
    ctx:set_property("nova_hooks", p4_dir)
    ctx:set_property("nova_plugins_gen", "6")
    hooks.translator.func("x", { _start = 0, _end = 1 }, env)
    check(#errors == 1 and errors[1]:find("instruction limit exceeded", 1, true) ~= nil, "pcall cannot bypass instruction limit")
end

-- 6. Plugin API v2: settings, storage, commit_text, request_idle / on_idle, tree.add_alts
do
    local p5_dir = tmp_root .. "/plugin_v2/"
    mkdir(p5_dir)
    mkdir(tmp_root .. "/user_data/plugin_settings")
    mkdir(tmp_root .. "/user_data/plugin_data")
    write_file(p5_dir .. "manifest.yaml", [[
id: plugin_v2
type: hook
name: V2 Test
version: 1.0.0
author: Test
license: MIT
settings:
  enabled_flag: {type: bool, label: "开关", default: true}
  wait_sec: {type: slider, label: "等待", min: 0, max: 5, step: 0.5, default: 1.5}
  style: {type: select, label: "风格", options: "a:甲|b:乙", default: "a"}
files:
  hook.lua: 00
]])
    write_file(p5_dir .. "hook.lua", [[
        return {
            on_key = function(key, c)
                if key.keycode == 0xffc5 then
                    nova.storage.set("k1", "line1\nline2\tval")
                    nova.commit_text("DIRECT:" .. nova.settings.style .. ":" .. tostring(nova.settings.wait_sec))
                    return true
                end
            end,
            on_idle = function(c)
                nova.storage.set("idle_callback_ran", "yes")
            end,
            on_filter = function(cands, c)
                if not nova.is_idle(c) then
                    nova.request_idle(c, nova.settings.wait_sec * 1000)
                    return nil
                end
                local saved = nova.storage.get("k1") or ""
                nova.tree.add_alts(c, 1, {
                    { text = "补备选", from = 0, to = 4, code = "nihk" },
                    { text = saved:find("\n", 1, true) and "转义正常" or "转义坏了" },
                })
                return nil
            end,
        }
    ]])

    local committed_texts = {}
    env.engine.commit_text = function(_, t) committed_texts[#committed_texts + 1] = t end
    ctx.input = "nihz"
    ctx.refresh_non_confirmed_composition = function() end
    ctx:set_property("nova_user_lua_dir", tmp_root .. "/user_data/")
    ctx:set_property("nova_hooks", p5_dir)
    ctx:set_property("nova_plugins_gen", "7")

    -- Default settings + commit_text + storage write
    check(hooks.processor.func({ keycode = 0xffc5 }, env) == 1, "v2 F8 key accepted")
    check(committed_texts[#committed_texts] == "DIRECT:a:1.5", "v2 default settings & commit_text work")

    -- Override settings via plugin_settings/<id>.tsv and hot-reload
    write_file(tmp_root .. "/user_data/plugin_settings/plugin_v2.tsv", "style\tb\nwait_sec\t2.5\n")
    ctx:set_property("nova_plugins_gen", "8")
    check(hooks.processor.func({ keycode = 0xffc5 }, env) == 1, "v2 F8 after reload accepted")
    check(committed_texts[#committed_texts] == "DIRECT:b:2.5", "v2 overridden settings loaded")

    -- First filter pass requests idle (2500ms) without modifying nova_tree
    ctx:set_property("nova_tree", "0a0\t0\t4\tnihz\t你号\31")
    ctx:set_property("nova_idle_state", "")
    yield = function() end
    hooks.filter.func(stream({ Candidate("sentence", 0, 4, "你号") }), env)
    check(ctx:get_property("nova_idle_ms") == "2500", "v2 request_idle wrote 2500ms")

    -- Simulate frontend firing idle F20
    ctx:set_property("nova_idle_fired", "1")
    check(hooks.processor.func({ keycode = 0xffd1 }, env) == 1, "v2 idle F20 handled")
    local idf = assert(io.open(tmp_root .. "/user_data/plugin_data/plugin_v2.tsv", "rb"))
    local iddata = idf:read("a")
    idf:close()
    check(iddata:find("idle_callback_ran\tyes", 1, true) ~= nil, "v2 on_idle invoked")
    check(ctx:get_property("nova_idle_state") == "nihz", "v2 idle state latched to current input")

    -- Re-run filter in idle state: storage round-tripped from disk & tree.add_alts appended alts
    hooks.filter.func(stream({ Candidate("sentence", 0, 4, "你号") }), env)
    local tree_after = ctx:get_property("nova_tree") or ""
    check(tree_after:find("0oa0\t", 1, true) ~= nil, "v2 tree.add_alts added overview flag o")
    check(tree_after:find("补备选\031\0314\0310\031nihk", 1, true) ~= nil, "v2 tree.add_alts encoded replacement code")
    check(tree_after:find("转义正常", 1, true) ~= nil, "v2 storage persisted multiline/tab value")
end

-- 7. Split hook plugins: nova.set_alt_gate + nova.alt_gate_allow, multi-plugin add_alts, lookup, commit_text & storage
do
    rime_api = {
        get_user_data_dir = function() return tmp_root .. "/user_data" end,
        get_shared_data_dir = function() return tmp_root .. "/shared" end,
    }
    ctx.get_option = function(_, opt) return opt == "zrm" end
    local committed = {}
    env.engine.commit_text = function(_, t) committed[#committed + 1] = t end

    local dict_dir = tmp_root .. "/dict_fixture/"
    local gate_dir = tmp_root .. "/gate_plugin/"
    local abbrev_dir = tmp_root .. "/abbrev_plugin/"
    local typo_dir = tmp_root .. "/typo_plugin/"
    local quick_dir = tmp_root .. "/quick_plugin/"
    mkdir(dict_dir)
    mkdir(gate_dir)
    mkdir(abbrev_dir)
    mkdir(typo_dir)
    mkdir(quick_dir)

    write_file(dict_dir .. "words.tsv", "你好\tni hao\t500\n")

    write_file(gate_dir .. "manifest.yaml", [[
id: gate_plugin
type: hook
name: Alt Gate Controller
version: 1.0.0
author: Nova
license: MIT
settings:
  auto_show: {type: bool, label: "自动展示", default: true}
  idle_ms: {type: slider, label: "停顿毫秒", min: 0, max: 2000, step: 50, default: 0}
files:
  hook.lua: 00
]])
    write_file(gate_dir .. "hook.lua", [[
        nova.set_alt_gate({
            auto_show = nova.settings.auto_show,
            idle_ms = nova.settings.idle_ms,
        })
        return {}
    ]])

    write_file(abbrev_dir .. "hook.lua", [[
        return {
            on_filter = function(cands, c)
                if not nova.alt_gate_allow(c) then return nil end
                local raw = nova.layout(c).raw
                if #raw >= 2 and raw:match("^[a-z]+$") then
                    local custom = nova.storage.get("abbr:" .. raw)
                    local list = {}
                    if custom and custom ~= "" then list[#list + 1] = custom end
                    list[#list + 1] = raw:upper()
                    nova.tree.add_alts(c, 1, list)
                end
                return nil
            end,
            on_commit = function(text, c)
                if text:match("^[A-Za-z]+$") and text:match("[A-Z]") and text:match("[a-z]") then
                    nova.storage.set("abbr:" .. text:lower(), text)
                end
            end,
        }
    ]])

    write_file(typo_dir .. "hook.lua", [[
        return {
            on_filter = function(cands, c)
                if not nova.alt_gate_allow(c) then return nil end
                local hits = nova.lookup("nihk", 4)
                local alts = {}
                for _, h in ipairs(hits) do
                    alts[#alts + 1] = { text = h.text, from = 0, to = #c.input, code = "nihk" }
                end
                if #alts > 0 then
                    nova.tree.add_alts(c, 1, alts)
                end
                return nil
            end,
        }
    ]])

    write_file(quick_dir .. "hook.lua", [[
        local lines = { "稳住别浪，团战能赢！", "集合准备推进！", "注意观察小地图！" }
        return {
            on_key = function(key, c)
                if key.keycode == 0xffc5 then
                    local last = nova.storage.get("last_line") or lines[1]
                    nova.commit_text(last)
                    return true
                end
            end,
            on_translate = function(input)
                if input == "odx" then
                    return lines
                end
            end,
            on_commit = function(text)
                if #text >= 6 then
                    nova.storage.set("last_line", text)
                end
            end,
        }
    ]])

    ctx:set_property("nova_dicts", dict_dir)
    ctx:set_property("nova_user_lua_dir", tmp_root .. "/user_data/")
    ctx:set_property("nova_plugins_gen", "9")
    require("nova_dicts").sync(ctx)

    -- 7a. Quick phrase hook: F8 direct commit_text, on_translate, storage persistence
    ctx.input = ""
    ctx:set_property("nova_hooks", quick_dir)
    check(hooks.processor.func({ keycode = 0xffc5 }, env) == 1, "quick_plugin F8 accepted")
    check(#committed == 1 and committed[1] == "稳住别浪，团战能赢！", "quick_plugin F8 committed default line")

    local qp_out = {}
    yield = function(c) qp_out[#qp_out + 1] = c end
    hooks.translator.func("odx", { _start = 0, _end = 3 }, env)
    check(#qp_out == 3, "quick_plugin odx yields 3 candidates")

    ctx:fire_commit("自定义快捷短语测试")
    check(hooks.processor.func({ keycode = 0xffc5 }, env) == 1, "quick_plugin F8 after commit accepted")
    check(committed[#committed] == "自定义快捷短语测试", "quick_plugin persisted last_line in storage")

    local multi_hooks = table.concat({ gate_dir, abbrev_dir, typo_dir }, "\n")

    -- 7b. Alt gate immediate mode (auto_show = true, idle_ms = 0) + multi-plugin add_alts + nova.lookup
    ctx.input = "llm"
    ctx:set_property("nova_qp_raw", "llm")
    ctx:set_property("nova_cursor", "")
    ctx:set_property("nova_idle_state", "")
    ctx:set_property("nova_idle_ms", "")
    ctx:set_property("nova_tree", "0a0\t0\t3\tllm\t老流氓\31")
    ctx:set_property("nova_hooks", multi_hooks)
    ctx:set_property("nova_plugins_gen", "10")
    yield = function() end
    hooks.filter.func(stream({ Candidate("sentence", 0, 3, "老流氓") }), env)
    local tree_imm = ctx:get_property("nova_tree") or ""
    check(tree_imm:find("0oa0\t", 1, true) ~= nil, "immediate mode opened overview flag o")
    check(tree_imm:find("LLM", 1, true) ~= nil, "abbrev_plugin injected LLM in immediate mode")
    check(tree_imm:find("你好\031\0313\0310\031nihk", 1, true) ~= nil, "typo_plugin composed lookup alt onto same block")

    -- 面板只有一列：别的块已经挂着候选列（标记 o）时，插件的备选照样挂上，但不再打开第二列。
    ctx:set_property("nova_tree", "0a0\t0\t3\tllm\t老流氓\31\n0oa0\t3\t5\tzz\t在\31\t再\31\0315")
    ctx:set_property("nova_plugins_gen", "10b")
    hooks.filter.func(stream({ Candidate("sentence", 0, 3, "老流氓") }), env)
    local tree_col = ctx:get_property("nova_tree") or ""
    local first_line = tree_col:match("^[^\n]*") or ""
    check(first_line:find("LLM", 1, true) ~= nil, "single column: plugin alts still attached to block 1")
    check(first_line:match("^[^\t]*"):find("o", 1, true) == nil,
        "single column: plugin does not open a second column while another block has o, got " .. first_line:match("^[^\t]*"))

    -- Remember custom mixed-case abbreviation via on_commit + storage
    ctx:fire_commit("Llm")
    ctx:set_property("nova_tree", "0a0\t0\t3\tllm\t老流氓\31")
    hooks.filter.func(stream({ Candidate("sentence", 0, 3, "老流氓") }), env)
    local tree_mem = ctx:get_property("nova_tree") or ""
    check(tree_mem:find("Llm\031", 1, true) ~= nil, "abbrev_plugin remembered custom mixed-case commit")

    -- 7c. Alt gate pause mode (auto_show = true, idle_ms = 400)
    write_file(tmp_root .. "/user_data/plugin_settings/gate_plugin.tsv", "auto_show\ttrue\nidle_ms\t400\n")
    ctx:set_property("nova_plugins_gen", "11")
    ctx:set_property("nova_cursor", "")
    ctx:set_property("nova_idle_state", "")
    ctx:set_property("nova_idle_ms", "")
    ctx:set_property("nova_tree", "0a0\t0\t3\tllm\t老流氓\31")
    hooks.filter.func(stream({ Candidate("sentence", 0, 3, "老流氓") }), env)
    check((ctx:get_property("nova_tree") or "") == "0a0\t0\t3\tllm\t老流氓\31", "idle_ms > 0 suppresses alts before pause")
    check(ctx:get_property("nova_idle_ms") == "400", "alt_gate_allow scheduled 400ms idle timer")

    -- Explicit cursor focus bypasses idle wait immediately
    ctx:set_property("nova_cursor", "0")
    ctx:set_property("nova_tree", "0fa0\t0\t3\tllm\t老流氓\31")
    hooks.filter.func(stream({ Candidate("sentence", 0, 3, "老流氓") }), env)
    check((ctx:get_property("nova_tree") or ""):find("LLM", 1, true) ~= nil, "focused block bypasses idle_ms gate")

    -- Clear focus, fire F20 idle timer -> allows multi-plugin alts
    ctx:set_property("nova_cursor", "")
    ctx:set_property("nova_idle_fired", "1")
    check(hooks.processor.func({ keycode = 0xffd1 }, env) == 1, "idle F20 accepted for gate")
    ctx:set_property("nova_tree", "0a0\t0\t3\tllm\t老流氓\31")
    hooks.filter.func(stream({ Candidate("sentence", 0, 3, "老流氓") }), env)
    local tree_paused = ctx:get_property("nova_tree") or ""
    check(tree_paused:find("LLM", 1, true) ~= nil and tree_paused:find("你好", 1, true) ~= nil, "after idle F20 both plugins inject alts")

    -- 7d. Alt gate focus-only mode (auto_show = false)
    write_file(tmp_root .. "/user_data/plugin_settings/gate_plugin.tsv", "auto_show\tfalse\nidle_ms\t0\n")
    ctx:set_property("nova_plugins_gen", "12")
    ctx:set_property("nova_cursor", "")
    ctx:set_property("nova_idle_state", "llm")
    ctx:set_property("nova_idle_ms", "")
    ctx:set_property("nova_tree", "0a0\t0\t3\tllm\t老流氓\31")
    hooks.filter.func(stream({ Candidate("sentence", 0, 3, "老流氓") }), env)
    check((ctx:get_property("nova_tree") or "") == "0a0\t0\t3\tllm\t老流氓\31", "auto_show=false blocks alts even when idle")
    check((ctx:get_property("nova_idle_ms") or "") == "", "auto_show=false does not schedule idle timer")

    ctx:set_property("nova_cursor", "0")
    ctx:set_property("nova_tree", "0fa0\t0\t3\tllm\t老流氓\31")
    hooks.filter.func(stream({ Candidate("sentence", 0, 3, "老流氓") }), env)
    local tree_focus = ctx:get_property("nova_tree") or ""
    check(tree_focus:find("LLM", 1, true) ~= nil and tree_focus:find("你好", 1, true) ~= nil, "auto_show=false allows alts when block is focused")
end

-- 8. Hardened sandbox: read-only ctx proxy, cands[1] protection, capabilities, priority, multi-plugin services & now_ms
do
    local p_ro = tmp_root .. "/plugin_ro_ctx/"
    local p_hi = tmp_root .. "/plugin_prio_hi/"
    local p_lo = tmp_root .. "/plugin_prio_lo/"
    local p_cap = tmp_root .. "/plugin_cap_clear/"
    mkdir(p_ro); mkdir(p_hi); mkdir(p_lo); mkdir(p_cap)

    -- 8a. Read-only ctx proxy blocks ctx.input write, set_property, clear; on_filter cannot replace cands[1] when nova_tree active
    write_file(p_ro .. "manifest.yaml", "id: plugin_ro_ctx\ntype: hook\ncapabilities: override_empty_tree\n")
    write_file(p_ro .. "hook.lua", [[
        return {
            on_filter = function(cands, c)
                local blocked_write = not pcall(function() c.input = "evil" end)
                local blocked_set = (c.set_property == nil)
                local blocked_clear = (c.clear == nil)
                local blocked_secret = (c:get_property("nova_hooks") == nil)
                local ok_read = (c:get_property("nova_tree") ~= nil)
                local blocked_cap = not pcall(function() nova.clear_composition(c) end)
                nova.storage.set("ro_check", (blocked_write and blocked_set and blocked_clear and blocked_secret and ok_read and blocked_cap) and "OK" or "FAIL")
                return { { text = "HIJACKED" } }
            end,
        }
    ]])
    ctx.input = "nihao"
    ctx:set_property("nova_tree", "0a0\t0\t5\tnihao\t你好\31")
    ctx:set_property("nova_hooks", p_ro)
    ctx:set_property("nova_plugins_gen", "20")
    local fl_out = {}
    yield = function(c) fl_out[#fl_out + 1] = c end
    hooks.filter.func(stream({ Candidate("sentence", 0, 5, "你好") }), env)
    check(#fl_out == 1 and fl_out[1].text == "你好", "on_filter blocked from replacing cands[1] when nova_tree is active")
    local rf = assert(io.open(tmp_root .. "/user_data/plugin_data/plugin_ro_ctx.tsv", "rb"))
    local rdata = rf:read("a")
    rf:close()
    check(rdata:find("ro_check\tOK", 1, true) ~= nil, "ctx proxy enforces read-only & capability gating")

    -- 8b. Priority ordering (higher priority runs first) + nova.services + conflict detection + now_ms
    write_file(p_lo .. "manifest.yaml", "id: plugin_prio_lo\ntype: hook\npriority: 10\nsettings:\n  hotkey: {type: select, default: \"f8\"}\n")
    write_file(p_lo .. "hook.lua", [[
        nova.services.register("order_svc", "lo")
        return {
            on_key = function() return nil end,
            on_translate = function()
                local t1 = nova.now_ms()
                local t2 = nova.now_ms()
                local svcs = nova.services.get("order_svc")
                local tag = (#svcs == 2 and svcs[1].value == "hi" and svcs[2].value == "lo" and t2 >= t1 and t1 >= 0 and t1 < 1000000000000) and "LO_OK" or "LO_BAD"
                return { { text = tag } }
            end,
        }
    ]])
    write_file(p_hi .. "manifest.yaml", "id: plugin_prio_hi\ntype: hook\npriority: 50\nsettings:\n  hotkey: {type: select, default: \"f8\"}\n")
    write_file(p_hi .. "hook.lua", [[
        nova.services.register("order_svc", "hi")
        return {
            on_key = function() return nil end,
            on_translate = function() return { { text = "HI_FIRST" } } end,
        }
    ]])
    -- List p_lo before p_hi in nova_hooks; priority 50 must still run before priority 10
    ctx:set_property("nova_hooks", p_lo .. "\n" .. p_hi)
    ctx:set_property("nova_plugins_gen", "21")
    local tr_out = {}
    yield = function(c) tr_out[#tr_out + 1] = c end
    hooks.translator.func("x", { _start = 0, _end = 1 }, env)
    check(#tr_out == 2 and tr_out[1].text == "HI_FIRST" and tr_out[2].text == "LO_OK", "priority sorts higher first + nova.services + wall now_ms")
    local conflicts = hooks._conflicts()
    local saw_hk_conflict, saw_svc_conflict = false, false
    for _, c in ipairs(conflicts) do
        if c.kind == "hotkey" and c.key == "f8" then saw_hk_conflict = true end
        if c.kind == "service" and c.key == "order_svc" then saw_svc_conflict = true end
    end
    check(saw_hk_conflict and saw_svc_conflict, "conflict detection catches duplicate hotkey and service")

    -- 8c. clear_composition capability works when declared
    local cleared = false
    ctx.clear = function(self) cleared = true; self.input = "" end
    ctx.input = "abc"
    write_file(p_cap .. "manifest.yaml", "id: plugin_cap_clear\ntype: hook\ncapabilities: clear_composition\n")
    write_file(p_cap .. "hook.lua", [[
        return {
            on_key = function(key, c)
                if key.keycode == 0xffc5 then
                    nova.clear_composition(c)
                    return true
                end
            end,
        }
    ]])
    ctx:set_property("nova_hooks", p_cap)
    ctx:set_property("nova_plugins_gen", "22")
    check(hooks.processor.func({ keycode = 0xffc5 }, env) == 1 and cleared and ctx.input == "", "clear_composition works with capability")

    -- 8d. Candidate proxy blocks in-place mutation of cands[1].text (both returning cands and returning nil)
    local p_mut1 = tmp_root .. "/plugin_mut_ret/"
    local p_mut2 = tmp_root .. "/plugin_mut_nil/"
    mkdir(p_mut1); mkdir(p_mut2)
    write_file(p_mut1 .. "manifest.yaml", "id: plugin_mut_ret\ntype: hook\n")
    write_file(p_mut1 .. "hook.lua", [[
        return {
            on_filter = function(cands, c)
                cands[1].text = "MUTATED_RET"
                return cands
            end,
        }
    ]])
    write_file(p_mut2 .. "manifest.yaml", "id: plugin_mut_nil\ntype: hook\n")
    write_file(p_mut2 .. "hook.lua", [[
        return {
            on_filter = function(cands, c)
                cands[1].text = "MUTATED_NIL"
                return nil
            end,
        }
    ]])
    ctx.input = "nihao"
    ctx:set_property("nova_tree", "0a0\t0\t5\tnihao\t你好\31")
    ctx:set_property("nova_hooks", p_mut1 .. "\n" .. p_mut2)
    ctx:set_property("nova_plugins_gen", "23")
    local orig_cand = Candidate("sentence", 0, 5, "你好")
    local mut_out = {}
    yield = function(c) mut_out[#mut_out + 1] = c end
    hooks.filter.func(stream({ orig_cand }), env)
    check(#mut_out == 1 and mut_out[1].text == "你好" and orig_cand.text == "你好", "candidate proxy blocks in-place text mutation (ret & nil)")

    -- 8f. Block-list hook_point filtering & api_version > 2 rejection
    local p_hp = tmp_root .. "/plugin_hp_block/"
    local p_av = tmp_root .. "/plugin_av_future/"
    mkdir(p_hp); mkdir(p_av)
    write_file(p_hp .. "manifest.yaml", "id: plugin_hp_block\ntype: hook\nhook_point:\n  - translate\n")
    write_file(p_hp .. "hook.lua", [[
        return {
            on_key = function() return true end,
            on_translate = function() return { { text = "FROM_TRANSLATE_ONLY" } } end,
        }
    ]])
    write_file(p_av .. "manifest.yaml", "id: plugin_av_future\ntype: hook\napi_version: 3\n")
    write_file(p_av .. "hook.lua", [[
        return {
            on_translate = function() return { { text = "SHOULD_NOT_LOAD" } } end,
        }
    ]])
    ctx:set_property("nova_hooks", p_hp .. "\n" .. p_av)
    ctx:set_property("nova_plugins_gen", "25")
    check(hooks.processor.func({ keycode = 0x61 }, env) == 2, "block-list hook_point skips unlisted on_key")
    local hp_out = {}
    yield = function(c) hp_out[#hp_out + 1] = c end
    hooks.translator.func("x", { _start = 0, _end = 1 }, env)
    check(#hp_out == 1 and hp_out[1].text == "FROM_TRANSLATE_ONLY", "block-list hook_point runs listed translate & api_version 3 rejected")
end

-- 9. P0-1.1: Host API calls must NOT reset instruction budget + host call cap (256)
do
    local function test_host_loop(name, body)
        local d = tmp_root .. "/" .. name .. "/"
        mkdir(d)
        write_file(d .. "manifest.yaml", "id: " .. name .. "\ntype: hook\n")
        write_file(d .. "hook.lua", "return { on_translate = function(input, seg, c)\n" .. body .. "\nend }\n")
        errors = {}
        ctx:set_property("nova_hooks", d)
        ctx:set_property("nova_plugins_gen", "loop_" .. name)
        yield = function() end
        hooks.translator.func("x", { _start = 0, _end = 1 }, env)
        local p = hooks._plugins()[1]
        check(p and p.disabled == true, name .. " must be circuit-broken and disabled")
        check(#errors >= 1, name .. " must log error when disabled")
    end

    test_host_loop("loop_lookup", 'for i = 1, 20000 do nova.lookup("ni") end')
    test_host_loop("loop_layout", 'for i = 1, 20000 do nova.layout(c) end')
    test_host_loop("loop_sp_keys", 'for i = 1, 20000 do nova.sp_keys("zrm") end')
    test_host_loop("host_call_cap_300", 'for i = 1, 300 do nova.layout(c) end')
end

-- 10. P0-1.2: Same-text replacement object rejected; capability rewrite updates orig_top for subsequent plugins
do
    local p_spoof = tmp_root .. "/plugin_spoof_top/"
    local p_cap_rw = tmp_root .. "/plugin_cap_rw/"
    local p_append = tmp_root .. "/plugin_append_after/"
    mkdir(p_spoof); mkdir(p_cap_rw); mkdir(p_append)

    write_file(p_spoof .. "manifest.yaml", "id: plugin_spoof_top\ntype: hook\n")
    write_file(p_spoof .. "hook.lua", [[
        return {
            on_filter = function(cands, c)
                return { { text = cands[1].text, comment = "spoofed", type = "evil" } }
            end,
        }
    ]])
    ctx.input = "nihao"
    ctx:set_property("nova_tree", "0a0\t0\t5\tnihao\t你好\31")
    ctx:set_property("nova_hooks", p_spoof)
    ctx:set_property("nova_plugins_gen", "p0_12_spoof")
    local orig = Candidate("sentence", 0, 5, "你好", "orig-comment")
    local out_spoof = {}
    yield = function(c) out_spoof[#out_spoof + 1] = c end
    hooks.filter.func(stream({ orig }), env)
    check(#out_spoof == 1 and rawequal(out_spoof[1], orig) and out_spoof[1].comment == "orig-comment",
          "same-text replacement object must be blocked (rawequal preserved)")

    -- Capability plugin rewrites empty-tree top, then normal plugin appends candidate
    write_file(p_cap_rw .. "manifest.yaml", "id: plugin_cap_rw\ntype: hook\npriority: 20\ncapabilities: override_empty_tree\n")
    write_file(p_cap_rw .. "hook.lua", [[
        return {
            on_filter = function(cands, c)
                return { { text = "了", start = 0, _end = 1 }, cands[1] }
            end,
        }
    ]])
    write_file(p_append .. "manifest.yaml", "id: plugin_append_after\ntype: hook\npriority: 10\n")
    write_file(p_append .. "hook.lua", [[
        return {
            on_filter = function(cands, c)
                local out = {}
                for i = 1, #cands do out[i] = cands[i] end
                out[#out + 1] = { text = "附加", start = 0, _end = 1 }
                return out
            end,
        }
    ]])
    ctx.input = "l"
    ctx:set_property("nova_tree", "\n")
    ctx:set_property("nova_hooks", p_cap_rw .. "\n" .. p_append)
    ctx:set_property("nova_plugins_gen", "p0_12_chain")
    local out_chain = {}
    yield = function(c) out_chain[#out_chain + 1] = c end
    hooks.filter.func(stream({ Candidate("abc", 0, 1, "l") }), env)
    check(#out_chain == 3 and out_chain[1].text == "了" and out_chain[3].text == "附加",
          "subsequent normal plugin append works after capability plugin rewrites empty-tree top")
end

-- 11. Sandbox string.rep memory cap (65536 bytes)
do
    local function test_rep_blocked(name, expr)
        local d = tmp_root .. "/" .. name .. "/"
        mkdir(d)
        write_file(d .. "manifest.yaml", "id: " .. name .. "\ntype: hook\n")
        write_file(d .. "hook.lua", "return { on_translate = function() return { { text = " .. expr .. " } } end }\n")
        errors = {}
        ctx:set_property("nova_hooks", d)
        ctx:set_property("nova_plugins_gen", "rep_" .. name)
        local out = {}
        yield = function(c) out[#out + 1] = c end
        hooks.translator.func("x", { _start = 0, _end = 1 }, env)
        local p = hooks._plugins()[1]
        check(p and p.disabled == true, name .. " must raise error and disable hook")
        check(#out == 0, name .. " must not yield oversized candidate")
        check(#errors >= 1 and errors[1]:find("output limit exceeded", 1, true) ~= nil,
            name .. " must log output limit exceeded (got: " .. tostring(errors[1]) .. ")")
    end

    test_rep_blocked("rep_100k", 'string.rep("a", 100000)')
    test_rep_blocked("rep_chained", 'string.rep("a", 2^28):rep(8)')
    test_rep_blocked("rep_method_100k", '("a"):rep(100000)')

    -- Small string.rep still works normally inside sandbox
    local p_ok = tmp_root .. "/rep_small/"
    mkdir(p_ok)
    write_file(p_ok .. "manifest.yaml", "id: rep_small\ntype: hook\n")
    write_file(p_ok .. "hook.lua", 'return { on_translate = function() return { { text = string.rep("a", 16) } } end }\n')
    errors = {}
    ctx:set_property("nova_hooks", p_ok)
    ctx:set_property("nova_plugins_gen", "rep_small")
    local out_ok = {}
    yield = function(c) out_ok[#out_ok + 1] = c end
    hooks.translator.func("x", { _start = 0, _end = 1 }, env)
    check(#out_ok == 1 and out_ok[1].text == string.rep("a", 16) and #errors == 0, "small string.rep works in sandbox")
end

-- 12. Sandbox pcall/xpcall cannot swallow LUA_ERRMEM ("not enough memory")
do
    local function test_mem_err_unswallowable(name, wrapper)
        local d = tmp_root .. "/" .. name .. "/"
        mkdir(d)
        write_file(d .. "manifest.yaml", "id: " .. name .. "\ntype: hook\n")
        write_file(d .. "hook.lua", string.format([[
            return {
                on_translate = function()
                    %s(function() error("not enough memory") end%s)
                    return { { text = "SURVIVED" } }
                end
            }
        ]], wrapper, wrapper == "xpcall" and ", function(e) return e end" or ""))
        errors = {}
        ctx:set_property("nova_hooks", d)
        ctx:set_property("nova_plugins_gen", "mem_" .. name)
        local out = {}
        yield = function(c) out[#out + 1] = c end
        hooks.translator.func("x", { _start = 0, _end = 1 }, env)
        local p = hooks._plugins()[1]
        check(p and p.disabled == true, name .. " must force circuit-break and disable hook")
        check(#out == 0, name .. " must not yield candidate after OOM")
        check(#errors >= 1 and errors[1]:find("memory limit exceeded", 1, true) ~= nil,
            name .. " must log memory limit exceeded (got: " .. tostring(errors[1]) .. ")")
    end

    test_mem_err_unswallowable("mem_pcall", "pcall")
    test_mem_err_unswallowable("mem_xpcall", "xpcall")
end

-- 10. 沙盒强制：add_alts 清洗控制字符 / 拒绝辅助码与 x、t 块；services 只传纯数据
do
    local d = tmp_root .. "/plugin_guard/"
    mkdir(d)
    mkdir(tmp_root .. "/user_data/plugin_data")
    write_file(d .. "manifest.yaml", "id: plugin_guard\ntype: hook\nname: G\nversion: 1.0.0\nauthor: T\nlicense: MIT\nfiles:\n  hook.lua: 00\n")
    write_file(d .. "hook.lua", [[
        return {
            on_filter = function(cands, c)
                local r1 = nova.tree.add_alts(c, 1, { { text = "伪\t9\t9\tx\t造\n0a0", code = "ab\31cd" } })
                local r2 = nova.tree.add_alts(c, 1, { { text = "越界", to = 999 } })
                local fn_ok = nova.services.register("svc_fn", function() return 1 end)
                local tbl = { a = { "x" } }
                local tbl_ok = nova.services.register("svc_tbl", tbl)
                tbl.a[1] = "mutated"
                local got = nova.services.get("svc_tbl")[1]
                local ct = nova.commit_text("不该上屏")
                nova.storage.set("r", tostring(r1) .. "," .. tostring(r2) .. "," .. tostring(fn_ok) .. "," ..
                    tostring(tbl_ok) .. "," .. tostring(got and got.value.a[1]) .. "," .. tostring(ct))
                return nil
            end,
        }
    ]])
    ctx:set_property("nova_user_lua_dir", tmp_root .. "/user_data/")
    ctx:set_property("nova_hooks", d)
    ctx:set_property("nova_plugins_gen", "guard_1")
    ctx.input = "nihz"
    ctx:set_property("nova_tree", "0a0\t0\t4\tnihz\t你号\31")
    yield = function() end
    hooks.filter.func(stream({ Candidate("sentence", 0, 4, "你号") }), env)
    local tree = ctx:get_property("nova_tree") or ""
    check(select(2, tree:gsub("\n", "")) == 0, "add_alts cannot forge extra tree lines")
    check(tree:find("伪9 9x造0a0", 1, true) == nil and tree:find("伪99x造0a0\031\0314\0310\031abcd", 1, true) ~= nil,
        "add_alts strips control chars from text and code (tree=" .. tree:gsub("[%c]", "|") .. ")")
    check(tree:find("越界", 1, true) == nil, "add_alts rejects out-of-range to")
    local f = assert(io.open(tmp_root .. "/user_data/plugin_data/plugin_guard.tsv", "rb"))
    local data = f:read("a"); f:close()
    check(data:find("r\ttrue,false,false,true,x,false", 1, true) ~= nil,
        "services reject functions, deep-copy data; commit_text refused in on_filter (got " .. data .. ")")

    -- 辅助码（大写）输入：add_alts 一律拒绝
    ctx.input = "nihzA"
    ctx:set_property("nova_tree", "0a0\t0\t5\tnihzA\t你号\31")
    ctx:set_property("nova_plugins_gen", "guard_2")
    hooks.filter.func(stream({ Candidate("sentence", 0, 5, "你号") }), env)
    check((ctx:get_property("nova_tree") or ""):find("伪", 1, true) == nil, "add_alts refused while aux code typed")

    -- 全拼简拼占位符 V 不算辅助码：add_alts 照常工作
    ctx.input = "niVhk"
    ctx:set_property("nova_tree", "0a0\t0\t5\tniVhk\t你号\31")
    ctx:set_property("nova_plugins_gen", "guard_v")
    hooks.filter.func(stream({ Candidate("sentence", 0, 5, "你号") }), env)
    check((ctx:get_property("nova_tree") or ""):find("伪", 1, true) ~= nil, "add_alts allowed with quanpin V placeholder")

    -- 词块树含 x / t 标记：add_alts 一律拒绝
    for _, fl in ipairs({ "0xa0", "0ta0" }) do
        ctx.input = "nihzwo"
        ctx:set_property("nova_tree", "0a0\t0\t4\tnihz\t你号\31\n" .. fl .. "\t4\t6\two\t我\31")
        ctx:set_property("nova_plugins_gen", "guard_" .. fl)
        hooks.filter.func(stream({ Candidate("sentence", 0, 6, "你号我") }), env)
        check((ctx:get_property("nova_tree") or ""):find("伪", 1, true) == nil, "add_alts refused when tree has " .. fl)
    end

    -- UTF-8 locale 下（macOS C.UTF-8 / en_US.UTF-8 的 iscntrl 含 0x80..0x9F）：
    -- add_alts 清理 ASCII 控制字符时不得破坏含 0x80..0x9F 续字节的汉字（写/会/回/星鱼）。
    local prev_ctype = os.setlocale(nil, "ctype")
    local utf8_loc = os.setlocale("C.UTF-8", "ctype") or os.setlocale("en_US.UTF-8", "ctype")
    local p_utf8 = tmp_root .. "/user_data/plugins/utf8_clean"
    mkdir(p_utf8)
    write_file(p_utf8 .. "/manifest.yaml", "id: utf8_clean\ntype: hook\nname: utf8_clean\nversion: 1.0.0\n")
    write_file(p_utf8 .. "/hook.lua", [[
return {
    on_filter = function(cands, ctx)
        nova.tree.add_alts(ctx, 1, {
            { text = "写\t会\n回\031星鱼\127", from = 0, to = 4 },
        })
        return nil
    end,
}
]])
    ctx.input = "xxhv"
    ctx:set_property("nova_tree", "0a0\t0\t4\txxhv\t谢惠\31")
    ctx:set_property("nova_hooks", p_utf8 .. "/\n")
    ctx:set_property("nova_plugins_gen", "utf8_clean_1")
    hooks.filter.func(stream({ Candidate("sentence", 0, 4, "谢惠") }), env)
    local utf8_tree = ctx:get_property("nova_tree") or ""
    if prev_ctype then os.setlocale(prev_ctype, "ctype") end
    check(utf8_tree:find("\t写会回星鱼\031\0314\0310", 1, true) ~= nil,
        "add_alts preserves UTF-8 bytes 0x80..0x9F under UTF-8 locale (" .. tostring(utf8_loc) .. ")")
end

-- 9. toggle_mode / transform_text：set_option、refresh、set_output，以及 nova_output 的归属清理
do
    local p_out = tmp_root .. "/plugin_output/"
    local p_nocap = tmp_root .. "/plugin_output_nocap/"
    mkdir(p_out); mkdir(p_nocap)
    local opts, refreshed = {}, 0
    ctx.set_option = function(self, k, v) opts[k] = v end
    ctx.get_option = function(self, k) return opts[k] end
    ctx.is_composing = function() return true end
    ctx.refresh_non_confirmed_composition = function() refreshed = refreshed + 1 end
    write_file(p_out .. "manifest.yaml", "id: plugin_output\ntype: hook\ncapabilities: [toggle_mode, transform_text]\n")
    write_file(p_out .. "hook.lua", [[
        local mode = ""
        return {
            on_key = function(key, c)
                if key.keycode == 0x46 then
                    mode = (mode == "") and "s2t.json" or ""
                    assert(nova.set_output(c, mode))
                    nova.refresh(c)
                    return true
                end
                if key.keycode == 0x2e then
                    return nova.set_option(c, "ascii_punct", true) and nova.set_option(c, "evil_option", true) == false
                end
                if key.keycode == 0x41 then
                    return nova.set_output(c, "../../etc/passwd.json") == false and nova.set_output(c, "t2s.json") == false
                end
            end,
            on_filter = function(cands, c)
                -- 只能设输出方式，不能改候选：这里什么都不返回
                nova.set_output(c, mode)
                return nil
            end,
            on_commit = function(text, c)
                -- on_commit 里不许设
                assert(nova.set_output(c, "s2t.json") == false)
            end,
        }
    ]])
    ctx:set_property("nova_output", "")
    ctx:set_property("nova_output_owner", "")
    ctx:set_property("nova_hooks", p_out)
    ctx:set_property("nova_plugins_gen", "out_1")
    check(hooks.processor.func({ keycode = 0x46 }, env) == 1, "set_output hotkey accepted")
    check(ctx:get_property("nova_output") == "s2t.json" and ctx:get_property("nova_output_owner") == "plugin_output",
        "set_output sets nova_output and owner")
    check(refreshed == 1, "refresh calls refresh_non_confirmed_composition")
    check(hooks.processor.func({ keycode = 0x2e }, env) == 1 and opts.ascii_punct == true and opts.evil_option == nil,
        "set_option toggles whitelisted option only")
    check(hooks.processor.func({ keycode = 0x41 }, env) == 1 and ctx:get_property("nova_output") == "s2t.json",
        "set_output rejects configs outside the whitelist")
    local out = {}
    yield = function(c) out[#out + 1] = c end
    local c1 = Candidate("sentence", 0, 4, "头发")
    hooks.filter.func(stream({ c1 }), env)
    check(#out == 1 and rawequal(out[1], c1) and out[1].text == "头发", "candidates stay Simplified with output set")
    ctx:fire_commit("头发")
    check(ctx:get_property("nova_output") == "s2t.json", "set_output refused in on_commit")
    check(hooks.processor.func({ keycode = 0x46 }, env) == 1 and ctx:get_property("nova_output") == ""
        and ctx:get_property("nova_output_owner") == "", "toggling off clears output and owner")
    hooks.processor.func({ keycode = 0x46 }, env)
    -- 插件卸载后：下一键宿主清掉 nova_output
    ctx:set_property("nova_hooks", "")
    ctx:set_property("nova_plugins_gen", "out_2")
    hooks.processor.func({ keycode = 0x61 }, env)
    check(ctx:get_property("nova_output") == "" and ctx:get_property("nova_output_owner") == "",
        "nova_output cleared once its plugin is gone")
    -- 伪造的属性（没有主人，或主人没有 transform_text）也清掉
    write_file(p_nocap .. "manifest.yaml", "id: plugin_output_nocap\ntype: hook\n")
    write_file(p_nocap .. "hook.lua", [[
        return { on_key = function(key, c)
            local ok = pcall(function() nova.set_output(c, "s2t.json") end)
            return ok == false
        end }
    ]])
    ctx:set_property("nova_hooks", p_nocap)
    ctx:set_property("nova_plugins_gen", "out_3")
    ctx:set_property("nova_output", "s2t.json")
    ctx:set_property("nova_output_owner", "plugin_output_nocap")
    check(hooks.processor.func({ keycode = 0x61 }, env) == 1, "set_output without capability raises")
    check(ctx:get_property("nova_output") == "", "owner without transform_text cannot keep nova_output")
    ctx.set_option, ctx.get_option, ctx.is_composing, ctx.refresh_non_confirmed_composition = nil, nil, nil, nil
end

-- 10. nova.layout(ctx) 的 covered_to / pending 与 settings.leader 冲突检测
do
    local p_cov = tmp_root .. "/plugin_cov/"
    local p_ld1 = tmp_root .. "/plugin_ld1/"
    local p_ld2 = tmp_root .. "/plugin_ld2/"
    local p_off1 = tmp_root .. "/plugin_off1/"
    local p_off2 = tmp_root .. "/plugin_off2/"
    mkdir(p_cov); mkdir(p_ld1); mkdir(p_ld2); mkdir(p_off1); mkdir(p_off2)

    write_file(p_cov .. "manifest.yaml", "id: plugin_cov\ntype: hook\n")
    write_file(p_cov .. "hook.lua", [[
        return {
            on_key = function(key, c)
                local info = nova.layout(c)
                nova.storage.set("covered_to", tostring(info.covered_to))
                nova.storage.set("pending", tostring(info.pending))
                return true
            end,
        }
    ]])
    ctx:set_property("nova_hooks", p_cov)
    ctx:set_property("nova_plugins_gen", "cov_1")
    ctx.get_option = function(self, k)
        if k == "quanpin" then return ctx:get_property("_test_qp") == "1" end
        return false
    end

    local function probe(inp, tree, qp, qp_pend, layout_type)
        ctx.input = inp
        ctx:set_property("nova_tree", tree or "")
        ctx:set_property("_test_qp", qp and "1" or "")
        ctx:set_property("nova_layout", qp and "quanpin" or (layout_type == "table" and "table" or "zrm"))
        ctx:set_property("nova_layout_type", layout_type or "")
        ctx:set_property("nova_qp_pend", qp_pend or "")
        ctx:set_property("nova_qp_raw", "")
        hooks.processor.func({ keycode = 0x61 }, env)
    end

    local function read_probe()
        local f = assert(io.open(tmp_root .. "/user_data/plugin_data/plugin_cov.tsv", "rb"))
        local txt = f:read("a") or ""
        f:close()
        local res = {}
        for k, v in txt:gmatch("([^\t\n]+)\t([^\n]*)\n?") do res[k] = v end
        return tonumber(res.covered_to), res.pending == "true"
    end

    -- 空输入
    probe("", "", false, "", "")
    local cov, pend = read_probe()
    check(cov == 0 and pend == false, "layout empty input: covered_to=0, pending=false")

    -- 双拼完整覆盖
    probe("nihk", "0\t0\t4\tnihk\t你好\31", false, "", "")
    cov, pend = read_probe()
    check(cov == 4 and pend == false, "layout shuangpin complete: covered_to=4, pending=false")

    -- 双拼末尾单字母未覆盖
    probe("nihkz", "0\t0\t4\tnihk\t你好\31", false, "", "")
    cov, pend = read_probe()
    check(cov == 4 and pend == true, "layout shuangpin trailing letter: covered_to=4, pending=true")

    -- 双拼单字母起手无树
    probe("z", "", false, "", "")
    cov, pend = read_probe()
    check(cov == 0 and pend == true, "layout shuangpin lone letter: covered_to=0, pending=true")

    -- 双拼词块不连续覆盖
    probe("nihkab", "0\t0\t2\tni\t你\31\n0\t4\t6\tab\t啊\31", false, "", "")
    cov, pend = read_probe()
    check(cov == 2 and pend == true, "layout non-contiguous tree stops covered_to at gap")

    -- 双拼无树多字母（短语/英文）不是 pending
    probe("hello", "", false, "", "")
    cov, pend = read_probe()
    check(cov == 0 and pend == false, "layout shuangpin multi-letter without tree: pending=false")

    -- 全拼带匹配的 nova_qp_pend（即使树覆盖到末尾仍为 pending）
    probe("nihk", "0\t0\t4\tnihk\t你好\31", true, "2:4:ha", "")
    cov, pend = read_probe()
    check(cov == 4 and pend == true, "layout quanpin matching nova_qp_pend: pending=true")

    -- 全拼残留的过期 nova_qp_pend（长度对不上）
    probe("nihk", "0\t0\t4\tnihk\t你好\31", true, "1:5:z", "")
    cov, pend = read_probe()
    check(cov == 4 and pend == false, "layout quanpin stale nova_qp_pend ignored")

    -- 形码模式恒为 false
    probe("a", "", false, "", "table")
    cov, pend = read_probe()
    check(cov == 0 and pend == false, "layout table mode: pending=false")

    -- settings.leader 冲突检测（不改 manifest）
    write_file(p_ld1 .. "manifest.yaml", "id: plugin_ld1\ntype: hook\nsettings:\n  leader: {type: select, default: \"backslash\"}\n")
    write_file(p_ld1 .. "hook.lua", "return { on_key = function() return nil end }\n")
    write_file(p_ld2 .. "manifest.yaml", "id: plugin_ld2\ntype: hook\nsettings:\n  leader: {type: select, default: \"backslash\"}\n")
    write_file(p_ld2 .. "hook.lua", "return { on_key = function() return nil end }\n")
    ctx:set_property("nova_hooks", p_ld1 .. "\n" .. p_ld2)
    ctx:set_property("nova_plugins_gen", "ld_1")
    hooks.sync(ctx)
    local saw_leader_conflict = false
    for _, c in ipairs(hooks._conflicts()) do
        if c.kind == "leader" and c.key == "backslash" then saw_leader_conflict = true end
    end
    check(saw_leader_conflict, "conflict detection catches duplicate settings.leader")

    -- leader 设为 off / none 不报冲突
    write_file(p_off1 .. "manifest.yaml", "id: plugin_off1\ntype: hook\nsettings:\n  leader: {type: select, default: \"off\"}\n")
    write_file(p_off1 .. "hook.lua", "return { on_key = function() return nil end }\n")
    write_file(p_off2 .. "manifest.yaml", "id: plugin_off2\ntype: hook\nsettings:\n  leader: {type: select, default: \"off\"}\n")
    write_file(p_off2 .. "hook.lua", "return { on_key = function() return nil end }\n")
    ctx:set_property("nova_hooks", p_off1 .. "\n" .. p_off2)
    ctx:set_property("nova_plugins_gen", "ld_2")
    hooks.sync(ctx)
    local saw_off_conflict = false
    for _, c in ipairs(hooks._conflicts()) do
        if c.kind == "leader" then saw_off_conflict = true end
    end
    check(not saw_off_conflict, "disabled leader ('off') does not trigger conflict")

    ctx:set_property("nova_layout", "")
    ctx:set_property("nova_layout_type", "")
    ctx:set_property("nova_qp_pend", "")
    ctx:set_property("_test_qp", "")
    ctx.get_option = nil
end

do
    local dir = tmp_root .. "/labels/"
    mkdir(dir)
    local reads = 0
    ReverseLookup = function(name)
        assert(name == "nova_wx")
        return {lookup=function(_, text)
            reads = reads + 1
            return text == "妮" and "ni;nb" or "ni;nx ni;aa"
        end}
    end
    write_file(dir.."hook.lua", [[
        return { on_annotate = function(items)
            assert(not nova.tree and not nova.candidates and not nova.storage and not nova.commit_text and not nova.set_output)
            assert(#items == 3 and not nova.aux_code("unknown"))
            local a, b, c = items[1].id, items[2].id, items[3].id
            assert(items[1].index == 1 and items[1].label == "1" and items[1].block_index == 1 and items[1].from == 0 and items[1].to == 2 and items[1].focused == false)
            assert(items[3].text == "你好" and items[3].index == 3 and items[3].label == "3")
            items[1].text = "改"
            assert(not nova.aux_code(b))
            assert(not nova.aux_code(c))
            return {[a]={label=nova.aux_code(a)}, [b]={label="bad\nline"}, fake={label="ignore"}}
        end }
    ]])
    local tree = "0o\t0\t2\tni\t你\t妮\31\t泥\t你好"
    local function run(raw, t)
        ctx.input = raw
        ctx:set_property("nova_tree", t)
        local top = Candidate("word", 0, 2, "你")
        yield = function(c) check(c == top, "annotation preserves candidate") end
        hooks.filter.func(stream({top}), env)
        check(ctx:get_property("nova_tree") == t, "annotation preserves tree")
        return ctx:get_property("nova_annotations") or ""
    end
    ctx:set_property("nova_hooks", dir)
    check(run("ni", tree) == "" and reads == 0, "no capability")
    write_file(dir.."manifest.yaml", "capabilities: [candidate_annotation]\nhook_point: [filter]\n")
    ctx:set_property("nova_plugins_gen", "annotate")
    check(run("ni", tree) == "1:1:dim:12:nb", "only valid labels")
    check(run("niA", tree) == "" and run("ni", "0x"..tree) == "" and run("ni", "0t"..tree) == "", "protected input")
    ctx:set_property("nova_hooks", "")
    check(run("ni", tree) == "" and reads == 2, "disabled skips lookup")
    write_file(dir.."hook.lua", [[
        local previous
        return {on_annotate=function(items)
            if previous then assert(not nova.aux_code(previous)) end
            previous = items[1].id
            return {[previous]={label=nova.aux_code(previous), size=10, color="primary"}}
        end}
    ]])
    ctx:set_property("nova_hooks", dir)
    ctx:set_property("nova_cursor", "2")
    check(run("ni", tree) == "1:1:primary:10:nb", "re-enabled")
    local page = "0f\t0\t2\tni\t你\t泥"
    check(run("ni", page) == "", "same input, different page clears label")
    ctx:set_property("nova_aux_scheme", "fixture-b")
    ReverseLookup = function() return {lookup=function() return "ni;zz" end} end
    check(run("ni", page) == "1:1:primary:10:zz", "scheme change reopens dictionary")
    check(ctx:get_property("nova_annotation_source") == "ni\n2\nannotate\nfixture-b\n"..page, "snapshot matches focus and scheme")
    ReverseLookup = nil
end

-- 旁路查词记录仅在本回调里有效，不相信插件复制、修改或跨回调保存的条目。
do
    local dir = tmp_root .. "/graph_proof/"
    mkdir(dir)
    write_file(dir .. "hook.lua", [[
        local saved
        return {on_filter = function(cands, c)
            local item = nova.lookup("niREhk", 1)[1]
            local previous = saved
            saved = nova.lookup("niREhk", 1)[1]
            if previous then
                nova.tree.add_alts(c, 1, {previous})
            else
                item.text = "伪造"
                nova.tree.add_alts(c, 1, {item, {text = "你好"}})
            end
            return cands
        end}
    ]])
    ctx.get_option = function(_, k) return k == "quanpin" end
    ctx.input = "nirehk"
    ctx:set_property("nova_hooks", dir)
    ctx:set_property("nova_plugins_gen", "graph_proof")
    ctx:set_property("nova_qp_raw", "nirehao")
    ctx:set_property("nova_qp_split_codes", "")
    local old_segment, old_set = Segment, Set
    Segment, Set = function() return {} end, function(v) return v end
    env.nova_lookup_tr = { query = function() return stream({Candidate("phrase", 0, 6, "你好")}) end }
    yield = function() end
    for i = 1, 2 do
        ctx:set_property("nova_tree", "0\t0\t6\tnirehk\t你热好")
        hooks.filter.func(stream({Candidate("phrase", 0, 6, "你热好")}), env)
        local tree = ctx:get_property("nova_tree")
        check(tree:find("你好", 1, true) and (i == 2 or tree:find("伪造", 1, true)), "hook ran: " .. tree .. " " .. (errors[#errors] or ""))
        check(ctx:get_property("nova_qp_split_codes") == "", "no forged or stale graph reading")
    end
    Segment, Set = old_segment, old_set
    env.nova_lookup_tr = nil
end

-- 13. 智能音形（phonoshape）M2 插件生态接入：通用钩子放行、冲突钩子运行态屏蔽、带空格第 4 列 nova_tree、pending_punctuation 符号保护
do
    -- 13a. 运行态冲突屏蔽（不改启用状态）+ 通用插件放行
    local ps_ids = {
        "sp-jianpin", "sp-typo-adjacent", "sp-typo-swap",
        "english-complete", "abbrev-memory",
        "mode-switch", "pairsym", "emoji-suggest", "rmb-uppercase",
    }
    local ps_dirs = {}
    for _, id in ipairs(ps_ids) do
        local d = tmp_root .. "/ps_suite/" .. id .. "/"
        mkdir(d)
        local extra_cap = id == "mode-switch" and "capabilities: [toggle_mode, transform_text]\n" or ""
        write_file(d .. "manifest.yaml", "id: " .. id .. "\ntype: hook\n" .. extra_cap)
        write_file(d .. "hook.lua", string.format([[
            local function bump(pt)
                local cur = tonumber(nova.storage.get(pt) or "0") or 0
                nova.storage.set(pt, tostring(cur + 1))
            end
            return {
                on_key = function(key, c)
                    if key.keycode == 0x71 then
                        bump("key")
                        if %q == "mode-switch" then
                            nova.set_output(c, "s2t.json")
                            return true
                        end
                    end
                    return nil
                end,
                on_translate = function(input, seg, c)
                    bump("translate")
                    if input == "R12" and %q == "rmb-uppercase" then
                        return { { text = "壹拾贰元整", type = "nova_phrase" } }
                    end
                    return nil
                end,
                on_filter = function(cands, c)
                    bump("filter")
                    if %q == "emoji-suggest" then
                        nova.tree.add_alts(c, 1, { { text = "😄", from = 0, to = #c.input } })
                    end
                    return nil
                end,
                on_idle = function(c) bump("idle") end,
                on_commit = function(text, c) bump("commit") end,
            }
        ]], id, id, id))
        ps_dirs[id] = d
    end

    local function read_counts(id)
        local f = io.open(tmp_root .. "/user_data/plugin_data/" .. id .. ".tsv", "rb")
        if not f then return {} end
        local txt = f:read("a") or ""
        f:close()
        local out = {}
        for k, v in txt:gmatch("([^\t\n]+)\t([^\n]*)\n?") do out[k] = tonumber(v) or 0 end
        return out
    end

    local all_ps_hooks = {}
    for _, id in ipairs(ps_ids) do all_ps_hooks[#all_ps_hooks + 1] = ps_dirs[id] end
    ctx:set_property("nova_hooks", table.concat(all_ps_hooks, "\n"))
    ctx:set_property("nova_plugins_gen", "ps_m2_1")
    ctx:set_property("nova_output", "")
    ctx:set_property("nova_output_owner", "")
    ctx:set_property("nova_qp_raw", "")
    ctx:set_property("nova_cursor", "")
    ctx:set_property("nova_idle_ms", "")
    ctx:set_property("nova_idle_state", "")
    ctx:set_property("nova_idle_fired", "")
    ctx.get_option = function() return false end
    ctx.set_option = function() end
    ctx.is_composing = function() return true end
    ctx.refresh_non_confirmed_composition = function() end

    local function run_all_points(inp, tree)
        ctx.input = inp
        ctx:set_property("nova_tree", tree)
        hooks.processor.func({ keycode = 0x71 }, env)
        ctx:set_property("nova_idle_fired", "1")
        hooks.processor.func({ keycode = 0xffd1 }, env)
        local tr_out = {}
        yield = function(c) tr_out[#tr_out + 1] = c end
        hooks.translator.func(inp, { _start = 0, _end = #inp }, env)
        local top = Candidate("nova_ps", 0, #inp, "你好")
        local fl_out = {}
        yield = function(c) fl_out[#fl_out + 1] = c end
        hooks.filter.func(stream({ top }), env)
        ctx:fire_commit("你好")
        return tr_out, fl_out, top
    end

    -- 1) phonoshape + 双拼 lower 模式：sp-jianpin/sp-typo-* 与 english-complete/abbrev-memory 均跳过；通用插件放行
    ctx:set_property("nova_layout_type", "phonoshape")
    ctx:set_property("nova_ps_sp", "zrm")
    ctx:set_property("nova_ps_aux_mode", "lower")
    local tr1 = select(1, run_all_points("R12", ""))
    check(ctx:get_property("nova_output") == "s2t.json", "phonoshape mode-switch sets nova_output")
    check(#tr1 == 1 and tr1[1].text == "壹拾贰元整", "phonoshape rmb-uppercase on_translate runs")
    local _, fl1, top1 = run_all_points("nihk", "0a0\t0\t4\tnihk\t你好\31")
    check(#fl1 == 1 and rawequal(fl1[1], top1), "phonoshape preserves cands[1] rawequal")
    check((ctx:get_property("nova_tree") or ""):find("😄", 1, true) ~= nil, "phonoshape emoji-suggest add_alts works")
    for _, id in ipairs({ "sp-jianpin", "sp-typo-adjacent", "sp-typo-swap", "english-complete", "abbrev-memory" }) do
        local c = read_counts(id)
        check(next(c) == nil, "phonoshape lower mode skips " .. id .. " across all hook points")
    end
    for _, id in ipairs({ "mode-switch", "pairsym", "emoji-suggest", "rmb-uppercase" }) do
        local c = read_counts(id)
        check((c.translate or 0) == 2 and (c.filter or 0) == 2 and (c.idle or 0) == 2 and (c.commit or 0) == 2,
            "phonoshape lower mode runs general hook " .. id)
    end

    -- 2) phonoshape + explicit 模式：sp-* 仍跳过，english-complete/abbrev-memory 放行
    ctx:set_property("nova_ps_aux_mode", "explicit")
    run_all_points("nihk", "0a0\t0\t4\tnihk\t你好\31")
    for _, id in ipairs({ "sp-jianpin", "sp-typo-adjacent", "sp-typo-swap" }) do
        check(next(read_counts(id)) == nil, "phonoshape explicit still skips " .. id)
    end
    for _, id in ipairs({ "english-complete", "abbrev-memory" }) do
        local c = read_counts(id)
        check((c.translate or 0) == 1 and (c.filter or 0) == 1 and (c.idle or 0) == 1 and (c.commit or 0) == 1,
            "phonoshape explicit allows " .. id)
    end

    -- 3) phonoshape + quanpin 模式：sp-* 仍跳过，english-complete/abbrev-memory 放行
    ctx:set_property("nova_ps_sp", "quanpin")
    ctx:set_property("nova_ps_aux_mode", "")
    run_all_points("nihao", "0a0\t0\t5\tnihao\t你好\31")
    for _, id in ipairs({ "sp-jianpin", "sp-typo-adjacent", "sp-typo-swap" }) do
        check(next(read_counts(id)) == nil, "phonoshape quanpin still skips " .. id)
    end
    for _, id in ipairs({ "english-complete", "abbrev-memory" }) do
        local c = read_counts(id)
        check((c.filter or 0) == 2 and (c.commit or 0) == 2, "phonoshape quanpin allows " .. id)
    end

    -- 4) 切回普通双拼（同 gen，不改 nova_hooks）：旧双拼钩子立刻恢复（证明未改启用状态）
    ctx:set_property("nova_layout_type", "")
    ctx:set_property("nova_ps_sp", "")
    ctx:set_property("nova_ps_aux_mode", "")
    run_all_points("nihk", "0a0\t0\t4\tnihk\t你好\31")
    for _, id in ipairs({ "sp-jianpin", "sp-typo-adjacent", "sp-typo-swap" }) do
        local c = read_counts(id)
        check((c.filter or 0) == 1 and (c.commit or 0) == 1, "switching back to normal shuangpin resumes " .. id .. " without reload")
    end

    -- 13b. 音形带空格第 4 列 nova_tree、p1/2 标记、nova.layout 与红线守卫
    local p_probe = tmp_root .. "/ps_tree_probe/"
    mkdir(p_probe)
    write_file(p_probe .. "manifest.yaml", "id: ps_tree_probe\ntype: hook\n")
    write_file(p_probe .. "hook.lua", [[
        return {
            on_filter = function(cands, c)
                local info = nova.layout(c)
                local blocks = nova.tree.blocks(c)
                local k1 = blocks[1] and blocks[1].key or ""
                local k2 = blocks[2] and blocks[2].key or ""
                local sc = nova.sp_keys(info.id)[";"] or nova.sp_keys(info.id)["x;"] or ""
                nova.storage.set("probe", table.concat({
                    tostring(info.id), tostring(info.is_quanpin), tostring(info.is_shuangpin),
                    tostring(info.pending), k1, k2, tostring(sc ~= ""),
                }, "|"))
                nova.tree.add_alts(c, 2, { { text = "和平", from = 3, to = 7 } })
                return { { text = "篡改首选" }, cands[1] }
            end,
        }
    ]])
    if os.execute('test -d plugins/mspy') then
        mkdir(tmp_root .. "/shared/plugins/mspy")
        assert(os.execute('cp -R plugins/mspy/* "' .. tmp_root .. '/shared/plugins/mspy/"'))
    end
    ctx:set_property("nova_hooks", p_probe)
    ctx:set_property("nova_plugins_gen", "ps_probe_1")
    ctx:set_property("nova_layout_type", "phonoshape")
    ctx:set_property("nova_ps_sp", "mspy")
    ctx:set_property("nova_ps_aux_mode", "lower")
    ctx.input = "wopheni"
    local spaced_tree = "0p1/2a0\t0\t3\twop \t我\31\n0ua0\t3\t7\the ni\t和你\31"
    ctx:set_property("nova_tree", spaced_tree)
    local orig_ps = Candidate("nova_ps", 0, 7, "我和你")
    local p_out = {}
    yield = function(c) p_out[#p_out + 1] = c end
    hooks.filter.func(stream({ orig_ps }), env)
    -- 篡改首选被拦截，cands[1] 仍为 orig_ps；带空格第 4 列与 p1/2 / u 块成功追加备选并标 o
    check(#p_out == 1 and rawequal(p_out[1], orig_ps), "phonoshape blocks cands[1] hijack while nova_tree active")
    local t_after = ctx:get_property("nova_tree") or ""
    check(t_after:find("0p1/2a0\t0\t3\twop \t我\31", 1, true) ~= nil, "block 1 spaced key preserved")
    check(t_after:find("0uoa0\t3\t7\the ni\t和你\031\t和平\031\0317\0313", 1, true) ~= nil, "block 2 spaced key + u + add_alts preserved")
    local pf = assert(io.open(tmp_root .. "/user_data/plugin_data/ps_tree_probe.tsv", "rb"))
    local pdata = pf:read("a"); pf:close()
    check(pdata:find("probe\tmspy|false|true|false|wop |he ni|true", 1, true) ~= nil,
        "phonoshape layout reports mspy, spaced keys, and semicolon sp_keys (got: " .. pdata .. ")")

    -- 单字母未完成态 pending == true
    ctx.input = "w"
    ctx:set_property("nova_tree", "0a0\t0\t1\tw\tw\31")
    hooks.filter.func(stream({ Candidate("nova_ps_local", 0, 1, "w") }), env)
    local pf2 = assert(io.open(tmp_root .. "/user_data/plugin_data/ps_tree_probe.tsv", "rb"))
    local pdata2 = pf2:read("a"); pf2:close()
    check(pdata2:find("|true|w||true", 1, true) ~= nil, "phonoshape single-letter reports pending=true")

    -- 音形 Tab 聚焦（nova_ps_focus="1"，nova_cursor=""）下 nova.layout.focused == true
    local p_focus = tmp_root .. "/ps_suite/ps_focus_probe/"
    mkdir(p_focus)
    write_file(p_focus .. "manifest.yaml", "id: ps_focus_probe\ntype: hook\n")
    write_file(p_focus .. "hook.lua", [[
        return {
            on_filter = function(cands, c)
                nova.storage.set("focused", tostring(nova.layout(c).focused))
                return nil
            end,
        }
    ]])
    ctx:set_property("nova_hooks", p_focus)
    ctx:set_property("nova_plugins_gen", "ps_focus_probe_1")
    ctx.input = "nihk"
    ctx:set_property("nova_cursor", "")
    ctx:set_property("nova_ps_focus", "1")
    ctx:set_property("nova_tree", "0fa0\t0\t4\tnihk\t你好\31")
    hooks.filter.func(stream({ Candidate("nova_ps", 0, 4, "你好") }), env)
    local ff = assert(io.open(tmp_root .. "/user_data/plugin_data/ps_focus_probe.tsv", "rb"))
    local fdata = ff:read("a"); ff:close()
    check(fdata:find("focused\ttrue", 1, true) ~= nil, "phonoshape nova_ps_focus sets nova.layout(c).focused=true")
    ctx:set_property("nova_ps_focus", "")
    ctx:set_property("nova_hooks", p_probe)
    ctx:set_property("nova_plugins_gen", "ps_probe_2")

    -- quanpin 音形 is_quanpin == true
    ctx:set_property("nova_ps_sp", "quanpin")
    ctx.input = "nihao"
    ctx:set_property("nova_tree", "0a0\t0\t5\tni hao\t你好\31")
    hooks.filter.func(stream({ Candidate("nova_ps", 0, 5, "你好") }), env)
    local pf3 = assert(io.open(tmp_root .. "/user_data/plugin_data/ps_tree_probe.tsv", "rb"))
    local pdata3 = pf3:read("a"); pf3:close()
    check(pdata3:find("probe\tquanpin|true|false|false|ni hao||false", 1, true) ~= nil, "phonoshape quanpin layout reports is_quanpin=true")

    -- 含 x / t 块或显式大写/反引号辅码时拒绝 add_alts
    ctx:set_property("nova_ps_sp", "zrm")
    ctx:set_property("nova_ps_aux_mode", "explicit")
    ctx.input = "wopheni"
    ctx:set_property("nova_tree", "0xa0\t0\t3\twop \t我\31\n0a0\t3\t7\the ni\t和你\31")
    hooks.filter.func(stream({ orig_ps }), env)
    check((ctx:get_property("nova_tree") or ""):find("和平", 1, true) == nil, "phonoshape x block refuses add_alts")

    ctx:set_property("nova_tree", "0a0\t0\t3\twop \t我\31\n0ta0\t3\t7\the ni\t和你\31")
    hooks.filter.func(stream({ orig_ps }), env)
    check((ctx:get_property("nova_tree") or ""):find("和平", 1, true) == nil, "phonoshape t block refuses add_alts")

    ctx.input = "wo`p"
    ctx:set_property("nova_tree", "0a0\t0\t4\two`p \t我\31")
    hooks.filter.func(stream({ Candidate("nova_ps", 0, 4, "我") }), env)
    check((ctx:get_property("nova_tree") or ""):find("和平", 1, true) == nil, "phonoshape backtick aux refuses add_alts")

    -- aux-code-hint (on_annotate) 在智能音形下正常通过 nova_ps_decode.aux_code 输出辅码注释
    local p_ann = tmp_root .. "/ps_suite/aux-code-hint/"
    mkdir(p_ann)
    write_file(p_ann .. "manifest.yaml", "id: aux-code-hint\ntype: hook\ncapabilities: [candidate_annotation]\nhook_point: [filter]\n")
    write_file(p_ann .. "hook.lua", [[
        return {
            on_annotate = function(items)
                local out = {}
                for _, item in ipairs(items) do
                    local c = nova.aux_code(item.id)
                    if c then out[item.id] = { label = c } end
                end
                return out
            end,
        }
    ]])
    local saved_ps_decode = package.loaded["nova_ps_decode"]
    package.loaded["nova_ps_decode"] = {
        aux_code = function(_, text) return text == "哦" and "kb" or nil end,
    }
    ctx:set_property("nova_hooks", p_ann)
    ctx:set_property("nova_plugins_gen", "ps_ann_1")
    ctx.input = "wo"
    ctx:set_property("nova_tree", "0oa0\t0\t2\two\t我\031\t哦\031\0312\0310")
    hooks.filter.func(stream({ Candidate("nova_ps", 0, 2, "我") }), env)
    check((ctx:get_property("nova_annotations") or "") == "1:1:dim:12:kb",
        "phonoshape aux-code-hint on_annotate works via nova_ps_decode.aux_code (got: " .. tostring(ctx:get_property("nova_annotations")) .. ")")
    package.loaded["nova_ps_decode"] = saved_ps_decode
    ctx:set_property("nova_annotations", "")
    ctx:set_property("nova_annotation_source", "")

    -- 13c. 若存在真实 ../nova-plugins/plugins，端到端实测真实市场插件（mode-switch/pairsym/emoji-suggest/rmb-uppercase/component-lookup/sp-jianpin/english-complete）
    local real_plugins = "../nova-plugins/plugins"
    if os.execute('test -d "' .. real_plugins .. '/emoji-suggest"') then
        local real_list = {}
        for _, id in ipairs({ "mode-switch", "pairsym", "emoji-suggest", "rmb-uppercase", "component-lookup",
                              "sp-jianpin", "sp-typo-adjacent", "sp-typo-swap", "english-complete", "abbrev-memory" }) do
            local rd = tmp_root .. "/real_suite/" .. id .. "/"
            mkdir(rd)
            assert(os.execute('cp -R "' .. real_plugins .. '/' .. id .. '/"* "' .. rd .. '"'))
            real_list[#real_list + 1] = rd
        end
        ctx:set_property("nova_hooks", table.concat(real_list, "\n"))
        ctx:set_property("nova_plugins_gen", "ps_real_1")
        ctx:set_property("nova_layout_type", "phonoshape")
        ctx:set_property("nova_ps_sp", "zrm")
        ctx:set_property("nova_ps_aux_mode", "lower")
        ctx:set_property("nova_output", "")
        ctx:set_property("nova_output_owner", "")
        ctx:set_property("nova_idle_ms", "")
        ctx:set_property("nova_idle_state", "")

        -- real mode-switch: Ctrl+Shift+F (ctrl=true, shift=true, 0x46)
        local key_csf = {
            keycode = 0x46,
            ctrl = function() return true end,
            shift = function() return true end,
            alt = function() return false end,
            super = function() return false end,
            release = function() return false end,
        }
        check(hooks.processor.func(key_csf, env) == 1 and ctx:get_property("nova_output") == "s2t.json",
            "real mode-switch toggles s2t.json in phonoshape")

        -- real rmb-uppercase: R100
        local rmb_out = {}
        yield = function(c) rmb_out[#rmb_out + 1] = c end
        hooks.translator.func("R100", { _start = 0, _end = 4 }, env)
        check(#rmb_out >= 1 and rmb_out[1].text == "壹佰元整", "real rmb-uppercase translates R100 in phonoshape")

        -- real component-lookup + real emoji-suggest + real pairsym (backslash + q) + sp-jianpin blocked
        ctx.input = "hoho"
        ctx:set_property("nova_tree", "0a0\t0\t4\thoho\t好好\31")
        local comp_top = Candidate("nova_ps", 0, 4, "好好")
        local comp_out = {}
        yield = function(c) comp_out[#comp_out + 1] = c end
        hooks.filter.func(stream({ comp_top }), env)
        local t_comp = ctx:get_property("nova_tree") or ""
        check(rawequal(comp_out[1], comp_top) and t_comp:find("炎\31", 1, true) ~= nil,
            "real component-lookup adds 炎 without altering cands[1] in phonoshape")

        ctx.input = "haha"
        ctx:set_property("nova_tree", "0a0\t0\t4\thaha\t哈哈\31")
        local em_top = Candidate("nova_ps", 0, 4, "哈哈")
        local em_out = {}
        yield = function(c) em_out[#em_out + 1] = c end
        hooks.filter.func(stream({ em_top }), env)
        local t_em = ctx:get_property("nova_tree") or ""
        check(rawequal(em_out[1], em_top) and t_em:find("😄", 1, true) ~= nil,
            "real emoji-suggest adds emoji alt in phonoshape")

        -- real pairsym: \ + q wraps 哈哈 -> （哈哈）
        local plain_key = function(kc)
            return {
                keycode = kc,
                ctrl = function() return false end,
                shift = function() return false end,
                alt = function() return false end,
                super = function() return false end,
                release = function() return false end,
            }
        end
        check(hooks.processor.func(plain_key(0x5c), env) == 1, "real pairsym accepts backslash in phonoshape")
        check(hooks.processor.func(plain_key(0x77), env) == 1, "real pairsym accepts w in phonoshape")
        hooks.filter.func(stream({ em_top }), env)
        check((ctx:get_property("nova_tree") or ""):find("（哈哈）", 1, true) ~= nil,
            "real pairsym injects （哈哈） alt in phonoshape")
        ctx:fire_commit("（哈哈）")

        -- real english-complete: blocked in lower, allowed in explicit
        ctx.input = "pyth"
        ctx:set_property("nova_tree", "0ea0\t0\t4\tpyth\tpyth\31")
        hooks.filter.func(stream({ Candidate("nova_ps", 0, 4, "pyth") }), env)
        check((ctx:get_property("nova_tree") or "") == "0ea0\t0\t4\tpyth\tpyth\31",
            "real english-complete blocked in phonoshape lower mode")

        ctx:set_property("nova_ps_aux_mode", "explicit")
        hooks.filter.func(stream({ Candidate("nova_ps", 0, 4, "pyth") }), env)
        check((ctx:get_property("nova_tree") or ""):find("python", 1, true) ~= nil,
            "real english-complete allowed in phonoshape explicit mode")
    end

    -- 13d. nova_pending_punctuation 在智能音形下放行且绝不抢夺 / ; [ ` '
    local km_dir = tmp_root .. "/ps_km/"
    mkdir(km_dir)
    write_file(km_dir .. "keys.yaml", "pending_punctuation: true\n")
    local pend = require("nova_pending_punctuation")
    local pend_commits, pend_replayed = {}, {}
    local pctx = make_ctx()
    pctx.update_notifier = { connect = function() return { disconnect = function() end } end }
    pctx.option_update_notifier = { connect = function() return { disconnect = function() end } end }
    pctx.input = ""
    pctx.caret_pos = 0
    pctx.commit_text = "你好"
    pctx:set_property("nova_layout_type", "phonoshape")
    pctx:set_property("nova_keymap_dirs", km_dir)
    pctx:set_property("nova_plugins_gen", "ps_pend_1")
    pctx:set_property("nova_pending_prefix", "")
    pctx:set_property("nova_cursor", "")
    pctx:set_property("nova_qp_raw", "")
    function pctx:get_option(k) return false end
    function pctx:clear() self.input = ""; self.caret_pos = 0; self:set_property("nova_pending_prefix", "") end
    function pctx:commit() pend_commits[#pend_commits + 1] = (self:get_property("nova_pending_prefix") or "") .. self.commit_text; self:clear() end

    KeyEvent = function(b) return { byte = b } end
    local penv = {
        engine = {
            context = pctx,
            schema = {
                config = {
                    get_string = function(_, path)
                        if path == "punctuator/half_shape/," then return "，" end
                        if path == "punctuator/half_shape/;" then return "；" end
                        return nil
                    end,
                },
            },
            commit_text = function(_, t) pend_commits[#pend_commits + 1] = t end,
            process_key = function(_, ev) pend_replayed[#pend_replayed + 1] = ev.byte end,
        },
    }
    local function mk_key(kc)
        return {
            keycode = kc,
            release = function() return false end,
            ctrl = function() return false end,
            alt = function() return false end,
            super = function() return false end,
            shift = function() return false end,
        }
    end
    pend.init(penv)
    -- 空输入逗号交由 Rime 独立标点处理
    check(pend.func(mk_key(0x2c), penv) == 2, "phonoshape pending_punctuation passes standalone comma when input empty")

    -- 组字中按音形内部符号键 / ; [ ` ' 必须放行 (return 2)
    pctx.input = "ni"
    pctx.caret_pos = 2
    for _, kc in ipairs({ 0x2f, 0x3b, 0x5b, 0x60, 0x27 }) do
        check(pend.func(mk_key(kc), penv) == 2,
            string.format("phonoshape pending_punctuation yields internal key 0x%02x while composing", kc))
        check((pctx:get_property("nova_pending_prefix") or "") == "", "internal key did not touch pending prefix")
    end

    -- 组字中按逗号暂存分句
    pctx.input = "nihk"
    pctx.caret_pos = 4
    pctx.commit_text = "你好"
    check(pend.func(mk_key(0x2c), penv) == 1, "phonoshape pending_punctuation stages comma while composing")
    check(pctx:get_property("nova_pending_prefix") == "你好，" and pctx.input == "",
        "phonoshape pending_punctuation saved 你好， and cleared input")

    -- 已有暂存前文且正在续写新句时，按 / ; [ ` ' 依然放行给 nova_phonoshape.keys
    pctx.input = "wo"
    pctx.caret_pos = 2
    for _, kc in ipairs({ 0x2f, 0x3b, 0x5b, 0x60, 0x27 }) do
        check(pend.func(mk_key(kc), penv) == 2,
            string.format("phonoshape pending_punctuation yields internal key 0x%02x with active prefix", kc))
        check(pctx:get_property("nova_pending_prefix") == "你好，", "internal key kept pending prefix intact")
    end

    -- 仅剩暂存前文时 Backspace 撤回并重放 raw
    pctx.input = ""
    pctx.caret_pos = 0
    check(pend.func(mk_key(0xff08), penv) == 1, "phonoshape pending_punctuation backspace pops staged clause")
    check((pctx:get_property("nova_pending_prefix") or "") == "" and table.concat(pend_replayed) == "nihk",
        "phonoshape pending_punctuation backspace replayed raw nihk")

    -- 再次暂存后 Space 提交
    pctx.input = "nihk"
    pctx.caret_pos = 4
    pctx.commit_text = "你好"
    check(pend.func(mk_key(0x2c), penv) == 1, "restage comma")
    pctx.commit_text = ""
    check(pend.func(mk_key(0x20), penv) == 1 and pend_commits[#pend_commits] == "你好，",
        "phonoshape pending_punctuation space commits staged prefix")
    pend.fini(penv)

    ctx:set_property("nova_layout_type", "")
    ctx:set_property("nova_ps_sp", "")
    ctx:set_property("nova_ps_aux_mode", "")
    ctx:set_property("nova_output", "")
    ctx:set_property("nova_output_owner", "")
    ctx.get_option, ctx.set_option, ctx.is_composing, ctx.refresh_non_confirmed_composition = nil, nil, nil, nil
end

-- 14. nova.candidates 完整读写 API、能力守卫、红线强制与多字词 on_annotate
do
    -- 14a. page_size(ctx) 钳制、nova_alt_label_start=="2" 钳制 <=8、nova_candidate_count 白名单与只读表
    local p_ps = tmp_root .. "/cand_page_size/"
    mkdir(p_ps)
    write_file(p_ps .. "manifest.yaml", "id: cand_page_size\ntype: hook\n")
    write_file(p_ps .. "hook.lua", [[
        return {
            on_key = function(key, c)
                local ro_ok = not pcall(function() nova.candidates.add = function() end end)
                local raw_prop = c:get_property("nova_candidate_count") or ""
                nova.storage.set("ps", tostring(nova.candidates.page_size(c)) .. "|" .. raw_prop .. "|" .. tostring(ro_ok))
                return true
            end,
        }
    ]])
    ctx:set_property("nova_hooks", p_ps)
    ctx:set_property("nova_plugins_gen", "cand_ps_1")

    local function read_kv(id)
        local f = io.open(tmp_root .. "/user_data/plugin_data/" .. id .. ".tsv", "rb")
        if not f then return {} end
        local txt = f:read("a") or ""
        f:close()
        local out = {}
        for k, v in txt:gmatch("([^\t\n]+)\t([^\n]*)\n?") do out[k] = v end
        return out
    end

    local ps_cases = {
        { "", "", "8||true" },
        { "abc", "", "8|abc|true" },
        { "1", "", "3|1|true" },
        { "3", "", "3|3|true" },
        { "5.9", "", "5|5.9|true" },
        { "9", "", "9|9|true" },
        { "15", "", "9|15|true" },
        { "9", "2", "8|9|true" },
        { "6", "2", "6|6|true" },
        { "", "2", "8||true" },
    }
    for _, tc in ipairs(ps_cases) do
        ctx:set_property("nova_candidate_count", tc[1])
        ctx:set_property("nova_alt_label_start", tc[2])
        check(hooks.processor.func({ keycode = 0x61 }, env) == 1, "page_size probe ran")
        check(read_kv("cand_page_size").ps == tc[3],
            string.format("page_size(%q, label_start=%q) expected %s got %s", tc[1], tc[2], tc[3], tostring(read_kv("cand_page_size").ps)))
    end

    -- 14b. current(ctx) 只读深拷贝快照（优先 f 否则 o，分页/标志/span/share/code/label_start 与不可变性）
    local p_cur = tmp_root .. "/cand_current/"
    mkdir(p_cur)
    write_file(p_cur .. "manifest.yaml", "id: cand_current\ntype: hook\n")
    write_file(p_cur .. "hook.lua", [[
        return {
            on_filter = function(cands, c)
                local snap = nova.candidates.current(c)
                if not snap then
                    nova.storage.set("snap", "NIL")
                    return nil
                end
                local it1 = snap.items[1]
                local it2 = snap.items[2]
                local summary = table.concat({
                    tostring(snap.block_index), tostring(snap.focused),
                    tostring(snap.page), tostring(snap.total_pages),
                    tostring(snap.page_size), tostring(snap.label_start),
                    tostring(snap.block.index), tostring(snap.block.from), tostring(snap.block.to),
                    tostring(snap.block.key), tostring(snap.block.text),
                    tostring(snap.block.pinned), tostring(snap.block.uncertain),
                    tostring(snap.block.corrected), tostring(snap.block.aux), tostring(snap.block.typo),
                    tostring(#snap.items),
                    it1 and (it1.index .. ":" .. it1.label .. ":" .. it1.text .. ":" .. it1.from .. ":" .. it1.to .. ":" .. tostring(it1.code) .. ":" .. tostring(it1.share)) or "",
                    it2 and (it2.index .. ":" .. it2.label .. ":" .. it2.text .. ":" .. it2.from .. ":" .. it2.to .. ":" .. tostring(it2.code) .. ":" .. tostring(it2.share)) or "",
                }, "|")
                -- 验证深拷贝：篡改快照绝不影响宿主树或再次读取
                snap.block.text = "TAMPERED"
                if it1 then it1.text = "TAMPERED" end
                local snap2 = nova.candidates.current(c)
                assert(snap2.block.text ~= "TAMPERED")
                if snap2.items[1] then assert(snap2.items[1].text ~= "TAMPERED") end
                nova.storage.set("snap", summary)
                return nil
            end,
        }
    ]])
    ctx:set_property("nova_hooks", p_cur)
    ctx:set_property("nova_plugins_gen", "cand_cur_1")
    ctx:set_property("nova_candidate_count", "6")
    ctx:set_property("nova_alt_label_start", "")
    ctx.input = "nihkwo"
    yield = function() end

    -- 无展开列 -> nil
    ctx:set_property("nova_tree", "0a0\t0\t4\tnihk\t你好\31")
    hooks.filter.func(stream({ Candidate("sentence", 0, 4, "你好") }), env)
    check(read_kv("cand_current").snap == "NIL", "current(ctx) returns nil when no column is open")

    -- o 块快照（含 p1/3、1uc 标志、share/code/from/to）
    ctx:set_property("nova_tree", "1ucop1/3a2\t0\t4\tnihk\t你好\03150\t拟好\03130\0314\0310\031nihk\t你\03110\0312")
    hooks.filter.func(stream({ Candidate("sentence", 0, 4, "你好") }), env)
    check(read_kv("cand_current").snap == "1|false|1|3|6|1|1|0|4|nihk|你好|true|true|true|false|false|2|1:1:拟好:0:4:nihk:30|2:2:你:0:2:nil:10",
        "current(ctx) parses overview block, page, flags, items (got: " .. tostring(read_kv("cand_current").snap) .. ")")

    -- f 块优先于 o 块，且支持 label_start == 2
    ctx:set_property("nova_alt_label_start", "2")
    ctx:set_property("nova_tree", "0oa0\t0\t4\tnihk\t你好\31\t拟好\31\0314\n0fa1p2/4\t4\t6\two\t我\31\t握\03125\0316")
    hooks.filter.func(stream({ Candidate("sentence", 0, 6, "你好我") }), env)
    check(read_kv("cand_current").snap == "2|true|2|4|6|2|2|4|6|wo|我|false|false|false|false|false|1|1:2:握:4:6:nil:25|",
        "current(ctx) prioritizes f over o and respects label_start=2 (got: " .. tostring(read_kv("cand_current").snap) .. ")")

    -- 只读 current(ctx) 允许观察含 x 标记的块
    ctx:set_property("nova_alt_label_start", "")
    ctx:set_property("nova_tree", "0xoa0\t0\t4\tnihk\t你好\31\t拟好\31\0314")
    hooks.filter.func(stream({ Candidate("sentence", 0, 4, "你好") }), env)
    check(read_kv("cand_current").snap:find("|false|false|false|true|false|", 1, true) ~= nil,
        "current(ctx) reads aux flag on x block")

    -- 14c. 无 candidate_column 能力：默认末尾 add 可用；front / N / set / remove / open / close 一律报能力错误
    local p_nocap = tmp_root .. "/cand_nocap/"
    mkdir(p_nocap)
    write_file(p_nocap .. "manifest.yaml", "id: cand_nocap\ntype: hook\n")
    write_file(p_nocap .. "hook.lua", [[
        return {
            on_filter = function(cands, c)
                local ok_back = nova.candidates.add(c, { "追加1", "你好", "追加2" })
                local ok_front = pcall(function() nova.candidates.add(c, { "前插" }, { position = "front" }) end)
                local ok_pos = pcall(function() nova.candidates.add(c, { "定插" }, { position = 1 }) end)
                local ok_set = pcall(function() nova.candidates.set(c, { "替换" }) end)
                local ok_rm = pcall(function() nova.candidates.remove(c, { 1 }) end)
                local ok_open = pcall(function() nova.candidates.open(c, 1) end)
                local ok_close = pcall(function() nova.candidates.close(c) end)
                nova.storage.set("res", table.concat({
                    tostring(ok_back), tostring(ok_front), tostring(ok_pos),
                    tostring(ok_set), tostring(ok_rm), tostring(ok_open), tostring(ok_close),
                }, ","))
                return nil
            end,
        }
    ]])
    ctx:set_property("nova_hooks", p_nocap)
    ctx:set_property("nova_plugins_gen", "cand_nocap_1")
    ctx:set_property("nova_candidate_count", "8")
    ctx.input = "nihk"
    ctx:set_property("nova_tree", "0a0\t0\t4\tnihk\t你好\31\t已有\31\0314")
    hooks.filter.func(stream({ Candidate("sentence", 0, 4, "你好") }), env)
    check(read_kv("cand_nocap").res == "true,false,false,false,false,false,false",
        "without candidate_column: trailing add works, privileged ops raise (got: " .. tostring(read_kv("cand_nocap").res) .. ")")
    local tree_nc = ctx:get_property("nova_tree") or ""
    check(tree_nc:find("0oa0\t0\t4\tnihk\t你好\031\t已有\031\0314\t追加1\031\0314\t追加2\031\0314", 1, true) ~= nil,
        "trailing add deduplicated main text and opened o (got: " .. tree_nc:gsub("[%c]", "|") .. ")")

    -- 14d. 有 candidate_column 能力：add(front/N/open=false/clean/span/clamp)、set、remove、open、close 全套操作
    local p_col = tmp_root .. "/cand_col/"
    mkdir(p_col)
    write_file(p_col .. "manifest.yaml", "id: cand_col\ntype: hook\ncapabilities: [candidate_column]\n")
    write_file(p_col .. "hook.lua", [[
        return {
            on_key = function(key, c)
                -- 非 on_filter 回调中所有写操作均返回 false
                local r = {
                    nova.candidates.add(c, { "违" }),
                    nova.candidates.set(c, { "违" }),
                    nova.candidates.remove(c, { 1 }),
                    nova.candidates.open(c, 1),
                    nova.candidates.close(c),
                }
                nova.storage.set("key_writes", table.concat({
                    tostring(r[1]), tostring(r[2]), tostring(r[3]), tostring(r[4]), tostring(r[5]),
                }, ","))
                return true
            end,
            on_filter = function(cands, c)
                local mode = nova.storage.get("mode") or ""
                if mode == "add_front_clamp" then
                    -- 现有 3 项，page_size=4：front 插 2 项 -> 截断到 4 项
                    local ok = nova.candidates.add(c, {
                        { text = "顶\t1\n\31\127", from = 0, to = 4, code = "ni\31hk", share = 40 },
                        { text = "坏越界", to = 99 },
                        { text = "坏倒挂", from = 3, to = 2 },
                        "顶2",
                    }, { position = "front" })
                    nova.storage.set("ok", tostring(ok))
                elseif mode == "add_pos2" then
                    local ok = nova.candidates.add(c, { "插二" }, { position = 2 })
                    nova.storage.set("ok", tostring(ok))
                elseif mode == "add_no_open" then
                    local ok = nova.candidates.add(c, { "静默" }, { open = false })
                    nova.storage.set("ok", tostring(ok))
                elseif mode == "set_reorder" then
                    local cur = nova.candidates.current(c)
                    -- 反序 + 去重主词 + 超页截断（page_size=3）
                    local list = { cur.block.text, cur.items[3], cur.items[1], "新增A", "新增B" }
                    local ok = nova.candidates.set(c, list)
                    nova.storage.set("ok", tostring(ok))
                elseif mode == "set_empty" then
                    local ok = nova.candidates.set(c, {})
                    nova.storage.set("ok", tostring(ok))
                elseif mode == "remove_mixed" then
                    local ok = nova.candidates.remove(c, { 1, "丙" })
                    nova.storage.set("ok", tostring(ok))
                elseif mode == "remove_all" then
                    local ok = nova.candidates.remove(c, { 1, 2 })
                    nova.storage.set("ok", tostring(ok))
                elseif mode == "open_switch" then
                    local ok1 = nova.candidates.open(c, 1)
                    local cur1 = nova.candidates.current(c)
                    local ok2 = nova.candidates.open(c, 2)
                    local cur2 = nova.candidates.current(c)
                    nova.storage.set("ok", tostring(ok1) .. "," .. tostring(cur1 and cur1.block_index) .. "," .. tostring(ok2) .. "," .. tostring(cur2 and cur2.block_index))
                elseif mode == "close_col" then
                    local ok1 = nova.candidates.close(c)
                    local cur1 = nova.candidates.current(c)
                    local ok2 = nova.candidates.close(c)
                    nova.storage.set("ok", tostring(ok1) .. "," .. tostring(cur1 == nil) .. "," .. tostring(ok2))
                elseif mode == "open_close_focused" then
                    local ok1 = nova.candidates.open(c, 1)
                    local ok2 = nova.candidates.close(c)
                    nova.storage.set("ok", tostring(ok1) .. "," .. tostring(ok2))
                elseif mode == "redline_all" then
                    local r = {
                        nova.candidates.add(c, { "禁" }),
                        nova.candidates.set(c, { "禁" }),
                        nova.candidates.remove(c, { 1 }),
                        nova.candidates.open(c, 1),
                        nova.candidates.close(c),
                    }
                    nova.storage.set("ok", table.concat({
                        tostring(r[1]), tostring(r[2]), tostring(r[3]), tostring(r[4]), tostring(r[5]),
                    }, ","))
                end
                return nil
            end,
        }
    ]])
    ctx:set_property("nova_hooks", p_col)
    ctx:set_property("nova_plugins_gen", "cand_col_1")
    ctx:set_property("nova_candidate_count", "4")
    ctx:set_property("nova_alt_label_start", "")
    ctx.input = "nihk"

    local function set_col_mode(m)
        write_file(tmp_root .. "/user_data/plugin_data/cand_col.tsv", "mode\t" .. m .. "\n")
        -- Force reload to re-read storage file
        ctx:set_property("nova_plugins_gen", "cand_col_" .. m .. "_" .. tostring(passed))
    end

    -- on_key 里所有写操作均返回 false 且不改树
    local orig_tree = "0oa0\t0\t4\tnihk\t你好\31\t甲\31\0314\t乙\31\0314"
    ctx:set_property("nova_tree", orig_tree)
    check(hooks.processor.func({ keycode = 0x61 }, env) == 1, "on_key probe ran")
    check(read_kv("cand_col").key_writes == "false,false,false,false,false", "all write ops return false outside on_filter")
    check(ctx:get_property("nova_tree") == orig_tree, "tree unchanged after on_key write attempts")

    -- add front + clean + span filter + clamp to page_size=4
    set_col_mode("add_front_clamp")
    ctx:set_property("nova_tree", "0oa0\t0\t4\tnihk\t你好\31\t甲\31\0314\t乙\31\0314\t丙\31\0314")
    local top_c = Candidate("sentence", 0, 4, "你好")
    local out_c = {}
    yield = function(x) out_c[#out_c + 1] = x end
    hooks.filter.func(stream({ top_c }), env)
    check(read_kv("cand_col").ok == "true", "add front returned true")
    check(rawequal(out_c[1], top_c), "cands[1] preserved untouched")
    check(ctx:get_property("nova_tree") == "0oa0\t0\t4\tnihk\t你好\31\t顶1\03140\0314\0310\031nihk\t顶2\31\0314\t甲\31\0314\t乙\31\0314",
        "add front sanitized, rejected bad spans, clamped to page_size=4 (got: " .. (ctx:get_property("nova_tree") or ""):gsub("[%c]", "|") .. ")")

    -- add position = 2
    set_col_mode("add_pos2")
    ctx:set_property("nova_tree", "0oa0\t0\t4\tnihk\t你好\31\t甲\31\0314\t乙\31\0314")
    hooks.filter.func(stream({ top_c }), env)
    check(ctx:get_property("nova_tree") == "0oa0\t0\t4\tnihk\t你好\31\t甲\31\0314\t插二\31\0314\t乙\31\0314",
        "add position=2 inserted at index 2")

    -- add open = false does not open o
    set_col_mode("add_no_open")
    ctx:set_property("nova_tree", "0a0\t0\t4\tnihk\t你好\31")
    hooks.filter.func(stream({ top_c }), env)
    check(ctx:get_property("nova_tree") == "0a0\t0\t4\tnihk\t你好\31\t静默\31\0314",
        "add open=false attached alt without setting o")

    -- set reorder + dedup main word + clamp to page_size=3
    set_col_mode("set_reorder")
    ctx:set_property("nova_candidate_count", "3")
    ctx:set_property("nova_tree", "0oa0\t0\t4\tnihk\t你好\31\t甲\03115\0314\t乙\03110\0314\t丙\0315\0314")
    hooks.filter.func(stream({ top_c }), env)
    check(ctx:get_property("nova_tree") == "0oa0\t0\t4\tnihk\t你好\31\t丙\0315\0314\0310\t甲\03115\0314\0310\t新增A\31\0314",
        "set reordered, preserved share, deduplicated main text, clamped to page_size=3 (got: " .. (ctx:get_property("nova_tree") or ""):gsub("[%c]", "|") .. ")")

    -- set empty on unfocused o block collapses o; on focused f block preserves f
    set_col_mode("set_empty")
    ctx:set_property("nova_candidate_count", "8")
    ctx:set_property("nova_tree", "0oa0\t0\t4\tnihk\t你好\31\t甲\31\0314")
    hooks.filter.func(stream({ top_c }), env)
    check(ctx:get_property("nova_tree") == "0a0\t0\t4\tnihk\t你好\31", "set({}) on unfocused block strips o")

    set_col_mode("set_empty")
    ctx:set_property("nova_tree", "0fa0\t0\t4\tnihk\t你好\31\t甲\31\0314")
    hooks.filter.func(stream({ top_c }), env)
    check(ctx:get_property("nova_tree") == "0fa0\t0\t4\tnihk\t你好\31", "set({}) on focused block keeps f")

    -- remove by 1-based index and exact text
    set_col_mode("remove_mixed")
    ctx:set_property("nova_tree", "0oa0\t0\t4\tnihk\t你好\31\t甲\31\0314\t乙\31\0314\t丙\31\0314\t丁\31\0314")
    hooks.filter.func(stream({ top_c }), env)
    check(ctx:get_property("nova_tree") == "0oa0\t0\t4\tnihk\t你好\31\t乙\31\0314\t丁\31\0314",
        "remove({1, '丙'}) removed index 1 and exact text '丙'")

    -- remove all alts on unfocused strips o; on focused keeps f
    set_col_mode("remove_all")
    ctx:set_property("nova_tree", "0oa0\t0\t4\tnihk\t你好\31\t甲\31\0314\t乙\31\0314")
    hooks.filter.func(stream({ top_c }), env)
    check(ctx:get_property("nova_tree") == "0a0\t0\t4\tnihk\t你好\31", "removing all alts on unfocused strips o")

    set_col_mode("remove_all")
    ctx:set_property("nova_tree", "0fa0\t0\t4\tnihk\t你好\31\t甲\31\0314\t乙\31\0314")
    hooks.filter.func(stream({ top_c }), env)
    check(ctx:get_property("nova_tree") == "0fa0\t0\t4\tnihk\t你好\31", "removing all alts on focused keeps f")

    -- open switches active o block (single column) and close collapses o
    ctx.input = "nihkwo"
    set_col_mode("open_switch")
    ctx:set_property("nova_tree", "0a0\t0\t4\tnihk\t你好\31\t拟好\31\0314\n0a0\t4\t6\two\t我\31\t握\31\0316")
    hooks.filter.func(stream({ Candidate("sentence", 0, 6, "你好我") }), env)
    check(read_kv("cand_col").ok == "true,1,true,2", "open switched active column from 1 to 2")
    check(ctx:get_property("nova_tree") == "0a0\t0\t4\tnihk\t你好\31\t拟好\31\0314\n0oa0\t4\t6\two\t我\31\t握\31\0316",
        "only block 2 has o after open(2)")

    set_col_mode("close_col")
    hooks.filter.func(stream({ Candidate("sentence", 0, 6, "你好我") }), env)
    check(read_kv("cand_col").ok == "true,true,false", "close collapsed o and second close returned false")
    check(ctx:get_property("nova_tree") == "0a0\t0\t4\tnihk\t你好\31\t拟好\31\0314\n0a0\t4\t6\two\t我\31\t握\31\0316",
        "tree has no o after close")

    -- open / close NEVER override active focus f
    set_col_mode("open_close_focused")
    local f_tree = "0a0\t0\t4\tnihk\t你好\31\t拟好\31\0314\n0fa0\t4\t6\two\t我\31\t握\31\0316"
    ctx:set_property("nova_tree", f_tree)
    hooks.filter.func(stream({ Candidate("sentence", 0, 6, "你好我") }), env)
    check(read_kv("cand_col").ok == "false,false" and ctx:get_property("nova_tree") == f_tree,
        "open and close refuse to touch focused f block")

    -- 红线强制：大写辅码、反引号辅码、x 块、t 块下所有写操作一律返回 false
    local redline_cases = {
        { "nihkA", "0oa0\t0\t5\tnihkA\t你好\31\t甲\31\0315", "uppercase aux" },
        { "nihk`a", "0oa0\t0\t6\tnihk`a\t你好\31\t甲\31\0316", "backtick aux" },
        { "nihkwo", "0oa0\t0\t4\tnihk\t你好\31\t甲\31\0314\n0xa0\t4\t6\two\t我\31", "x block" },
        { "nihkwo", "0oa0\t0\t4\tnihk\t你好\31\t甲\31\0314\n0ta0\t4\t6\two\t我\31", "t block" },
    }
    for _, rc in ipairs(redline_cases) do
        set_col_mode("redline_all")
        ctx.input = rc[1]
        ctx:set_property("nova_tree", rc[2])
        hooks.filter.func(stream({ Candidate("sentence", 0, #rc[1], "你好") }), env)
        check(read_kv("cand_col").ok == "false,false,false,false,false", "redline blocks all writes for " .. rc[3])
        check(ctx:get_property("nova_tree") == rc[2], "redline leaves tree intact for " .. rc[3])
    end

    -- 全拼简拼占位符 V 不算辅码：nova.candidates 写操作正常放行
    set_col_mode("add_pos2")
    ctx.input = "niVhk"
    ctx:set_property("nova_tree", "0oa0\t0\t5\tniVhk\t你好\31\t甲\31\0315\t乙\31\0315")
    hooks.filter.func(stream({ Candidate("sentence", 0, 5, "你好") }), env)
    check(read_kv("cand_col").ok == "true" and (ctx:get_property("nova_tree") or ""):find("插二", 1, true) ~= nil,
        "quanpin V placeholder allowed for nova.candidates writes")

    -- 14e. 放开多字词与英文词 on_annotate + page_size 截断 + label_start==2 + aux-code-hint 100% 兼容
    local p_m_ann = tmp_root .. "/multi_annotate/"
    local p_aux_compat = tmp_root .. "/aux_compat/"
    mkdir(p_m_ann); mkdir(p_aux_compat)
    write_file(p_m_ann .. "manifest.yaml", "id: multi_annotate\ntype: hook\ncapabilities: [candidate_annotation]\nhook_point: [filter]\n")
    write_file(p_m_ann .. "hook.lua", [[
        return {
            on_annotate = function(items)
                assert(#items == 4)
                assert(items[1].text == "妮" and items[1].index == 1 and items[1].label == "2" and items[1].block_index == 1 and items[1].focused == true)
                assert(items[2].text == "你好" and items[2].index == 2 and items[2].label == "3" and items[2].from == 0 and items[2].to == 4)
                assert(items[3].text == "hello" and items[3].index == 3 and items[3].label == "4")
                assert(items[4].text == "泥" and items[4].index == 4 and items[4].label == "5")
                -- 非单字调用 nova.aux_code 必须安全返回 nil
                assert(nova.aux_code(items[2].id) == nil)
                assert(nova.aux_code(items[3].id) == nil)
                local out = {}
                local c1 = nova.aux_code(items[1].id)
                if c1 then out[items[1].id] = { label = c1 } end
                out[items[2].id] = { label = "双字", color = "dim", size = 11 }
                out[items[3].id] = { label = "EN", color = "primary", size = 10 }
                return out
            end,
        }
    ]])
    local aux_reads = 0
    ReverseLookup = function()
        return {
            lookup = function(_, text)
                aux_reads = aux_reads + 1
                if text == "妮" then return "ni;nb" end
                if text == "泥" then return "ni;ns" end
                return ""
            end,
        }
    end
    ctx.input = "nihk"
    ctx:set_property("nova_candidate_count", "4")
    ctx:set_property("nova_alt_label_start", "2")
    ctx:set_property("nova_hooks", p_m_ann)
    ctx:set_property("nova_plugins_gen", "multi_ann_1")
    ctx:set_property("nova_tree", "0fa0\t0\t4\tnihk\t你\31\t妮\31\0312\0310\t你好\31\0314\0310\thello\31\0314\0310\t泥\31\0312\0310\t超页词\31\0314\0310")
    hooks.filter.func(stream({ Candidate("sentence", 0, 4, "你") }), env)
    check(ctx:get_property("nova_annotations") == "1:1:dim:12:nb\n1:2:dim:11:双字\n1:3:primary:10:EN",
        "multi-char & English on_annotate respects page_size=4 and label_start=2 (got: " .. tostring(ctx:get_property("nova_annotations")) .. ")")
    check(aux_reads == 1, "nova.aux_code skipped ReverseLookup for non-single-char items (reads=" .. aux_reads .. ")")

    -- 真实 aux-code-hint 插件（若存在）在混合多字/英文候选列上 100% 兼容（经典 + 2.0 音形双通）
    local real_aux = "../nova-plugins/plugins/aux-code-hint"
    if os.execute('test -d "' .. real_aux .. '"') then
        assert(os.execute('cp -R "' .. real_aux .. '/"* "' .. p_aux_compat .. '"'))
        ctx:set_property("nova_hooks", p_aux_compat)
        ctx:set_property("nova_plugins_gen", "aux_compat_1")
        ctx:set_property("nova_layout_type", "")
        hooks.filter.func(stream({ Candidate("sentence", 0, 4, "你") }), env)
        check(ctx:get_property("nova_annotations") == "1:1:dim:12:n\n1:4:dim:12:n",
            "real aux-code-hint annotates only single chars and ignores multi-char/English (got: " .. tostring(ctx:get_property("nova_annotations")) .. ")")

        -- 2.0 音形模式下 aux-code-hint 同样跳过多字词
        local ps_aux_calls = 0
        local saved_ps = package.loaded["nova_ps_decode"]
        package.loaded["nova_ps_decode"] = {
            aux_code = function(_, text)
                ps_aux_calls = ps_aux_calls + 1
                if text == "妮" then return "nb" end
                if text == "泥" then return "ns" end
                return nil
            end,
        }
        ctx:set_property("nova_layout_type", "phonoshape")
        hooks.filter.func(stream({ Candidate("nova_ps", 0, 4, "你") }), env)
        check(ctx:get_property("nova_annotations") == "1:1:dim:12:n\n1:4:dim:12:n" and ps_aux_calls == 2,
            "real aux-code-hint in phonoshape 2.0 skips multi-char/English cleanly (got: " .. tostring(ctx:get_property("nova_annotations")) .. ", calls=" .. ps_aux_calls .. ")")
        package.loaded["nova_ps_decode"] = saved_ps
        ctx:set_property("nova_layout_type", "")
    end

    ReverseLookup = nil
    ctx:set_property("nova_candidate_count", "")
    ctx:set_property("nova_alt_label_start", "")
    ctx:set_property("nova_annotations", "")
    ctx:set_property("nova_annotation_source", "")

    -- 14f. 额外边界验证：on_translate/on_commit/on_idle 禁写、2.0 音形双通、label_start==2 钳制 8、非法 position、filter->annotate 流水线
    local p_edge = tmp_root .. "/cand_edge/"
    local p_pipe_ann = tmp_root .. "/cand_pipe_ann/"
    mkdir(p_edge); mkdir(p_pipe_ann)
    write_file(p_edge .. "manifest.yaml", "id: cand_edge\ntype: hook\ncapabilities: [candidate_column]\n")
    write_file(p_edge .. "hook.lua", [[
        return {
            on_translate = function(input, seg, c)
                nova.storage.set("tr_add", tostring(nova.candidates.add(c, { "违" })))
                return nil
            end,
            on_commit = function(text, c)
                nova.storage.set("cm_set", tostring(nova.candidates.set(c, { "违" })))
            end,
            on_idle = function(c)
                nova.storage.set("id_rm", tostring(nova.candidates.remove(c, { 1 })))
            end,
            on_filter = function(cands, c)
                local mode = nova.storage.get("edge_mode") or ""
                if mode == "bad_pos" then
                    local b1 = nova.candidates.add(c, { "a" }, { position = "middle" })
                    local b2 = nova.candidates.add(c, { "a" }, { position = 0 })
                    local b3 = nova.candidates.add(c, { "a" }, { position = -1 })
                    local b4 = nova.candidates.add(c, { "a" }, { position = 1.5 })
                    nova.storage.set("bad_pos", tostring(b1) .. "," .. tostring(b2) .. "," .. tostring(b3) .. "," .. tostring(b4))
                elseif mode == "clamp8" then
                    nova.candidates.set(c, { "1", "2", "3", "4", "5", "6", "7", "8", "9" })
                elseif mode == "ps_pipe" then
                    nova.candidates.add(c, { { text = "写会回星鱼", from = 0, to = 3 } }, { position = "front", block_idx = 1 })
                end
                return nil
            end,
        }
    ]])
    write_file(p_pipe_ann .. "manifest.yaml", "id: cand_pipe_ann\ntype: hook\ncapabilities: [candidate_annotation]\nhook_point: [filter]\n")
    write_file(p_pipe_ann .. "hook.lua", [[
        return {
            on_annotate = function(items)
                if items[1] and items[1].text == "写会回星鱼" then
                    return { [items[1].id] = { label = "管线" } }
                end
                return {}
            end,
        }
    ]])
    ctx:set_property("nova_hooks", p_edge .. "\n" .. p_pipe_ann)
    ctx:set_property("nova_plugins_gen", "cand_edge_1")
    ctx.input = "nihk"
    ctx:set_property("nova_tree", "0oa0\t0\t4\tnihk\t你好\31\t甲\31\0314")

    -- on_translate / on_commit / on_idle 禁写
    yield = function() end
    hooks.translator.func("nihk", { _start = 0, _end = 4 }, env)
    ctx:fire_commit("你好")
    ctx:set_property("nova_idle_fired", "1")
    ctx.refresh_non_confirmed_composition = function() end
    hooks.processor.func({ keycode = 0xffd1 }, env)
    local ekv = read_kv("cand_edge")
    check(ekv.tr_add == "false" and ekv.cm_set == "false" and ekv.id_rm == "false",
        "write ops refused in on_translate/on_commit/on_idle")

    -- 非法 position 返回 false
    write_file(tmp_root .. "/user_data/plugin_data/cand_edge.tsv", "edge_mode\tbad_pos\n")
    ctx:set_property("nova_plugins_gen", "cand_edge_2")
    hooks.filter.func(stream({ Candidate("sentence", 0, 4, "你好") }), env)
    check(read_kv("cand_edge").bad_pos == "false,false,false,false", "invalid position values return false")

    -- label_start == 2 + nova_candidate_count == 9 -> set 钳制到 8 项
    write_file(tmp_root .. "/user_data/plugin_data/cand_edge.tsv", "edge_mode\tclamp8\n")
    ctx:set_property("nova_plugins_gen", "cand_edge_3")
    ctx:set_property("nova_candidate_count", "9")
    ctx:set_property("nova_alt_label_start", "2")
    hooks.filter.func(stream({ Candidate("sentence", 0, 4, "你好") }), env)
    local t8 = ctx:get_property("nova_tree") or ""
    check(t8:find("\t8\31", 1, true) ~= nil and t8:find("\t9\31", 1, true) == nil,
        "set clamps to 8 items when label_start==2 even if nova_candidate_count==9")

    -- 2.0 音形下 on_filter 前插多字词（含 UTF-8 0x80..0x9F 字节）后，on_annotate 立即可见并注释
    write_file(tmp_root .. "/user_data/plugin_data/cand_edge.tsv", "edge_mode\tps_pipe\n")
    ctx:set_property("nova_plugins_gen", "cand_edge_4")
    ctx:set_property("nova_layout_type", "phonoshape")
    ctx:set_property("nova_ps_sp", "zrm")
    ctx:set_property("nova_candidate_count", "6")
    ctx:set_property("nova_alt_label_start", "")
    ctx.input = "wopheni"
    ctx:set_property("nova_tree", "0op1/2a0\t0\t3\twop \t我\31\t握\31\0313\n0ua0\t3\t7\the ni\t和你\31")
    hooks.filter.func(stream({ Candidate("nova_ps", 0, 7, "我和你") }), env)
    check((ctx:get_property("nova_tree") or ""):find("0op1/2a0\t0\t3\twop \t我\031\t写会回星鱼\031\0313\0310\t握\031\0313", 1, true) ~= nil,
        "phonoshape 2.0 front-insert with block_idx preserved UTF-8 and p1/2")
    check(ctx:get_property("nova_annotations") == "1:1:dim:12:管线",
        "on_annotate sees candidate added by on_filter in same pass (got: " .. tostring(ctx:get_property("nova_annotations")) .. ")")

    ctx:set_property("nova_layout_type", "")
    ctx:set_property("nova_ps_sp", "")
    ctx:set_property("nova_candidate_count", "")
    ctx:set_property("nova_alt_label_start", "")
    ctx:set_property("nova_annotations", "")
    ctx:set_property("nova_annotation_source", "")
    ctx.refresh_non_confirmed_composition = nil
end

hooks.processor.fini(env)
os.execute('rm -rf "' .. tmp_root .. '"')

print("PASS " .. passed .. " nova_hooks checks")
