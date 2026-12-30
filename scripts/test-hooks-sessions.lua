-- Run from nova-macos/: lua scripts/test-hooks-sessions.lua (Lua 5.3+).
--
-- 多个会话共用一个 Lua 状态时，nova.lookup 用的 script_translator 必须每个会话各建各的。
-- 以前它存在 nova_hooks 的模块级变量里：第一个会话销毁后，别的会话查词读到已释放的 engine，
-- Windows 上 NovaServer 崩溃（开着「双拼简拼」这类会查词的插件，切回闲置过的程序打几个键就崩）。
package.path = "nova-schema/lua/?.lua;" .. package.path

log = { error = function() end, warning = function() end }

Candidate = function(kind, a, b, text, comment)
    return { type = kind, _start = a, _end = b, text = text, comment = comment or "" }
end
Segment = function(a, b) return { _start = a, _end = b } end
Set = function(t) return t end

-- 假的 script_translator：记下是哪个会话的 engine 建的、每次查词读的是哪个 engine。
-- 真的 ScriptTranslator::Query 一上来就读 engine_->context()，engine 已销毁就是读已释放的内存。
local created, queries = {}, {}
Component = {
    Translator = function(engine)
        created[#created + 1] = engine.name
        return {
            query = function(_, code)
                queries[#queries + 1] = { engine = engine.name, dead = engine.dead == true }
                assert(not engine.dead, "lookup translator used an engine that was already destroyed")
                local _ = engine.context.input
                local sent = false
                return {
                    iter = function()
                        return function()
                            if sent then return nil end
                            sent = true
                            return { text = "词" .. engine.name, _end = #code, quality = 1 }
                        end
                    end,
                }
            end,
        }
    end,
}

local tmp_root = os.tmpname()
os.remove(tmp_root)
local function mkdir(p) assert(os.execute('mkdir -p "' .. p .. '"')) end
local function write_file(p, content)
    local f = assert(io.open(p, "wb"))
    f:write(content)
    f:close()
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

-- 两个会查词的插件：on_translate 把查到的词当候选给出来，on_filter 也查一次。
local plugin_dirs = {}
for _, id in ipairs({ "look_a", "look_b" }) do
    local dir = tmp_root .. "/" .. id .. "/"
    mkdir(dir)
    write_file(dir .. "manifest.yaml", "id: " .. id .. "\ntype: hook\n")
    write_file(dir .. "hook.lua", [[
        return {
            on_translate = function(input, seg, c)
                local out = {}
                for _, hit in ipairs(nova.lookup(input, 3)) do out[#out + 1] = hit.text end
                return out
            end,
            on_filter = function(cands, c)
                nova.lookup("wm", 3)
                return nil
            end,
        }
    ]])
    plugin_dirs[#plugin_dirs + 1] = dir
end

-- 一个会话：自己的 engine / context，processor、translator、filter 三个组件各有一个 env（和 librime-lua 一样）。
local function make_session(name, dirs, gen)
    local listeners = {}
    local ctx = {
        input = "wm",
        properties = {
            nova_hooks = table.concat(dirs or plugin_dirs, "\n"),
            nova_plugins_gen = gen or "1",
        },
        commit_notifier = {
            connect = function(_, fn)
                listeners[#listeners + 1] = fn
                return { disconnect = function() listeners = {} end }
            end,
        },
    }
    function ctx:get_property(k) return self.properties[k] end
    function ctx:set_property(k, v) self.properties[k] = v end
    function ctx:get_option(opt) return opt == "zrm" end
    function ctx:get_commit_text() return "" end
    local engine = { name = name, context = ctx }
    local s = {
        engine = engine,
        processor = { engine = engine },
        translator = { engine = engine },
        filter = { engine = engine },
    }
    hooks.processor.init(s.processor)
    hooks.translator.init(s.translator)
    hooks.filter.init(s.filter)
    return s
end

local function destroy_session(s)
    hooks.processor.fini(s.processor)
    hooks.translator.fini(s.translator)
    hooks.filter.fini(s.filter)
    s.engine.dead = true
end

local passed = 0
local function check(cond, msg)
    assert(cond, msg)
    passed = passed + 1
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

-- 跑完一次 translator（收下它给出的全部候选）。
local function translate_all(s)
    local out = {}
    yield = function(c) out[#out + 1] = c.text end
    hooks.translator.func("wm", { _start = 0, _end = 2 }, s.translator)
    return out
end

local function filter_all(s)
    yield = function() end
    hooks.filter.func(stream({ Candidate("word", 0, 2, "原词") }), s.filter)
end

-- 1. 每个会话用自己的 engine 建 translator；同一个组件只建一次。
local a = make_session("A")
check(#created == 0, "no lookup translator before any plugin looks a word up")
local out = translate_all(a)
check(#out == 2 and out[1] == "词A" and out[2] == "词A", "session A gets its own lookup results")
check(#created == 1 and created[1] == "A", "session A translator built from engine A, once per component")
filter_all(a)
filter_all(a)
check(#created == 2 and created[2] == "A", "filter component builds its own, and reuses it")

-- 2. 第一个会话销毁后，第二个会话查词不能碰到它的 engine。
destroy_session(a)
check(a.translator.nova_lookup_tr == nil and a.filter.nova_lookup_tr == nil, "fini drops the lookup translator")
local b = make_session("B")
queries = {}
out = translate_all(b)
filter_all(b)
check(#out == 2 and out[1] == "词B", "session B gets results from its own translator")
for _, q in ipairs(queries) do
    check(q.engine == "B" and not q.dead, "session B lookups read engine B only")
end
check(#queries == 4, "both plugins looked up in translate and in filter")

-- 3. 候选是惰性取的：会话 C 的 translator 给出第一个插件的候选后停住，中间会话 B 打了键，
--    再回来继续时，第二个插件的回调仍然查会话 C 自己的 translator。
local c = make_session("C")
yield = coroutine.yield
local co = coroutine.create(function()
    hooks.translator.func("wm", { _start = 0, _end = 2 }, c.translator)
end)
local ok, first = coroutine.resume(co)
check(ok and first and first.text == "词C", "session C yields the first plugin's candidate")
out = translate_all(b)
check(out[1] == "词B", "session B keeps working while C's translation is suspended")
destroy_session(b)
queries = {}
yield = coroutine.yield
local rest = {}
while coroutine.status(co) ~= "dead" do
    local ok2, cand = coroutine.resume(co)
    check(ok2, "resuming session C does not fail: " .. tostring(cand))
    if cand then rest[#rest + 1] = cand.text end
end
check(#rest == 1 and rest[1] == "词C", "second plugin's callback ran against session C after resume")
check(#queries == 1 and queries[1].engine == "C", "resumed lookup read engine C, not the destroyed B")

-- 4. 插件回调报错：这次回调指向的会话同样要放掉。报错的插件后面那个照常查自己会话的词，
--    这个会话销毁后，别的会话查词也碰不到它。
local boom_dir = tmp_root .. "/boom/"
mkdir(boom_dir)
write_file(boom_dir .. "manifest.yaml", "id: boom\ntype: hook\n")
write_file(boom_dir .. "hook.lua", [[
    return {
        on_filter = function(cands, c)
            nova.lookup("wm", 3)
            error("boom")
        end,
    }
]])
destroy_session(c)
local d = make_session("D", { boom_dir, plugin_dirs[1] }, "2")
queries = {}
filter_all(d)
check(#queries == 2 and queries[1].engine == "D" and queries[2].engine == "D",
    "a throwing callback does not stop the next plugin, both read engine D")
destroy_session(d)
local e = make_session("E", plugin_dirs, "3")
queries = {}
out = translate_all(e)
filter_all(e)
check(#out == 2 and out[1] == "词E", "session E works after a callback threw in the destroyed session D")
for _, q in ipairs(queries) do
    check(q.engine == "E" and not q.dead, "session E lookups read engine E only")
end

-- 5. 多会话共用同一份插件集：普通双拼、音形 lower、音形 explicit 各自按运行态过滤，绝不改全局禁用态。
destroy_session(e)
local ps_mix_dirs = {}
for _, id in ipairs({ "sp-jianpin", "english-complete", "mode-switch" }) do
    local d = tmp_root .. "/mix_suite/" .. id .. "/"
    mkdir(d)
    write_file(d .. "manifest.yaml", "id: " .. id .. "\ntype: hook\n")
    write_file(d .. "hook.lua", string.format([[
        return {
            on_filter = function(cands, c)
                nova.storage.set(c:get_property("nova_layout_type") .. ":" .. tostring(c:get_property("nova_layout")), "ran")
                local n = tonumber(nova.storage.get("hits") or "0") or 0
                nova.storage.set("hits", tostring(n + 1))
                return nil
            end,
        }
    ]], id))
    ps_mix_dirs[#ps_mix_dirs + 1] = d
end

local s_norm = make_session("N1", ps_mix_dirs, "ps_mix_1")
s_norm.engine.context:set_property("nova_layout", "zrm")
s_norm.engine.context:set_property("nova_layout_type", "")

local s_ps_lo = make_session("P_LO", ps_mix_dirs, "ps_mix_1")
s_ps_lo.engine.context:set_property("nova_layout", "phonoshape")
s_ps_lo.engine.context:set_property("nova_layout_type", "phonoshape")
s_ps_lo.engine.context:set_property("nova_ps_sp", "zrm")
s_ps_lo.engine.context:set_property("nova_ps_aux_mode", "lower")

local s_ps_ex = make_session("P_EX", ps_mix_dirs, "ps_mix_1")
s_ps_ex.engine.context:set_property("nova_layout", "phonoshape")
s_ps_ex.engine.context:set_property("nova_layout_type", "phonoshape")
s_ps_ex.engine.context:set_property("nova_ps_sp", "zrm")
s_ps_ex.engine.context:set_property("nova_ps_aux_mode", "explicit")

filter_all(s_ps_lo)
filter_all(s_ps_ex)
filter_all(s_norm)

local function read_hits(id)
    local f = io.open(tmp_root .. "/user_data/plugin_data/" .. id .. ".tsv", "rb")
    if not f then return 0 end
    local txt = f:read("a") or ""
    f:close()
    return tonumber(txt:match("hits\t(%d+)")) or 0
end

check(read_hits("sp-jianpin") == 1, "sp-jianpin ran only in normal shuangpin session, skipped in phonoshape sessions")
check(read_hits("english-complete") == 2, "english-complete paused in lower, allowed in explicit and normal sessions")
check(read_hits("mode-switch") == 3, "mode-switch ran in all 3 sessions")

destroy_session(s_norm)
destroy_session(s_ps_lo)
destroy_session(s_ps_ex)

-- 6. 多会话共用同一插件时，nova.candidates.page_size / current / add 按各自会话属性独立生效
local cand_dir = tmp_root .. "/cand_session/"
mkdir(cand_dir)
write_file(cand_dir .. "manifest.yaml", "id: cand_session\ntype: hook\ncapabilities: [candidate_column]\n")
write_file(cand_dir .. "hook.lua", [[
    return {
        on_filter = function(cands, c)
            local ps = nova.candidates.page_size(c)
            local cur = nova.candidates.current(c)
            nova.candidates.add(c, { "A", "B", "C", "D", "E", "F", "G", "H", "I", "J" })
            local cur2 = nova.candidates.current(c)
            nova.storage.set(c:get_property("nova_layout"), tostring(ps) .. ":" .. tostring(cur and cur.label_start or 0) .. ":" .. tostring(cur2 and #cur2.items or 0))
            return nil
        end,
    }
]])
local s_c1 = make_session("C1", { cand_dir }, "cand_sess_1")
s_c1.engine.context.input = "nihk"
s_c1.engine.context:set_property("nova_layout", "s1")
s_c1.engine.context:set_property("nova_candidate_count", "4")
s_c1.engine.context:set_property("nova_alt_label_start", "")
s_c1.engine.context:set_property("nova_tree", "0oa0\t0\t4\tnihk\t你好\31")

local s_c2 = make_session("C2", { cand_dir }, "cand_sess_1")
s_c2.engine.context.input = "nihk"
s_c2.engine.context:set_property("nova_layout", "s2")
s_c2.engine.context:set_property("nova_candidate_count", "9")
s_c2.engine.context:set_property("nova_alt_label_start", "2")
s_c2.engine.context:set_property("nova_tree", "0oa0\t0\t4\tnihk\t你好\31")

filter_all(s_c1)
filter_all(s_c2)

local cf = assert(io.open(tmp_root .. "/user_data/plugin_data/cand_session.tsv", "rb"))
local ctxt = cf:read("a") or ""
cf:close()
check(ctxt:find("s1\t4:1:4", 1, true) ~= nil, "session C1 clamped nova.candidates to page_size=4, label_start=1")
check(ctxt:find("s2\t8:2:8", 1, true) ~= nil, "session C2 clamped nova.candidates to page_size=8 when label_start=2")

destroy_session(s_c1)
destroy_session(s_c2)

os.execute('rm -rf "' .. tmp_root .. '"')
print(string.format("PASS %d nova_hooks session checks", passed))
