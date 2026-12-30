-- Run from the repo root: lua scripts/test-english.lua (Lua 5.3+).
-- Uses the real quanpin table and English dictionaries. Rime's translator is a
-- stub: this checks English routing and preservation of the upstream Chinese tree.
package.path = "nova-schema/lua/?.lua;" .. package.path
rime_api = { get_user_data_dir = function() return "nova-schema" end,
             get_shared_data_dir = function() return "nova-schema" end }
log = { error = error }
Segment = function(a, b) return { _start = a, _end = b } end
Set = function(t) return t end
Candidate = function(kind, a, b, text) return { type = kind, _start = a, _end = b, text = text } end
local function stream(candidates)
    return { iter = function() local i = 0; return function() i = i + 1; return candidates[i] end end }
end
local q = require("nova_quanpin")
q._load()
local english = require("nova_english")
local context = { options = { quanpin = true, english = true }, properties = {} }
function context:get_option(k) return self.options[k] or false end
function context:get_property(k) return self.properties[k] end
function context:set_property(k, v) self.properties[k] = v end
local seg
context.composition = { empty = function() return false end, back = function() return seg end }
local translations = { ba = "把", fhdk = "放到", vsjm = "中间", hkys = "好用", ge = "个", ve = "这", fh = "放", dk = "到", vs = "中", jm = "间", hk = "好", woys = "我用", vege = "这个", wode = "我的", lldkle = "来到了", mytmkl = "明天开",
                       xxdlma = "写代码", hfhk = "很好", yhhlzlma = "洋还在吗", yh = "洋", hlzl = "还在", ma = "吗",
                       wozlys = "我在用", wozl = "我在", ys = "用" }
local word_types = { yh = "table", hlzl = "table", ma = "table", woys = "table", vege = "table",
                     wode = "table", lldkle = "table", mytmkl = "table", xxdlma = "table", hfhk = "table",
                     wozl = "table", ys = "table" }
local alt_list = { yh = { "洋", "扬", "阳" }, ys = { "用", "拥" } }
Component = { Translator = function() return { query = function(_, code)
    if alt_list[code] then
        local cands = {}
        for _, txt in ipairs(alt_list[code]) do
            cands[#cands + 1] = { text = txt, _end = #code, type = word_types[code] or "sentence" }
        end
        return stream(cands)
    end
    return stream({ { text = translations[code] or "中文", _end = #code, type = word_types[code] or "sentence" } })
end } end }
local env = { engine = { context = context } }
english.init(env)
local n = 0
local function run(raw, expected, fuzzy, tree)
    -- 模糊音开着时：平翘舌和前后鼻音全开（内置开关的分组名，见 nova_quanpin 的 FUZZY_INITIALS）。
    local groups = fuzzy and { ["z-zh"] = true, ["c-ch"] = true, ["s-sh"] = true, ["an-ang"] = true,
        ["en-eng"] = true, ["in-ing"] = true, ["ian-iang"] = true, ["uan-uang"] = true } or nil
    local units = q._tokenize(raw, "", false, "quanpin", groups)
    local code = ""
    for _, u in ipairs(units) do code = code .. u.code end
    context.input = code
    seg = { _start = 0, _end = #code, has_tag = function(_, tag) return tag == "abc" end }
    context.properties = { nova_qp_raw = raw, nova_tree = tree or "0\n0\n" }
    local original = context.properties.nova_tree
    local candidates = {}
    yield = function(c) candidates[#candidates + 1] = c end
    english.func(stream({ Candidate("sentence", 0, #code, "保留中文树") }), env)
    assert(candidates[1].text == (expected or "保留中文树"), raw .. ": " .. candidates[1].text)
    if not expected then assert(context.properties.nova_tree == original, raw .. ": tree overwritten") end
    n = n + 1
end
for _, raw in ipairs { "fnag", "bifnagshuo", "fnagfa", "zhegefnag", "zhegefnagfa", "zhegezhognwen",
    "shagnhai", "xniagfa", "chnagjian", "gognzuo", "zhegeshagnwu", "qingwnebifnagshuo",
    "fnagzhogn", "fnagshagnzhogn", "fnagzhognshagnchnag", "fnagf", "zhegefnagf", "beij" } do run(raw) end
for _, raw in ipairs { "zuang", "suang", "zhegezuang", "zhegesuang", "zuangsuang", "zuangsuangzuang" } do run(raw, nil, true) end
for _, raw in ipairs { "python", "wifi", "because", "pyth" } do run(raw, raw) end
for raw, text in pairs { woyongpythonxiedaima = "我用python写代码", zhegeprompthenhao = "这个prompt很好",
    banovafangdaozhongjian = "把nova放到中间", zhegenovahaoyong = "这个nova好用",
    wodeiphone = "我的iphone", laidaoletokyo = "来到了tokyo", mingtiankaimeeting = "明天开meeting",
    zhegeqwerty = "这个qwerty", zhegegguf = "这个gguf", woyongvllm = "我用vllm", zhegepytorch = "这个pytorch" } do run(raw, text) end
-- #58：手动分隔的英文沿用原编码坐标，不把普通拼音分隔符当成英文。
translations.ba = "把"
run("ba'nova", "把nova")
assert(context.properties.nova_tree:match("\n0e[^\t]*\t2\t" .. #context.input .. "\t"))
assert(context.properties.nova_qp_raw == "ba'nova")
run("zhege'novahaoyong", "这个nova好用")
-- 逐键的 nova 编码占 6 个位置，整串重切只占 4 个；不能让后面的中文错位。
do
    context.input = "vegenVlvaahkys"
    seg._end = #context.input
    context.properties = { nova_qp_raw = "zhege'novahaoyong", nova_tree = "",
                           nova_qp_map = "0,0,3,3,5,6,7,7,9,9,10,10,13,13,17" }
    local function first()
        local text
        yield = function(c) text = text or c.text end
        english.func(stream({ Candidate("sentence", 0, #context.input, "原文") }), env)
        return text
    end
    assert(first() == "这个nova好用")
    assert(context.properties.nova_tree:match("\n0e[^\t]*\t4\t10\tnVlvaa\tnova"))
    assert(context.properties.nova_tree:match("\n0[^\t]*\t10\t"))
    context.properties.nova_tree, context.properties.nova_qp_map = "", ""
    assert(first() == "原文" and context.properties.nova_tree == "")
end
for _, s in ipairs { "xi'an", "wo'men", "ba'nov", "ba''nova", "ba'nova'", "ba'novaA", "wo'zzzz" } do run(s) end
for _, flags in ipairs { "1a0", "0x", "0t" } do run("ba'nova", nil, false, flags .. "\t0\t2\tba\t把") end
run("make", nil, false, "0")
run("yigen")
run("lianggen")
run("suoyin")
run("namen")
run("meeting", "meeting", false, "0\n0\n0")
run("python", nil, false, "1\tuser-chosen")
-- 日期（#40 osj：recognizer 先处理 j 时 nova_qp_raw 仍是 os，seg 同时带 abc 和 date 标签）和符号表（osx）不被英文抢首位。
do
    context.input = "osj"
    seg = { _start = 0, _end = 3, has_tag = function(_, tag) return tag == "abc" or tag == "date" end }
    context.properties = { nova_qp_raw = "os", nova_tree = "" }
    local candidates = {}
    yield = function(c) candidates[#candidates + 1] = c end
    english.func(stream({ Candidate("date", 0, 3, "12:34") }), env)
    assert(candidates[1].text == "12:34", "osj date: " .. candidates[1].text)
    assert(context.properties.nova_tree == "", "osj date: tree overwritten")
    n = n + 1
end
do
    context.input = "osx"
    seg = { _start = 0, _end = 3, has_tag = function(_, tag) return tag == "abc" end }
    context.properties = { nova_qp_raw = "osx", nova_tree = "" }
    local candidates = {}
    yield = function(c) candidates[#candidates + 1] = c end
    english.func(stream({ Candidate("nova_phrase", 0, 3, "±") }), env)
    assert(candidates[1].text == "±", "osx symbol: " .. candidates[1].text)
    assert(context.properties.nova_tree == "", "osx symbol: tree overwritten")
    n = n + 1
end
context.options.english = false
run("ba'nova")
run("python")
context.options.english = true

-- 回归测试（nova-windows#27）：中英混输必须保留多词块树，不可压成单一整块，
-- 句首/句中/句末出现英文时中文段仍可聚焦、切分与改字。
local function parse_lines(tree)
    local out = {}
    for line in (tree or ""):gmatch("[^\n]+") do
        local f = {}
        for v in line:gmatch("[^\t]+") do f[#f + 1] = v end
        out[#out + 1] = { flags = f[1], from = tonumber(f[2]), to = tonumber(f[3]),
                          text = (f[5] or ""):match("^([^\31]*)"), raw = line, fields = f }
    end
    return out
end

-- 1. 句首英文：theyanghaizaima -> the | 洋 | 还在 | 吗，聚焦「洋」时能展开「扬」「阳」备选
do
    local raw = "theyanghaizaima"
    local units = q._tokenize(raw, "", false, "quanpin")
    local code = ""
    for _, u in ipairs(units) do code = code .. u.code end
    context.input = code
    seg = { _start = 0, _end = #code, has_tag = function(_, tag) return tag == "abc" end }
    -- 聚焦在「洋」（偏移 4..6，光标在 6）
    context.properties = { nova_qp_raw = raw, nova_tree = "0a0\t0\t" .. #code .. "\t" .. code .. "\t保留中文树\31",
                           nova_cursor = "6" }
    local candidates = {}
    yield = function(c) candidates[#candidates + 1] = c end
    english.func(stream({ Candidate("sentence", 0, #code, "保留中文树") }), env)
    assert(candidates[1].text == "the洋还在吗", "theyanghaizaima top: " .. candidates[1].text)
    local blks = parse_lines(context.properties.nova_tree)
    assert(#blks >= 3, "theyanghaizaima should be multi-block, got " .. #blks)
    assert(blks[1].text == "the" and blks[1].flags:find("e", 1, true), "block 1 should be English 'the'")
    assert(blks[2].text == "洋" and blks[2].flags:find("f", 1, true), "block 2 should be focused '洋'")
    assert((context.properties.nova_focus_alts or ""):find("扬", 1, true), "focused '洋' should offer '扬'")
    n = n + 1
end

-- 2. 句末英文：wozaiyonggithub -> 复用上游中文词块「我在」「用」+ 末尾独立英文块「github」
do
    local raw = "wozaiyonggithub"
    local units = q._tokenize(raw, "", false, "quanpin")
    local code = ""
    for _, u in ipairs(units) do code = code .. u.code end
    context.input = code
    seg = { _start = 0, _end = #code, has_tag = function(_, tag) return tag == "abc" end }
    local upstream = table.concat({
        "0a0\t0\t4\twozl\t我在\31",
        "0a0\t4\t6\tys\t用\31",
        "0a0\t6\t" .. #code .. "\t" .. code:sub(7) .. "\t乱码\31",
    }, "\n")
    context.properties = { nova_qp_raw = raw, nova_tree = upstream }
    local candidates = {}
    yield = function(c) candidates[#candidates + 1] = c end
    english.func(stream({ Candidate("sentence", 0, #code, "我在用乱码") }), env)
    assert(candidates[1].text == "我在用github", "wozaiyonggithub top: " .. candidates[1].text)
    local blks = parse_lines(context.properties.nova_tree)
    assert(#blks == 3, "wozaiyonggithub should have 3 blocks, got " .. #blks)
    assert(blks[1].text == "我在" and blks[2].text == "用" and blks[3].text == "github",
           "unexpected blocks: " .. blks[1].text .. "|" .. blks[2].text .. "|" .. blks[3].text)
    assert(blks[3].flags:find("e", 1, true), "trailing github should carry 'e' flag")
    n = n + 1
end

-- 3. 句中英文：woyongpythonxiedaima -> 我用 | python | 写代码
do
    local raw = "woyongpythonxiedaima"
    local units = q._tokenize(raw, "", false, "quanpin")
    local code = ""
    for _, u in ipairs(units) do code = code .. u.code end
    context.input = code
    seg = { _start = 0, _end = #code, has_tag = function(_, tag) return tag == "abc" end }
    context.properties = { nova_qp_raw = raw, nova_tree = "0\n0\n" }
    local candidates = {}
    yield = function(c) candidates[#candidates + 1] = c end
    english.func(stream({ Candidate("sentence", 0, #code, "保留中文树") }), env)
    assert(candidates[1].text == "我用python写代码", "woyongpythonxiedaima top: " .. candidates[1].text)
    local blks = parse_lines(context.properties.nova_tree)
    assert(#blks == 3 and blks[1].text == "我用" and blks[2].text == "python" and blks[3].text == "写代码",
           "woyongpythonxiedaima should have 3 blocks")
    n = n + 1
end

-- 双拼（小鹤 flypy / 自然码 zrm）中英混输回归：
--   1. 非法双拼的英文词（奇数长度或含非法音节对，如 python/hello/docker/github/ok/go）直接置顶进树；
--   2. 合法双拼的英文词（如 make/time/data）中文照旧首选，英文经 nova_tree_alts 挂树备选（不藏 PageDown）；
--   3. sp-mixed 末尾单键简拼（nova_qp_tail == ctx.input）时不抢首位，改为挂树备选。
do
    local orig_shared = rime_api.get_shared_data_dir
    rime_api.get_shared_data_dir = function() return "." end
    local function run_sp(layout, raw, zrm_code, tree, extra_props)
        context.options = { english = true, [layout] = true }
        context.input = zrm_code
        seg = { _start = 0, _end = #zrm_code, has_tag = function(_, tag) return tag == "abc" end }
        local props = {
            nova_qp_raw = (layout == "zrm" and "" or raw),
            nova_tree = tree,
            nova_layout = layout,
            nova_layout_dir = "plugins/" .. layout .. "/",
        }
        for k, v in pairs(extra_props or {}) do props[k] = v end
        context.properties = props
        local candidates = {}
        yield = function(c) candidates[#candidates + 1] = c end
        english.func(stream({ Candidate("sentence", 0, #zrm_code, "中文首选") }), env)
        n = n + 1
        return candidates, context.properties.nova_tree
    end

    -- 小鹤双拼：python / hello / docker / github / ok / api / css / html 均非完整合法小鹤双拼 -> 英文直接置顶
    for _, w in ipairs({ "python", "hello", "docker", "github", "ok", "api", "css", "html" }) do
        local cands, new_tree = run_sp("flypy", w, w, "0a0\t0\t" .. #w .. "\t" .. w .. "\t中文首选\31")
        assert(cands[1].text == w, "flypy illegal-sp should promote " .. w .. ", got " .. cands[1].text)
        assert(cands[2] and cands[2].text == "中文首选", "flypy promoted " .. w .. " keeps Chinese as #2")
        assert(new_tree:find("^0ea0\t0\t" .. #w .. "\t", 1) ~= nil, "flypy promoted " .. w .. " writes english_tree")
    end

    -- 小鹤双拼：make（ma+ke）、go（guo）均是合法小鹤双拼 -> 中文保持首选，英文挂进树备选且立即可见
    do
        local cands, new_tree = run_sp("flypy", "make", "make", "0a0\t0\t4\tmake\t马克\31")
        assert(cands[1].text == "中文首选", "flypy legal-sp make keeps Chinese #1")
        assert(cands[2] and cands[2].text == "make", "flypy legal-sp make is #2 in menu")
        assert(new_tree:find("0oa0\t0\t4\tmake\t马克\31\tmake\31\0314\0310", 1, true) ~= nil,
               "flypy legal-sp make mounted in tree overview: " .. tostring(new_tree))
        local cands_go, tree_go = run_sp("flypy", "go", "go", "0a0\t0\t2\tgo\t过\31")
        assert(cands_go[1].text == "中文首选", "flypy legal-sp go (guo) keeps Chinese #1")
        assert(tree_go:find("0oa0\t0\t2\tgo\t过\31\tgo\31\0312\0310", 1, true) ~= nil,
               "flypy legal-sp go mounted in tree overview")
    end

    -- 句中英文：小鹤 woysgithub、vegeapihfhc（api 后面错开一位）；打错键撞上生僻三字母词（dee）不当英文。
    do
        local cands, tree = run_sp("flypy", "woysgithub", "woysgithuc", "0a0\t0\t4\twoys\t我用\31\n0tua0\t4\t10\tgithuc\tgithub\31")
        assert(cands[1].text == "我用github", "flypy woysgithub: " .. cands[1].text)
        assert(tree:find("0ea0\t4\t10\t", 1, true), "github is an english block: " .. tree)
        cands = run_sp("flypy", "vegeapihfhc", "vegeapihfhy", "0a0\t0\t4\tvege\t这个\31\n0tua0\t4\t11\tapihfhy\tapihfhc\31")
        assert(cands[1].text == "这个api很好", "flypy vegeapihfhc: " .. cands[1].text)
        cands = run_sp("flypy", "vegedeehk", "vegedeehk", "0a0\t0\t9\tvegedeehk\t中文首选\31")
        assert(cands[1].text == "中文首选", "flypy dee is not english")
        -- 末尾只打了一半的英文词：满 5 个字母、上游判成打错键时成英文块，改错键的备选（自带编码）留着。
        local typo = "\n0toua0\t4\t%d\t%s\t%s\31\t用葡糖\31\31%d\0314\31woysputho"
        local function half(raw) return "0a0\t0\t4\twoys\t我用\31" .. typo:format(#raw, raw:sub(5), raw:sub(5), #raw) end
        cands, tree = run_sp("flypy", "woyspytho", "woyspytho", half("woyspytho"))
        assert(cands[1].text == "我用pytho" and cands[2].text == "中文首选", "flypy woyspytho: " .. cands[1].text)
        assert(tree:find("\n0eoa0\t4\t9\tpytho\tpytho\31\t用葡糖\31\0319\0314\31woysputho", 1, true), "pending block: " .. tree)
        for _, raw in ipairs({ "woyspyth", "woyspythq" }) do  -- 不满 5 个字母、不是词头：照旧让给改错键
            cands, tree = run_sp("flypy", raw, raw, half(raw))
            assert(cands[1].text == "中文首选" and tree == half(raw), raw .. " stays a typo")
        end
        cands = run_sp("zrm", "yihousi", "yihousi", "0a0\t0\t4\tyiho\t疑惑\31\n0tua0\t4\t7\tusi\tusi\31")
        assert(cands[1].text == "中文首选", "pending english must not cut a Chinese word")
        run_sp("flypy", "woyspytho", "woyspytho", half("woyspytho"))
        assert(context.properties.nova_tree_base == half("woyspytho") and context.properties.nova_tree_base_for == "woyspytho",
               "next key goes on from the upstream tree")
        cands = run_sp("flypy", "woyspytho", "woyspytho", "0a0\t0\t9\twoyspytho\t中文首选\31")  -- 简拼混输解得通：不动
        assert(cands[1].text == "中文首选", "no typo block, no pending english")
        -- 切得通的双拼首选不动，英文写法第 2：这个 | 拿土 | 热。
        cands = run_sp("flypy", "vegenature", "vegenature",
            "0a0\t0\t4\tvege\t这个\31\n0a0\t4\t8\tnatu\t拿土\31\n0a0\t8\t10\tre\t热\31")
        assert(cands[1].text == "中文首选" and cands[2].text == "这个nature", "flypy vegenature #2: " .. tostring(cands[2] and cands[2].text))
        -- 只占一块、4 个字母的多半是真中文（错的）：不给。
        cands = run_sp("flypy", "vegecode", "vegecode", "0a0\t0\t4\tvege\t这个\31\n0a0\t4\t8\tcode\t错的\31")
        assert(not cands[2], "flypy vegecode has no #2")
    end

    -- 小鹤双拼多块树已有 o 块（第 2 块）：英文挂到已有 o 块，保持单列
    do
        local tree = "0a0\t0\t2\tma\t吗\31\n0oa0\t2\t4\tke\t可\31\t克\31\0314"
        local cands, new_tree = run_sp("flypy", "make", "make", tree)
        assert(cands[1].text == "中文首选", "flypy multi-block make keeps Chinese #1")
        local l1, l2 = new_tree:match("^([^\n]+)\n([^\n]+)$")
        assert(l1 == "0a0\t0\t2\tma\t吗\31", "block 1 untouched")
        assert(l2:find("make\31\0314\0310", 1, true) ~= nil, "make mounted on existing o block 2")
    end

    -- sp-mixed 末尾单键简拼（nova_qp_tail == ctx.input）：不抢首位，改为挂树备选
    do
        local cands, new_tree = run_sp("flypy", "buy", "buyV", "0a0\t0\t4\tbuyV\t不要\31", { nova_qp_tail = "buyV" })
        assert(cands[1].text == "中文首选", "sp-mixed tail buy must not hijack #1")
        assert(new_tree:find("buy\31\0314\0310", 1, true) ~= nil, "sp-mixed tail buy still visible in tree alts")
    end

    -- 自然码双拼同样生效：python 置顶，make 挂树备选
    do
        local cands1 = run_sp("zrm", "python", "python", "0a0\t0\t6\tpython\t中文首选\31")
        assert(cands1[1].text == "python", "zrm illegal-sp python promoted")
        local cands2, new_tree2 = run_sp("zrm", "make", "make", "0a0\t0\t4\tmake\t马克\31")
        assert(cands2[1].text == "中文首选", "zrm legal-sp make keeps Chinese #1")
        assert(new_tree2:find("make\31\0314\0310", 1, true) ~= nil, "zrm legal-sp make mounted in tree")
    end
end

-- 句末只是英文词头（hoo ← hood）、又能纠成常用音节（hao）：中文第 1，带英文的写法第 2，前面的字和首选一样；
-- 整个英文词、单独打的词头、不能纠的词头照旧。
do
    context.options = { quanpin = true, english = true }
    local function menu(raw, top, tree)
        local units, code = q._tokenize(raw, "", false, "quanpin"), ""
        for _, u in ipairs(units) do code = code .. u.code end
        context.input = code
        seg = { _start = 0, _end = #code, has_tag = function(_, tag) return tag == "abc" end }
        context.properties = { nova_qp_raw = raw, nova_tree = tree(#code, code) }
        local out = {}
        yield = function(c) out[#out + 1] = c.text end
        -- 和 Rime 一样，第二次 iter() 接着往下走，不从头再来。
        local next_cand = stream({ Candidate("sentence", 0, #code, top), Candidate("sentence", 0, #code, "别的") }):iter()
        english.func({ iter = function() return next_cand end }, env)
        n = n + 1
        return out, context.properties.nova_tree
    end
    local function one(top) return function(len, code) return table.concat({ "0oa0", "0", tostring(len), code, top .. "\31" }, "\t") end end
    for raw, tail in pairs({ henhoo = "hoo", henhoa = "hoa" }) do
        local out, tree = menu(raw, "狠好", one("狠好"))
        assert(out[1] == "狠好" and out[2] == "狠" .. tail and out[3] == "别的", raw .. ": " .. table.concat(out, "|"))
        assert(tree:find("狠好\31\t狠" .. tail, 1, true), raw .. ": " .. tree)
    end
    for raw, want in pairs({ henhook = "hook", henhood = "hood" }) do
        local out = menu(raw, "中文", one("中文"))
        assert(out[1]:sub(-#want) == want, raw .. ": " .. out[1])
    end
end

-- 智能音形 M1 中英混输专项回归：
--   1. 显式模式（双拼 & 全拼 explicit）句中「辅助码 + 英文」并存（大写、`、;、[、后置 /、前置 /、'）；
--   2. 混输树内 Tab 聚焦与 nova_ps_pins 锁定中文块，保住 0ea0 英文块与列对齐，且清 nova_ps_pick 不污染中文学习表；
--   3. lower 模式暂停纯小写英文，而首字母大写/URL/iOS 等非纯小写直出不受阻。
do
    local saved_ps_mod = package.loaded["nova_ps_decode"]
    local saved_shared = rime_api.get_shared_data_dir
    local saved_user = rime_api.get_user_data_dir

    -- 读取真实小鹤双拼表与全拼表构建轻量确定性 nova_ps_decode 桩（CI 无 phonoshape.idx 时也能完整验证）。
    local flypy_map = {}
    local ff = assert(io.open("plugins/flypy/keys.tsv", "r"))
    for line in ff:lines() do
        local pair, py = line:match("^([a-z;][a-z;])\t([a-z]+)")
        if pair then flypy_map[pair] = py end
    end
    ff:close()
    local qp_tbl = q._load()
    local aux_chars = {
        wo = { { "我", "pd" }, { "握", "fd" }, { "卧", "xb" } },
        ys = { { "用", "kf" }, { "拥", "fu" }, { "永", "ds" } },
        ni = { { "你", "re" }, { "拟", "fr" }, { "泥", "dn" } },
        hc = { { "好", "nz" }, { "号", "kz" }, { "豪", "wk" } },
        hk = { { "好", "nz" }, { "号", "kz" }, { "豪", "wk" } },
        hf = { { "很", "rg" }, { "恨", "ug" } },
        ve = { { "这", "wz" }, { "着", "yz" } },
        ge = { { "个", "rs" }, { "各", "wk" } },
        ba = { { "把", "fb" }, { "吧", "kb" } },
        ma = { { "码", "sm" }, { "马", "ma" }, { "吗", "km" } },
        ke = { { "可", "dk" }, { "克", "sk" } },
        xx = { { "写", "mx" }, { "谢", "yx" } },
        dl = { { "代", "rd" }, { "带", "jd" } },
        xd = { { "想", "xm" } },
        uo = { { "说", "ys" } },
        vs = { { "中", "ls" } },
        go = { { "国", "ky" }, { "过", "zc" } },
        so = { { "所", "pj" } },
        zo = { { "做", "rg" } },
        wz = { { "为", "dw" } },
    }
    local mock_shorthand_o = {
        ["do"] = "duo", ["to"] = "tuo", ["no"] = "nuo", ["go"] = "guo",
        ["ko"] = "kuo", ["ho"] = "huo", ["zo"] = "zuo", ["co"] = "cuo",
        ["so"] = "suo", ["zho"] = "zhuo", ["cho"] = "chuo", ["sho"] = "shuo",
        ["ro"] = "ruo",
    }
    local function mock_decode()
        local M = {}
        function M.layout(c)
            local sp = c:get_property("nova_ps_sp") or ""
            if sp == "" then return nil end
            local is_qp = sp == "quanpin"
            local raw_mode = c:get_property("nova_ps_aux_mode") or ""
            local mode = (is_qp or raw_mode == "explicit") and "explicit" or "lower"
            local raw_lead = c:get_property("nova_ps_lead") or ""
            local lead = (mode == "explicit" and (raw_lead == ";" or raw_lead == "[" or raw_lead == "/")) and raw_lead or ""
            return {
                name = sp .. ":zrm", sp_id = sp, aux_id = "aux-zrm", is_quanpin = is_qp,
                sp = not is_qp and flypy_map or nil, qp = qp_tbl,
                codes = qp_tbl.code, mode = mode, lead = lead,
                postfix_slash = not (mode == "explicit" and lead == "/"),
                fuzzy = (c:get_property("nova_fuzzy") or "") ~= "" and { ["z-zh"] = true } or nil,
            }
        end
        function M.sp_pair_to_zrm(c, raw)
            local lay = M.layout(c)
            if not lay or lay.is_quanpin or not raw or #raw == 0 or #raw % 2 ~= 0 then return nil end
            local out = {}
            for i = 1, #raw, 2 do
                local py = lay.sp[raw:sub(i, i + 1)]
                local z = py and lay.codes[py]
                if not z then return nil end
                out[#out + 1] = z
            end
            return table.concat(out)
        end
        local function match_cands(z, aux, pin)
            local list = aux_chars[z] or { { "字", "aa" } }
            local out = {}
            for _, item in ipairs(list) do
                if (not pin or pin == item[1]) and (aux == "" or item[2]:sub(1, #aux) == aux) then
                    out[#out + 1] = item[1]
                end
            end
            return out
        end
        function M.decode(lay, raw, pins)
            pins = pins or {}
            local pos, blocks, texts = 0, {}, {}
            while pos < #raw do
                local py_len, z
                if lay.is_quanpin then
                    for l = math.min(6, #raw - pos), 1, -1 do
                        local ch = raw:sub(pos + 1, pos + l)
                        local canon = mock_shorthand_o[ch] or ch
                        if ch:match("^[a-z]+$") and lay.qp.code[canon] then
                            py_len, z = l, lay.qp.code[canon]; break
                        end
                    end
                else
                    local pair = raw:sub(pos + 1, pos + 2)
                    local py = #pair == 2 and lay.sp[pair]
                    if py and lay.codes[py] then py_len, z = 2, lay.codes[py] end
                end
                if not z then break end
                local rest = raw:sub(pos + py_len + 1)
                local first_ch = rest:sub(1, 1)
                local tick = first_ch == "`" or (lay.lead ~= "" and first_ch == lay.lead)
                if tick then rest = rest:sub(2) end
                local upper = not tick and rest:match("^%u") ~= nil
                local aux_len = #(rest:match(upper and "^%u%u?" or "^%l%l?") or "")
                if not upper and not tick and aux_len > 0 then
                    local after_aux = rest:sub(aux_len + 1, aux_len + 1)
                    if not (lay.postfix_slash and after_aux == "/") then aux_len = 0 end
                end
                local aux = rest:sub(1, aux_len):lower()
                local at = pos + py_len + aux_len + (tick and 1 or 0)
                local mark = raw:sub(at + 1, at + 1)
                local is_slash = lay.postfix_slash and mark == "/" and aux_len > 0
                local stop = at + ((mark == "'" or is_slash) and 1 or 0)
                local pin = pins[pos] and pins[pos].to == stop and pins[pos].text or nil
                local cands = match_cands(z, aux, pin)
                if #cands == 0 then break end
                local ch_entries = {}
                for idx, ch in ipairs(cands) do ch_entries[idx] = { ch, 1000 - idx } end
                blocks[#blocks + 1] = {
                    edge = { from = pos, to = stop, py_len = py_len, z = z, aux = aux,
                             force = (upper or tick or is_slash), pin = pin, chars = ch_entries },
                    text = cands[1],
                }
                texts[#texts + 1] = cands[1]
                pos = stop
            end
            local tail = raw:sub(pos + 1)
            local path = { text = table.concat(texts) .. tail, blocks = blocks, tail = tail, score = 0 }
            return { path }, pos
        end
        function M.segment_words(path)
            local out = {}
            for i, b in ipairs(path.blocks or {}) do
                out[#out + 1] = {
                    first = i, last = i, from = b.edge.from, to = b.edge.to,
                    text = b.text, z = b.edge.z, pinned = b.edge.pin ~= nil,
                }
            end
            return out
        end
        function M.word_alts(lay, blocks, first, last, exclude, limit)
            local out, seen = {}, {}
            if type(exclude) == "table" then for k in pairs(exclude) do seen[k] = true end
            elseif exclude then seen[exclude] = true end
            if first == last then
                for _, item in ipairs(blocks[first].edge.chars or {}) do
                    if not seen[item[1]] and #out < (limit or 8) then
                        seen[item[1]] = true; out[#out + 1] = item[1]
                    end
                end
            end
            return out
        end
        return M
    end

    package.loaded["nova_ps_decode"] = mock_decode()
    local function run_ps(sp, mode, lead, raw, tree, extra_props, extra_opts)
        context.options = { english = true }
        for k, v in pairs(extra_opts or {}) do context.options[k] = v end
        context.input = raw
        seg = { _start = 0, _end = #raw, has_tag = function(_, tag) return tag == "nova_ps" end }
        local props = {
            nova_layout_type = "phonoshape",
            nova_ps_sp = sp,
            nova_ps_aux = "aux-zrm",
            nova_ps_aux_mode = mode,
            nova_ps_lead = lead or "",
            nova_tree = tree or ("0a0\t0\t" .. #raw .. "\t" .. raw .. "\t音形中文\31"),
            nova_ps_pick = "1",
        }
        for k, v in pairs(extra_props or {}) do props[k] = v end
        context.properties = props
        local candidates = {}
        yield = function(c) candidates[#candidates + 1] = c end
        english.func(stream({ Candidate("nova_ps", 0, #raw, "音形中文") }), env)
        n = n + 1
        return candidates, context.properties.nova_tree, context.properties
    end

    -- 1. 双拼 explicit：大写、`、;、[、后置 /、前置 / + 英文并存（含句中与句首英文、pending 英文前缀）
    for _, case in ipairs({
        { raw = "woPDysgithub", lead = "", want = "我用GitHub", en_from = 6, en_to = 12, col4_1 = "woPD " },
        { raw = "wo`pdysgithub", lead = "", want = "我用GitHub", en_from = 7, en_to = 13, col4_1 = "wo`pd " },
        { raw = "wo;pdysgithub", lead = ";", want = "我用GitHub", en_from = 7, en_to = 13, col4_1 = "wo;pd " },
        { raw = "wo[pdysgithub", lead = "[", want = "我用GitHub", en_from = 7, en_to = 13, col4_1 = "wo[pd " },
        { raw = "wopd/ysgithub", lead = "", want = "我用GitHub", en_from = 7, en_to = 13, col4_1 = "wopd/ " },
        { raw = "wo/pdysgithub", lead = "/", want = "我用GitHub", en_from = 7, en_to = 13, col4_1 = "wo/pd " },
    }) do
        local cands, t, props = run_ps("flypy", "explicit", case.lead, case.raw)
        assert(cands[1].text == case.want, case.raw .. " -> " .. tostring(cands[1].text))
        assert(props.nova_ps_pick == "", case.raw .. " must clear nova_ps_pick")
        local blks = parse_lines(t)
        assert(#blks == 3, case.raw .. " expected 3 blocks, got " .. #blks)
        assert(blks[1].fields[4] == case.col4_1, case.raw .. " col4: '" .. tostring(blks[1].fields[4]) .. "'")
        assert(blks[3].flags == "0ea0" and blks[3].from == case.en_from and blks[3].to == case.en_to and blks[3].text == "GitHub",
               case.raw .. " missing 0ea0 GitHub: " .. tostring(t))
    end

    -- 句中英文 + 前后中文均有辅助码
    do
        local cands, t = run_ps("flypy", "explicit", "", "woPDysgithubhfRG")
        assert(cands[1].text == "我用GitHub很", "mid-en woPDysgithubhfRG: " .. cands[1].text)
        local blks = parse_lines(t)
        assert(#blks == 4 and blks[3].flags == "0ea0" and blks[3].text == "GitHub" and blks[4].text == "很")
    end

    -- 句首英文 + 后续中文带辅助码
    do
        local cands, t = run_ps("flypy", "explicit", "", "githubwoPDys")
        assert(cands[1].text == "GitHub我用", "lead-en githubwoPDys: " .. cands[1].text)
        local blks = parse_lines(t)
        assert(#blks == 3 and blks[1].flags == "0ea0" and blks[1].text == "GitHub" and blks[2].text == "我")
    end

    -- 末尾 5 字母英文前缀防闪烁（上游含 0ta0）
    do
        local up = "0a0\t0\t4\twoPD \t我\31\n0a0\t4\t6\tys\t用\31\n0ta0\t6\t11\tpytho\tpytho\31"
        local cands, t = run_ps("flypy", "explicit", "", "woPDyspytho", up)
        assert(cands[1].text == "我用pytho", "pending woPDyspytho: " .. cands[1].text)
        assert(t:find("0ea0\t6\t11\tpytho\tpytho\31", 1, true), "pending pytho should be 0ea0: " .. t)
    end

    -- 纯中文辅助码（含形似英文的辅助码 OK/IT/`ok/;ok/ok/）与合法双拼不误触发
    for _, pure_cn in ipairs({ "woPDys", "woIT", "wo`ok", "wo;ok", "wook/" }) do
        local lead = pure_cn:find(";", 1, true) and ";" or ""
        local up = "0a0\t0\t" .. #pure_cn .. "\t" .. pure_cn .. "\t音形中文\31"
        local cands, t = run_ps("flypy", "explicit", lead, pure_cn, up)
        assert(cands[1].text == "音形中文" and t == up, pure_cn .. " must stay Chinese")
    end
    do
        local cands, t = run_ps("flypy", "explicit", "", "make", "0a0\t0\t4\tmake\t马克\31")
        assert(cands[1].text == "音形中文" and cands[2].text == "make", "flypy ps make keeps Chinese #1")
        assert(t:find("0oa0\t0\t4\tmake\t马克\31\tmake\31\0314\0310", 1, true), "make mounted in overview")
        local cands_py, t_py = run_ps("flypy", "explicit", "", "python", "0a0\t0\t6\tpython\t音形中文\31")
        assert(cands_py[1].text == "python" and t_py:find("^0ea0\t0\t6\tpython\tpython\31"), "flypy ps python promoted")
    end

    -- 2. 全拼智能音形（nova_ps_sp = "quanpin"）辅助码 + 英文、隔音符与半截音节边界
    for _, case in ipairs({
        { raw = "ni`rehaopython", lead = "", want = "你好python", en_from = 8, en_to = 14 },
        { raw = "niREhaopython", lead = "", want = "你好python", en_from = 7, en_to = 13 },
        { raw = "ni;rehaopython", lead = ";", want = "你好python", en_from = 8, en_to = 14 },
        { raw = "nire/haopython", lead = "", want = "你好python", en_from = 8, en_to = 14 },
        { raw = "woyongpython", lead = "", want = "我用python", en_from = 6, en_to = 12 },
        { raw = "ni`rehaopythonxiedaima", lead = "", want = "你好python写代码", en_from = 8, en_to = 14 },
        { raw = "ba'nova", lead = "", want = "把nova", en_from = 3, en_to = 7 },
        { raw = "zhegegithub", lead = "", want = "这个GitHub", en_from = 5, en_to = 11 },
    }) do
        local cands, t = run_ps("quanpin", "explicit", case.lead, case.raw)
        assert(cands[1].text == case.want, "qp ps " .. case.raw .. " -> " .. tostring(cands[1].text))
        local blks = parse_lines(t)
        local found_en = false
        for _, b in ipairs(blks) do
            if b.flags == "0ea0" and b.from == case.en_from and b.to == case.en_to then found_en = true end
        end
        assert(found_en, "qp ps " .. case.raw .. " missing 0ea0 block: " .. t)
    end
    for _, non_en in ipairs({ "nihaosh", "niREhao", "woxiangqubj", "ba'nov", "niREhenhoo" }) do
        local up = "0a0\t0\t" .. #non_en .. "\t" .. non_en .. "\t音形中文\31"
        local cands, t = run_ps("quanpin", "explicit", "", non_en, up)
        assert(cands[1].text == "音形中文" and t == up, "qp ps " .. non_en .. " must stay Chinese")
    end
    -- 全拼简拼整句覆盖整串（如 wmjtzmq -> 我们今天怎么去）时，即使 english=true 也不得用非词表原串抢首选；
    -- 同时未解出中文的英文词/前缀（python/github/pyth）仍正常出英文。
    do
        local jp_tree = "0a0\t0\t4\tw m j t\t我们今天\31\n0a0\t4\t7\tz m q\t怎么去\31"
        context.options = { english = true }
        context.input = "wmjtzmq"
        seg = { _start = 0, _end = 7, has_tag = function(_, tag) return tag == "nova_ps" end }
        context.properties = {
            nova_layout_type = "phonoshape", nova_ps_sp = "quanpin", nova_ps_aux_mode = "explicit",
            nova_tree = jp_tree, nova_ps_pick = "1",
        }
        local cands = {}
        yield = function(c) cands[#cands + 1] = c end
        english.func(stream({ Candidate("nova_ps", 0, 7, "我们今天怎么去") }), env)
        assert(cands[1].text == "我们今天怎么去", "qp ps wmjtzmq must keep Chinese #1, got " .. tostring(cands[1].text))
        assert(context.properties.nova_tree == jp_tree, "qp ps wmjtzmq must preserve jianpin tree")
        n = n + 1

        for _, item in ipairs({ { "python", "python" }, { "github", "GitHub" }, { "pyth", "pyth" } }) do
            local en_word, want_en = item[1], item[2]
            local up = "0ta0\t0\t" .. #en_word .. "\t" .. en_word .. "\t" .. en_word .. "\31"
            local c_en, t_en = run_ps("quanpin", "explicit", "", en_word, up)
            assert(c_en[1].text == want_en and t_en:find("^0ea0\t0\t" .. #en_word .. "\t"),
                   "qp ps " .. en_word .. " must promote to English " .. want_en .. ", got " .. tostring(c_en[1].text))
        end
    end

    -- M1.5 全拼 13 组省介音简化 + 独立 go + 纠错词句与混输边界回归
    do
        -- 1. 13 组省介音（词句中含 woxiangsho/zhonggo/soyi/zotian/gowei/golaile 及单独 so/sho/zo/do/to/no/ho/co/ro/ko/zho/cho）保中文首选
        for _, cn_raw in ipairs({
            "woxiangsho", "zhonggo", "soyi", "zotian", "gowei", "golaile", "zhegesho", "zhegego",
            "doyi", "toyi", "noyi", "goyi", "koyi", "hoyi", "zoyi", "coyi", "zhoyi", "choyi", "shoyi", "royi",
            "so", "do", "to", "no", "ho", "zo", "co", "sho", "ro", "ko", "zho", "cho",
            "niRExiangsho", "niREzhonggo", "woPDgowei", "woPDsho", "woPDsoyi",
        }) do
            local up = "0a0\t0\t" .. #cn_raw .. "\t" .. cn_raw .. "\t音形中文\31"
            local cands, t = run_ps("quanpin", "explicit", "", cn_raw, up)
            assert(cands[1].text == "音形中文" and t == up, "m1.5 qp ps " .. cn_raw .. " must keep Chinese #1, got " .. tostring(cands[1].text))
        end

        -- 2. 独立 go：english=true 保英文首选、中文留备选；english=false 保中文首选；pin 中文时让位
        do
            local up = "0a0\t0\t2\tgo\t过\31"
            context.options = { english = true }
            context.input = "go"
            seg = { _start = 0, _end = 2, has_tag = function(_, tag) return tag == "nova_ps" end }
            context.properties = {
                nova_layout_type = "phonoshape", nova_ps_sp = "quanpin", nova_ps_aux_mode = "explicit",
                nova_tree = up, nova_ps_pick = "1",
            }
            local cands = {}
            yield = function(c) cands[#cands + 1] = c end
            english.func(stream({ Candidate("nova_ps", 0, 2, "过") }), env)
            assert(cands[1].text == "go" and cands[2] and cands[2].text == "过",
                   "m1.5 standalone go (en=on) must keep go #1 and Chinese #2")
            assert(context.properties.nova_tree == "0ea0\t0\t2\tgo\tgo\31\t过\31\0312\0310",
                   "m1.5 standalone go tree: " .. tostring(context.properties.nova_tree))
            n = n + 1

            local c_off, t_off = run_ps("quanpin", "explicit", "", "go", up, nil, { english = false })
            assert(c_off[1].text == "音形中文" and t_off == up, "m1.5 standalone go (en=off) must keep Chinese")

            local c_pin = run_ps("quanpin", "explicit", "", "go", up, { nova_ps_pins = "0:2:国" })
            assert(c_pin[1].text == "音形中文", "m1.5 standalone go pinned to Chinese must yield")
        end

        -- 3. 省介音 + 英文词/前缀混输，以及常见英文词不被省介音误吞
        for _, case in ipairs({
            { raw = "woxiangshogithub", want = "我想说GitHub", en_from = 10, en_to = 16 },
            { raw = "zhonggogithub", want = "中国GitHub", en_from = 7, en_to = 13 },
            { raw = "niRExiangshogithub", want = "你想说GitHub", en_from = 12, en_to = 18 },
        }) do
            local cands, t = run_ps("quanpin", "explicit", "", case.raw)
            assert(cands[1].text == case.want, "m1.5 mixed " .. case.raw .. " -> " .. tostring(cands[1].text))
            local blks = parse_lines(t)
            local last = blks[#blks]
            assert(last and last.flags == "0ea0" and last.from == case.en_from and last.to == case.en_to and last.text == "GitHub",
                   "m1.5 mixed " .. case.raw .. " tree: " .. tostring(t))
        end
        do
            local up_pyth = "0a0\t0\t7\tzhonggo\t中国\31\n0ta0\t7\t11\tpyth\tpyth\31"
            local c_pyth, t_pyth = run_ps("quanpin", "explicit", "", "zhonggopyth", up_pyth)
            assert(c_pyth[1].text == "中国pyth", "m1.5 zhonggopyth: " .. tostring(c_pyth[1].text))
            assert(t_pyth:find("0ea0\t7\t11\tpyth\tpyth\31", 1, true), "m1.5 zhonggopyth tree: " .. tostring(t_pyth))
            local c_shop = run_ps("quanpin", "explicit", "", "woxiangshop")
            assert(c_shop[1].text == "我想shop", "m1.5 woxiangshop: " .. tostring(c_shop[1].text))
        end
        for _, en_word in ipairs({ "short", "show", "good", "soon", "docker", "echo", "sudo", "todo", "someone" }) do
            local cands = run_ps("quanpin", "explicit", "", en_word)
            assert(cands[1].text:lower() == en_word, "m1.5 English word " .. en_word .. " must stay English, got " .. tostring(cands[1].text))
        end

        -- 4. 跨音节颠倒 / 软纠错 / 简拼词句在 english=true 时不被英文或原串劫持
        for _, typo_cn in ipairs({
            "nhiao", "wmoen", "zheeg", "buayo", "yinewi", "xieixe", "pengoyu",
            "weishme", "zaishme", "rugou", "pengyu", "xihun", "suyi",
            "zhognguo", "nihap", "shijei", "jiush", "qish",
            "wmoensho", "weishmesho", "buayosho", "suyisho",
        }) do
            local up = "0a0\t0\t" .. #typo_cn .. "\t" .. typo_cn .. "\t音形中文\31"
            local cands, t = run_ps("quanpin", "explicit", "", typo_cn, up)
            assert(cands[1].text == "音形中文" and t == up, "m1.5 typo/jianpin " .. typo_cn .. " must keep Chinese #1")
        end

        -- 5. 普通全拼（not is_ps）零回归：13 组省介音不影响普通全拼路线
        context.options = { quanpin = true, english = true }
        run("python", "python")
        run("zhegegithub", "这个github")
        run("woxiangsho", "中文中文sho")
        run("nihaosh")
    end

    -- 3. 混输树内 Tab 聚焦（nova_ps_focus）与数字锁定（nova_ps_pins）：保住 0ea0 英文块，填满全串坐标备选，不写中文学习表
    do
        -- Tab 聚焦第 1 块「我」（0..4）：标 0fa0，带全串坐标 0..4 局部备选，github 保持 0ea0
        local cands, t, props = run_ps("flypy", "explicit", "", "woPDysgithub", nil, { nova_ps_focus = "1" })
        assert(cands[1].text == "我用GitHub" and props.nova_ps_pick == "")
        local blks = parse_lines(t)
        assert(blks[1].flags == "0fa0" and blks[1].fields[6] == nil, "focused single-match pd has 0 extra alts")
    end
    do
        -- 用 wo`oysgithub 测试单码模糊辅：我(pd)/握(fd) 不重合，改用 woFD`? 用 ni`rhaopython（你=re, 泥=dn? 无重叠）
        -- 改用无重码前缀 woysgithub（wo: 我/握/卧，ys: 用/拥/永），聚焦第 1 块我(0..2) 验证 word_alts 全串坐标
        local cands, t, props = run_ps("flypy", "explicit", "", "woysgithub", nil, { nova_ps_focus = "1" })
        assert(cands[1].text == "我用GitHub" and props.nova_ps_pick == "")
        local blks = parse_lines(t)
        assert(blks[1].flags == "0fa0" and blks[1].from == 0 and blks[1].to == 2)
        assert(blks[1].fields[6] == "握\31\31" .. "2\31" .. "0", "focused alt full coords: " .. tostring(blks[1].fields[6]))
        assert(blks[3].flags == "0ea0" and blks[3].text == "GitHub", "0ea0 preserved on focus=1")

        -- 数字键选「握」写入 nova_ps_pins="0:2:握"，保住 0ea0 GitHub 且块 1 标绿 1a0，清 nova_ps_pick
        local cands2, t2, props2 = run_ps("flypy", "explicit", "", "woysgithub", nil, { nova_ps_pins = "0:2:握" })
        assert(cands2[1].text == "握用GitHub" and props2.nova_ps_pick == "", "pinned top: " .. cands2[1].text)
        local b2 = parse_lines(t2)
        assert(b2[1].flags == "1a0" and b2[1].text == "握", "pinned block 1 must be 1a0")
        assert(b2[2].flags == "0a0" and b2[2].text == "用")
        assert(b2[3].flags == "0ea0" and b2[3].text == "GitHub", "0ea0 GitHub preserved when pinned")

        -- 锁定第 1 块后继续 Tab 聚焦第 2 块「用」（4..6，带全串坐标 2..4）
        local cands3, t3 = run_ps("flypy", "explicit", "", "woysgithub", nil, { nova_ps_pins = "0:2:握", nova_ps_focus = "2" })
        assert(cands3[1].text == "握用GitHub")
        local b3 = parse_lines(t3)
        assert(b3[1].flags == "1a0" and b3[2].flags == "0fa0")
        assert(b3[2].fields[6] == "拥\31\31" .. "4\31" .. "2", "block 2 focused alt coords: " .. tostring(b3[2].fields[6]))
        assert(b3[3].flags == "0ea0" and b3[3].text == "GitHub")

        -- 聚焦英文块（focus = 3）标 0efa0；focus 越界自动清零不丢 0ea0
        local _, t_en_f = run_ps("flypy", "explicit", "", "woysgithub", nil, { nova_ps_focus = "3" })
        assert(parse_lines(t_en_f)[3].flags == "0efa0", "focused english block must carry 0efa0")
        local _, t_oob, p_oob = run_ps("flypy", "explicit", "", "woysgithub", nil, { nova_ps_focus = "9" })
        assert(p_oob.nova_ps_focus == "" and parse_lines(t_oob)[3].flags == "0ea0", "oob focus clears safely")

        -- 句首英文 + 后半中文带辅码且锁定中文块（偏移 -c0）：githubwoPDys + pin 6:10:我
        local cands_lead, t_lead = run_ps("flypy", "explicit", "", "githubwoPDys", nil,
            { nova_ps_pins = "6:10:我", nova_ps_focus = "3" })
        assert(cands_lead[1].text == "GitHub我用")
        local bl_lead = parse_lines(t_lead)
        assert(bl_lead[1].flags == "0ea0" and bl_lead[1].text == "GitHub")
        assert(bl_lead[2].flags == "1a0" and bl_lead[2].from == 6 and bl_lead[2].to == 10)
        assert(bl_lead[3].flags == "0fa0" and bl_lead[3].fields[6] == "拥\31\31" .. "12\31" .. "10")

        -- 英文块自身被 pin 成中文时英文让位
        local up_pin_en = "0a0\t0\t4\twoys\t我用\31\n1a0\t4\t10\tgithub\t给图\31"
        local cands_yield = run_ps("flypy", "explicit", "", "woysgithub", up_pin_en, { nova_ps_pins = "4:10:给图" })
        assert(cands_yield[1].text == "音形中文", "pinning Chinese over English block must yield to Chinese")

        -- 全拼混输树内 pin + focus
        local cands_qp, t_qp = run_ps("quanpin", "explicit", "", "woyongpython", nil,
            { nova_ps_pins = "0:2:握", nova_ps_focus = "2" })
        assert(cands_qp[1].text == "握用python")
        local b_qp = parse_lines(t_qp)
        assert(b_qp[1].flags == "1a0" and b_qp[2].flags == "0fa0" and b_qp[3].flags == "0ea0")

        -- 整词 pure_en（python）支持 Tab 聚焦 0efa0 与 pin 让位
        local _, t_pure_f = run_ps("flypy", "explicit", "", "python", "0a0\t0\t6\tpython\t音形中文\31", { nova_ps_focus = "1" })
        assert(t_pure_f:find("0efa0\t0\t6\tpython\tpython\31\t音形中文\31\0316\0310", 1, true) == 1, "pure_en focus tree: " .. t_pure_f)
        local cands_pure_p = run_ps("flypy", "explicit", "", "python", "0a0\t0\t6\tpython\t音形中文\31", { nova_ps_pins = "0:6:音形中文" })
        assert(cands_pure_p[1].text == "音形中文", "pure_en pinned to Chinese must yield")
    end

    -- 4. lower 模式 L1/L2 分层通用边界：
    --    - L1 零冲突层放行：大写/驼峰混输（woaiysAI / woysGitHub / wopdysGitHub / iOS / uppercase）、
    --      音形解不通或 5+ 字母品牌/科技英文（python / github / docker / woysgithub）、强左文 2 键撞词（我爱用+ai / woaiysai -> 我爱用AI）；
    --    - L2 严守小写形码优先：3–4 字母能合法解出中文/形码的串（wopd / nire / woPD / make / code）绝不抢 #1，英文仅挂备选 #2；
    --    - 关闭 english 开关时 tags_match 返回 false，零介入。
    do
        local ps_seg = { _start = 0, _end = 6, has_tag = function(_, tag) return tag == "nova_ps" end }
        context.options = { english = true }
        context.properties = { nova_layout_type = "phonoshape", nova_ps_sp = "flypy", nova_ps_aux_mode = "lower" }
        assert(english.tags_match(ps_seg, env) == true, "lower mode with english=true must allow L1 layer")
        context.options = { english = false }
        assert(english.tags_match(ps_seg, env) == false, "lower mode with english=false must skip")
        context.options = { english = true }

        -- L2 保护：wopd / woPD / make / code 在 lower 模式且上游已完整解码中文时严守中文 #1
        for _, raw in ipairs({ "wopd", "woPD", "make", "code" }) do
            local up = "0a0\t0\t" .. #raw .. "\t" .. raw .. "\t音形中文\31"
            local cands, t = run_ps("flypy", "lower", "", raw, up)
            assert(cands[1].text == "音形中文", "lower mode L2 must keep Chinese #1 for " .. raw .. ", got " .. tostring(cands[1].text))
            if raw == "make" or raw == "code" then
                assert(t:find(raw .. "\31\031" .. #raw .. "\0310", 1, true), "lower mode L2 should attach " .. raw .. " as overview alt")
            end
        end

        -- L1 零冲突层：音形未覆盖（0ta0）或 5+ 字母品牌/科技词、iOS、大写混输 woaiysAI / wopdysGitHub / 强左文我爱用+ai
        local c_py = run_ps("flypy", "lower", "", "python", "0ta0\t0\t6\tpython\tpython\31")
        assert(c_py[1].text == "python", "lower L1 unparsed python -> python, got " .. tostring(c_py[1].text))
        local c_gh = run_ps("flypy", "lower", "", "github", "0ta0\t0\t6\tgithub\tgithub\31")
        assert(c_gh[1].text == "GitHub", "lower L1 github -> GitHub, got " .. tostring(c_gh[1].text))
        local c_ios = run_ps("flypy", "lower", "", "iOS", "0a0\t0\t3\tiOS\tiOS\31")
        assert(c_ios[1].text == "iOS", "lower L1 iOS -> iOS, got " .. tostring(c_ios[1].text))
        local c_ai_l1 = run_ps("flypy", "lower", "", "ai", "0a0\t0\t2\tai\t爱\31", { nova_lm_surrounding = "我爱用" })
        assert(c_ai_l1[1].text == "AI", "lower L1 我爱用+ai -> AI, got " .. tostring(c_ai_l1[1].text))
        local c_ai_zh = run_ps("flypy", "lower", "", "ai", "0a0\t0\t2\tai\t爱\31", { nova_lm_surrounding = "我很" })
        assert(c_ai_zh[1].text == "音形中文", "lower L1 我很+ai must keep Chinese, got " .. tostring(c_ai_zh[1].text))
        local c_mix_PPT = run_ps("flypy", "lower", "", "woysPPT")
        assert(c_mix_PPT[1].text == "我用PPT", "lower L1 woysPPT -> 我用PPT, got " .. tostring(c_mix_PPT[1].text))
        local c_mix_gh = run_ps("flypy", "lower", "", "woysGitHub")
        assert(c_mix_gh[1].text == "我用GitHub", "lower L1 woysGitHub -> 我用GitHub, got " .. tostring(c_mix_gh[1].text))

        for _, tag in ipairs({ "uppercase", "url", "email" }) do
            local s = { _start = 0, _end = 6, has_tag = function(_, t) return t == tag end }
            context.options = { english = true }
            context.properties = { nova_layout_type = "phonoshape", nova_ps_sp = "flypy", nova_ps_aux_mode = "lower" }
            assert(english.tags_match(s, env) == true, "non-nova_ps " .. tag .. " must pass tags_match in lower mode")
            context.input = tag == "uppercase" and "GitHub" or (tag == "url" and "https://github.com" or "a@b.com")
            seg = { _start = 0, _end = #context.input, has_tag = function(_, t) return t == tag end }
            local out = {}
            yield = function(c) out[#out + 1] = c.text end
            english.func(stream({ Candidate(tag, 0, #context.input, context.input) }), env)
            assert(out[1] == context.input, tag .. " straight English must pass untouched")
            n = n + 1
        end
    end

    -- 4b. 全拼连续英文语境（en_streak）、防双空格（nova_en_spaced）、reset_seq 隔离与数字后单位直出（3:30pm / 2.5kg / 30cm / 600km）
    do
        -- 数字后跟单位（pm / kg / cm / km）直出英文单位；无前置数字不抢占普通中文
        for _, unit in ipairs({ "pm", "kg", "cm", "km" }) do
            local up = "0a0\t0\t" .. #unit .. "\t" .. unit .. "\t简拼词\31"
            local c_dig = run_ps("quanpin", "explicit", "", unit, up, { nova_after_digit = "1" })
            assert(c_dig[1].text == unit, "after_digit unit " .. unit .. " must output English, got " .. tostring(c_dig[1].text))
            local c_plain = run_ps("quanpin", "explicit", "", unit, up, { nova_after_digit = "" })
            assert(c_plain[1].text == "音形中文", "standalone " .. unit .. " without digit must keep Chinese, got " .. tostring(c_plain[1].text))
        end

        -- 英文短语连打：未手动敲空格自动补 1 个前导空格；手动敲过空格（nova_en_spaced=1）绝不补双空格；reset_seq 变更立刻清连打态
        env.en_streak = 1
        env.last_en_word = "Please"
        env.en_time = os.time()
        env.last_reset_seq = "seq-1"
        env.last_surrounding = ""
        local up_rev = "0a0\t0\t6\treview\t热词\31"
        local c_auto = run_ps("quanpin", "explicit", "", "review", up_rev, { nova_lm_reset_seq = "seq-1", nova_en_spaced = "" })
        assert(c_auto[1].text == " review", "en_streak without manual space must prepend 1 space, got " .. tostring(c_auto[1].text))
        local c_spaced = run_ps("quanpin", "explicit", "", "review", up_rev, { nova_lm_reset_seq = "seq-1", nova_en_spaced = "1" })
        assert(c_spaced[1].text == "review", "en_streak with nova_en_spaced=1 must not double-space, got " .. tostring(c_spaced[1].text))
        local c_can = run_ps("quanpin", "explicit", "", "can", "0a0\t0\t3\tcan\t参\31", { nova_lm_reset_seq = "seq-1", nova_en_spaced = "" })
        assert(c_can[1].text == " can", "en_streak must disambiguate collision word 'can', got " .. tostring(c_can[1].text))
        local c_reset = run_ps("quanpin", "explicit", "", "can", "0a0\t0\t3\tcan\t参\31", { nova_lm_reset_seq = "seq-2", nova_en_spaced = "" })
        assert(c_reset[1].text == "音形中文", "changed nova_lm_reset_seq must clear en_streak, got " .. tostring(c_reset[1].text))
        -- 缩略词 let's 后连打 go 自动补空格；code 态单字母 u/i 保持原小写
        env.en_streak = 1
        env.last_en_word = "let's"
        env.en_time = os.time()
        env.last_reset_seq = "seq-2"
        local c_lets_go = run_ps("quanpin", "explicit", "", "go", "0a0\t0\t2\tgo\t过\31", { nova_lm_reset_seq = "seq-2", nova_en_spaced = "" })
        assert(c_lets_go[1].text == " go", "contraction let's + go must prepend space, got " .. tostring(c_lets_go[1].text))
        local c_code_u = run_ps("quanpin", "explicit", "", "u", "0a0\t0\t1\tu\tu\31", { nova_lm_reset_seq = "seq-2", nova_en_spaced = "1", nova_ctx_mode = "code" })
        assert(c_code_u[1].text == "u", "code mode single-letter u must stay lowercase u, got " .. tostring(c_code_u[1].text))
        local c_code_i = run_ps("quanpin", "explicit", "", "i", "0a0\t0\t1\ti\ti\31", { nova_lm_reset_seq = "seq-2", nova_en_spaced = "1", nova_ctx_mode = "code" })
        assert(c_code_i[1].text == "i", "code mode single-letter i must NOT capitalize to I, got " .. tostring(c_code_i[1].text))
        env.en_streak, env.last_en_word = 0, ""
    end

    -- 5. 若本地存在真实 phonoshape.idx（NOVA_TEST_SHARED / build-release / .scratch），追加真实词典端到端验证
    local real_shared
    for _, cand_dir in ipairs({
        os.getenv("NOVA_TEST_SHARED") or "",
        "build-release/Build/Products/Release/Squirrel.app/Contents/SharedSupport",
        "/Users/chenyibin/Documents/prj/nova-ime/nova-macos/.scratch/phonoshape-v16/Build/Products/Release/Squirrel.app/Contents/SharedSupport",
    }) do
        if cand_dir ~= "" then
            local f = io.open(cand_dir .. "/nova_aux/phonoshape.idx", "rb")
            if f then f:close(); real_shared = cand_dir; break end
        end
    end
    if real_shared then
        package.loaded["nova_ps_decode"] = nil
        rime_api.get_shared_data_dir = function() return real_shared end
        rime_api.get_user_data_dir = function() return "/nonexistent-nova-test-user" end
        local real_decode = require("nova_ps_decode")
        -- 用真实词典检验：双拼 woPDysgithub / wo`pdysgithub / wopd/ysgithub、全拼 ni`rehaopython、嵌入驼峰/全大写混输、以及 pin/focus 联动
        local c1, t1 = run_ps("flypy", "explicit", "", "woPDysgithub", nil, { nova_plugins_gen = "real-1" })
        assert(c1[1].text == "我用GitHub" and t1:find("0ea0\t6\t12\tgithub\tGitHub\31", 1, true), "real flypy woPDysgithub: " .. c1[1].text)
        local c2 = run_ps("flypy", "explicit", "", "wopd/ysgithub", nil, { nova_plugins_gen = "real-1" })
        assert(c2[1].text == "我用GitHub", "real flypy wopd/ysgithub: " .. c2[1].text)
        local c3, t3 = run_ps("quanpin", "explicit", "", "ni`rehaopython", nil, { nova_plugins_gen = "real-1" })
        assert(c3[1].text == "你好python" and t3:find("0ea0\t8\t14\tpython\tpython\31", 1, true), "real qp ni`rehaopython: " .. c3[1].text)
        local c4, t4 = run_ps("flypy", "explicit", "", "woysgithub", nil, { nova_ps_pins = "0:2:握", nova_ps_focus = "2", nova_plugins_gen = "real-1" })
        assert(c4[1].text == "握用GitHub", "real flypy pin+focus: " .. c4[1].text)
        local b4 = parse_lines(t4)
        assert(b4[1].flags == "1a0" and b4[2].flags == "0fa0" and b4[3].flags == "0ea0", "real pin+focus tree: " .. t4)
        -- 嵌入大写/驼峰/全大写粘连混输 + 纯小写联合切分格（zaiios / kanimax / jira+github+pr）+ 纯驼峰标识符 + 缩略词 + Phase 5 词库专有大小写与英文纠错
        for _, tc in ipairs({
            { "fageiwoPPT", "PPT" },
            { "diankaiZoomhuiyi", "Zoom" },
            { "wogangyongPythonxieleyigejiaoben", "Python" },
            { "zidongbachaodadeCSVzhuanchengExcel", "CSV" },
            { "qingbangwozaiGitHubshangreviewyixiazhegePR", "GitHub" },
            { "zhegebugzaiWindows", "Windows" },
            { "hemacOSshangdoufuxianle", "macOS" },
            { "zhegeappzaiiosshangshantui", "iOS" },
            { "zhegeappzaiiosshangshantui", "App" },
            { "niyongVSCodechuangjianyigexindeDockerwenjian", "VSCode" },
            { "zhoumoyuegebrunchranhouqukanimaxdianyingzenmeyang", "imax" },
            { "bangwokanxiajirahegithubshangdepr", "GitHub" },
            { "bangwokanxiajirahegithubshangdepr", "pr" },
            { "activeUsers", "activeUsers" },
            { "let's", "let's" },
            { "pyhton", "python" },
            { "asdfghjkl", "asdfghjkl" },
        }) do
            local cm = run_ps("quanpin", "explicit", "", tc[1], nil, { nova_plugins_gen = "real-1" })
            assert(cm[1].text:find(tc[2], 1, true), "real mixed-case " .. tc[1] .. " must contain " .. tc[2] .. ", got " .. cm[1].text)
        end
        -- Phase 5: 大写起头粘连中文（recognizer uppercase 段）与英文连打大写词自动补空格
        do
            local function run_ps_upper(raw, extra_props)
                context.options = { english = true }
                context.input = raw
                seg = { _start = 0, _end = #raw, has_tag = function(_, tag) return tag == "uppercase" end }
                context.properties = {
                    nova_layout_type = "phonoshape", nova_ps_sp = "quanpin", nova_ps_aux = "aux-zrm",
                    nova_ps_aux_mode = "explicit", nova_plugins_gen = "real-1",
                }
                for k, v in pairs(extra_props or {}) do context.properties[k] = v end
                local out = {}
                yield = function(c) out[#out + 1] = c end
                english.func(stream({ Candidate("uppercase", 0, #raw, raw) }), env)
                n = n + 1
                return out
            end
            local cu1 = run_ps_upper("Windows11shangcainengfuxian")
            assert(cu1[1].text:find("^Windows11上才能") ~= nil, "upper-start Windows11 mixed: " .. tostring(cu1[1].text))
            local cu2 = run_ps_upper("Costcotunhuoba")
            assert(cu2[1].text:find("^Costco") ~= nil and cu2[1].text:find("[\228-\233]") ~= nil, "upper-start Costco mixed: " .. tostring(cu2[1].text))
            env.en_streak, env.last_en_word, env.en_time = 1, "The", os.time()
            env.last_reset_seq, env.last_surrounding = "p5-u", ""
            local cu3 = run_ps_upper("GUI", { nova_lm_reset_seq = "p5-u", nova_en_spaced = "" })
            assert(cu3[1].text == " GUI", "The + GUI must prepend space, got " .. tostring(cu3[1].text))
            env.en_streak, env.last_en_word = 0, ""
        end
        -- Phase 5: 词库专有名词规范化（code 态与 nova_ps_en_case=0 自动关闭）
        local c_iph = run_ps("quanpin", "explicit", "", "iphone", "0ta0\t0\t6\tiphone\tiphone\31", { nova_plugins_gen = "real-1" })
        assert(c_iph[1].text == "iPhone", "iphone must normalize to iPhone, got " .. tostring(c_iph[1].text))
        local c_iph_off = run_ps("quanpin", "explicit", "", "iphone", "0ta0\t0\t6\tiphone\tiphone\31", { nova_plugins_gen = "real-1", nova_ps_en_case = "0" })
        assert(c_iph_off[1].text == "iphone", "nova_ps_en_case=0 must keep lowercase iphone")
        local c_gh_code = run_ps("quanpin", "explicit", "", "github", "0ta0\t0\t6\tgithub\tgithub\31", { nova_plugins_gen = "real-1", nova_ctx_mode = "code" })
        assert(c_gh_code[1].text == "github", "code mode must keep lowercase github")
        -- 撞词左文消歧（含 nova_lm_surrounding 回退）：我很爱/用ai、本地run/想润、命令行+gui、资深+fan、这条+pin
        env.en_streak, env.last_en_word = 0, ""
        env.ctx_zh_tail = "我很"
        local c_ai_zh = run_ps("quanpin", "explicit", "", "ai", "0a0\t0\t2\tai\t爱\31", { nova_plugins_gen = "real-1" })
        assert(c_ai_zh[1].text == "音形中文", "我很+ai must keep Chinese, got " .. tostring(c_ai_zh[1].text))
        env.ctx_zh_tail = ""
        env.last_surrounding = ""
        local c_ai_en = run_ps("quanpin", "explicit", "", "ai", "0a0\t0\t2\tai\t爱\31", { nova_plugins_gen = "real-1", nova_lm_surrounding = "我很爱用" })
        assert(c_ai_en[1].text == "AI", "surrounding 用+ai must output AI, got " .. tostring(c_ai_en[1].text))
        -- 双拼 explicit 同样支持左文撞词（我爱用+ai -> AI、本地+run -> run）、连打 woaiysai -> 我爱用AI、woaiysAI -> 我爱用AI，以及单个技术名词不误触发 en_streak
        local c_sp_ai = run_ps("flypy", "explicit", "", "ai", "0a0\t0\t2\tai\t爱\31", { nova_plugins_gen = "real-1", nova_lm_surrounding = "我爱用" })
        assert(c_sp_ai[1].text == "AI", "flypy surrounding 我爱用+ai must output AI, got " .. tostring(c_sp_ai[1].text))
        local c_sp_ai_zh = run_ps("flypy", "explicit", "", "ai", "0a0\t0\t2\tai\t爱\31", { nova_plugins_gen = "real-1", nova_lm_surrounding = "我很" })
        assert(c_sp_ai_zh[1].text == "音形中文", "flypy 我很+ai must keep Chinese, got " .. tostring(c_sp_ai_zh[1].text))
        do
            context.options = { english = true }
            context.input = "woaiysai"
            seg = { _start = 0, _end = 8, has_tag = function(_, tag) return tag == "nova_ps" end }
            context.properties = {
                nova_layout_type = "phonoshape", nova_ps_sp = "flypy", nova_ps_aux = "aux-zrm",
                nova_ps_aux_mode = "explicit", nova_plugins_gen = "real-1",
                nova_tree = "0a0\t0\t4\two ai\t我爱\31\n0a0\t4\t8\tys ai\t用爱\31", nova_ps_pick = "1",
            }
            local out = {}
            yield = function(c) out[#out + 1] = c.text end
            english.func(stream({ Candidate("nova_ps", 0, 8, "我爱用爱") }), env)
            assert(out[1] == "我爱用AI" and out[2] == "我爱用爱",
                "flypy continuous woaiysai must yield 我爱用AI (#1) and 我爱用爱 (#2), got " .. tostring(out[1]) .. "/" .. tostring(out[2]))
            n = n + 1
        end
        local c_sp_AI = run_ps("flypy", "explicit", "", "woaiysAI", nil, { nova_plugins_gen = "real-1" })
        assert(c_sp_AI[1].text == "我爱用AI", "flypy woaiysAI must output 我爱用AI, got " .. tostring(c_sp_AI[1].text))
        local c_low_AI = run_ps("flypy", "lower", "", "woaiysAI", nil, { nova_plugins_gen = "real-1" })
        assert(c_low_AI[1].text == "我爱用AI", "flypy lower L1 woaiysAI -> 我爱用AI, got " .. tostring(c_low_AI[1].text))
        local c_low_gh = run_ps("flypy", "lower", "", "wopdysGitHub", nil, { nova_plugins_gen = "real-1" })
        assert(c_low_gh[1].text == "我用GitHub", "flypy lower L1 wopdysGitHub -> 我用GitHub, got " .. tostring(c_low_gh[1].text))
        -- 单次技术名词（如 bug）后绝不误开 en_streak 抢后面中文（如 you/nan/he）
        env.en_streak, env.last_en_word, env.en_time = 1, "bug", os.time()
        env.last_reset_seq, env.last_surrounding = "no-flicker", ""
        local c_no_flk = run_ps("quanpin", "explicit", "", "you", "0a0\t0\t3\tyou\t有\31", { nova_plugins_gen = "real-1", nova_lm_reset_seq = "no-flicker" })
        assert(c_no_flk[1].text == "音形中文", "single tech noun 'bug' must NOT hijack next Chinese 'you', got " .. tostring(c_no_flk[1].text))
        env.en_streak, env.last_en_word = 0, ""
        local c_gui_en = run_ps("quanpin", "explicit", "", "gui", "0a0\t0\t3\tgui\t规\31", { nova_plugins_gen = "real-1", nova_lm_surrounding = "程序目前只有命令行版本，下一步我们打算给它做一个" })
        assert(c_gui_en[1].text == "GUI", "surrounding 命令行+gui must output GUI, got " .. tostring(c_gui_en[1].text))
        local c_fan_en = run_ps("quanpin", "explicit", "", "fan", "0a0\t0\t3\tfan\t饭\31", { nova_plugins_gen = "real-1", nova_lm_surrounding = "他追这个乐队十年了，绝对是资深" })
        assert(c_fan_en[1].text == "fan", "surrounding 资深+fan must output fan, got " .. tostring(c_fan_en[1].text))
        local c_pin_en = run_ps("quanpin", "explicit", "", "pin", "0a0\t0\t3\tpin\t拼\31", { nova_plugins_gen = "real-1", nova_lm_surrounding = "群公告又被刷下去了，麻烦把这条" })
        assert(c_pin_en[1].text == "pin", "surrounding 这条+pin must output pin, got " .. tostring(c_pin_en[1].text))
        env.last_surrounding = ""
        env.ctx_zh_tail = "代码在本地"
        local c_run_en = run_ps("quanpin", "explicit", "", "run", "0a0\t0\t3\trun\t润\31", { nova_plugins_gen = "real-1", nova_lm_surrounding = "" })
        assert(c_run_en[1].text == "run", "本地+run must output English run, got " .. tostring(c_run_en[1].text))
        env.ctx_zh_tail = "我真的想"
        local c_run_zh = run_ps("quanpin", "explicit", "", "run", "0a0\t0\t3\trun\t润\31", { nova_plugins_gen = "real-1", nova_lm_surrounding = "" })
        assert(c_run_zh[1].text == "音形中文", "想+run must keep Chinese, got " .. tostring(c_run_zh[1].text))
        env.ctx_zh_tail = ""
        env.last_surrounding = ""
        local _ = real_decode
    end

    package.loaded["nova_ps_decode"] = saved_ps_mod
    rime_api.get_shared_data_dir = saved_shared
    rime_api.get_user_data_dir = saved_user
end
print("PASS " .. n .. " English routing/tree regression cases")
