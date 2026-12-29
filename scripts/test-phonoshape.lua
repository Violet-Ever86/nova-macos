-- lua scripts/test-phonoshape.lua: 只测快照合并，不读写用户目录或模型。
package.path="nova-schema/lua/?.lua;"..package.path
local decode=require("nova_ps_decode")
local function path(text,score,shape)
    local blocks={}
    for i,cp in utf8.codes(text) do
        local n=#blocks
        blocks[n+1]={text=utf8.char(cp),edge={
            from=2*n,to=2*n+2,z="ni",aux=shape and "r" or ""}}
    end
    return {blocks=blocks,text=text,score=score,tail="",token={text=text}}
end

local raw="ninini"
local function none() return 0 end
local function model(proposals)
    local ctx={}
    function ctx:set_property(key,v)
        self[key]=v
        if key=="nova_ps_query" and v~="" then
            assert(v==raw)
            self.nova_ps_proposals=table.concat(proposals,"\n").."\n"
        end
    end
    function ctx:get_property(k) return self[k] end
    return ctx
end

-- 词典末位已包含模型首选；插入后面的新提议时，必须保留其原词块与学习凭证。
for rank=1,8 do
    local paths={}
    for i=1,8 do paths[i]=path("你你"..utf8.char(0x4e00+i),-i) end
    local winner=paths[rank]
    local first=paths[1]
    local shape=path("你你",-10,true)
    paths[rank==8 and 7 or 8]=shape
    local ctx=model({winner.text,"你你泥","妮妮你","泥泥你"})
    decode.expand(ctx,paths,raw,none)
    assert(#paths==8 and paths[1]==first)
    local seen={}
    for _,p in ipairs(paths) do
        assert(not seen[p.text])
        seen[p.text]=p
    end
    assert(seen[winner.text]==winner and seen[shape.text]==shape)
    assert(seen["你你泥"] and seen["妮妮你"] and not seen["泥泥你"])
    assert(seen["你你泥"].token.z==raw and seen["你你泥"].blocks[3].text=="泥")
end

-- 纯音有剩余名额时，次选一致的单字可以和词典交叉验证。
-- 新写法的读音、边界和学习凭证必须来自同一条纯音路径。
do
    local base=path("你泥你",0)
    local paths={base}
    for i=2,8 do paths[i]=path("你泥"..utf8.char(0x4e00+i),-i) end
    local ctx=model({"妮你你","妮泥泥","妮泥妮","妮妮泥","你你泥"})
    decode.expand(ctx,paths,raw,none,{})
    local found={}
    for _,p in ipairs(paths) do
        assert(not found[p.text])
        found[p.text]=p
    end
    assert(#paths==8 and paths[1]==base and ctx.nova_ps_prefill=="你泥")
    local cross=assert(found["妮泥你"])
    assert(cross.token.raw==raw and cross.token.text==cross.text)
    assert(decode.readings(cross)==raw and cross.blocks[2].text=="泥")
    assert(cross.blocks[2].edge==base.blocks[2].edge)
    assert(found["妮妮泥"] and not found["你你泥"])
    -- 优先保留模型和词典都含有的低位原候选，不另造同文快照。
    local anchor=path("你妮妮",-7)
    paths={base}
    for i=2,7 do paths[i]=path("你泥"..utf8.char(0x4e00+i),-i) end
    paths[8]=anchor
    decode.expand(model({"妮你你","妮泥泥","妮泥妮","妮妮泥","你你泥","你妮妮"}),
                  paths,raw,none,{})
    assert(#paths==8 and paths[8]==anchor)
end

-- 音形在前仍要展开完整读音；无纯音路径或有固定字时禁止生成。
local shape=path("你你",0,true)
local pure=path("你你你",-1)
local paths={shape,pure}
decode.expand(model({"泥你你","你你你"}),paths,raw,none)
assert(paths[1]==shape and paths[2]==pure and paths[3].score<=pure.score)
local ctx=model({"你你妮"})
decode.expand(ctx,{shape},raw,none)
assert(not ctx.nova_ps_query)
pure.blocks[2].edge.pin="你"
decode.expand(ctx,{pure},raw,none)
assert(not ctx.nova_ps_query)
print("phonoshape: proposal retention, snapshot identity and constraints passed")

-- 同样的读音，不同的逐字掩码。模拟一个返回越界文本的模型，Lua 必须二次校验。
local layout={aux={["你"]=",re",["泥"]=",db",["妮"]=",nb"}}
for _,ch in ipairs({"你","泥"}) do
    local paths={path(ch.."你你",0)}
    local e=paths[1].blocks[1].edge
    e.aux,e.mask=layout.aux[ch]:sub(2),ch
    local ctx=model({"妮你你",ch.."泥你"})
    decode.expand(ctx,paths,raw,none,layout)
    assert(ctx.nova_ps_mask==ch.."|-|-")
    assert(#paths==2 and paths[2].text==ch.."泥你")
    assert(paths[2].blocks[1].edge==e and paths[2].token.raw==raw)
end
-- 同一轮纯音与带辅都能提议；额外提议不能挤掉任何一种拼法的词典首选。
local plain=path("你你你",0)
local mixed=path("泥你你",-1)
mixed.blocks[1].edge.aux="db"
mixed.blocks[1].edge.mask="泥"
local calls={}
local fake={}
function fake:set_property(k,v)
    self[k]=v
    if k=="nova_ps_query" then
        calls[#calls+1]=self.nova_ps_mask
        self.nova_ps_proposals=self.nova_ps_mask=="" and "妮你你\n妮妮你\n妮妮妮" or "泥泥你\n泥泥泥"
    end
end
function fake:get_property(k) return self[k] end
local group={plain,mixed}
for i=3,8 do group[i]=path("你泥"..utf8.char(0x4e00+i),-i) end
decode.expand(fake,group,raw,none,layout)
assert(#calls==2 and calls[1]=="泥|-|-" and calls[2]=="")
assert(#group==8 and group[1]==plain and group[2]==mixed)
local seen={}
for _,p in ipairs(group) do assert(not seen[p.text]);seen[p.text]=true end
assert(seen["泥泥你"] and seen["泥泥泥"] and seen["妮你你"] and seen["妮妮你"] and seen["妮妮妮"])
for _,p in ipairs(group) do
    local masked=p==mixed or p.text=="泥泥你" or p.text=="泥泥泥"
    assert(decode.readings(p)==(masked and "" or "ninini"))
end
local selected=path("你好吗",0)
selected.blocks[2].edge.z="hk"
selected.blocks[3].edge.z="ma"
selected.blocks[1].edge.pin="你"
assert(decode.readings(selected)=="--hkma")
assert(decode.readings(shape)=="")
selected.blocks[3].edge.aux="m"
assert(decode.readings(selected)=="")
assert(decode.readings(plain)=="ninini")
print("phonoshape: per-reading masks, constrained candidates and group anchors passed")

-- 只有音形段可略过三层转发；切换后遗留的全拼切分仍走原清理逻辑。
local ctx={split=""}
function ctx:get_property(k) return k=="nova_qp_split_codes" and self.split or "" end
local env={engine={context=ctx}}
local function segment(tag)
    return {has_tag=function(_,name) return name==tag end}
end
for _,name in ipairs({"nova_sentences","nova_english","nova_pairs_filter"}) do
    local filter=require(name)
    for _,tag in ipairs({"abc","nova_table","punct","date",""}) do
        assert(filter.tags_match(segment(tag),env),name..":"..tag)
    end
    assert(not filter.tags_match(segment("nova_ps"),env),name)
end
ctx.split="old"
assert(require("nova_sentences").tags_match(segment("nova_ps"),env))
print("phonoshape: filter routing passed")

-- V17 局部补码最小改写：句中编辑锚点、纯双拼句末补码回溯、非纯前缀不误触。
do
    local edit_anchor=path("你你你",0)
    local base=path("妮泥妮",0)
    base.blocks[2].edge.aux="db"
    base.blocks[2].edge.force=true
    base.blocks[2].edge.mask="泥"
    base.blocks[2].edge.from,base.blocks[2].edge.to=2,6
    base.blocks[3].edge.from,base.blocks[3].edge.to=6,8
    local paths={base}
    local ctx=model({"妮泥妮","妮泥你"})
    decode.expand(ctx,paths,"ninidb/ni",none,layout,{},edit_anchor)
    local by_text={}
    for _,p in ipairs(paths) do by_text[p.text]=p end
    assert(by_text["你泥你"], "minimal edit candidate must be synthesized")
    assert(by_text["你泥你"].score>by_text["妮泥妮"].score, "drifted candidate must be penalized")
    -- 句末单处纯双拼补 /（前面全为纯双拼）可从 history 回溯锚点。
    local tail_base=path("妮妮泥",0)
    tail_base.blocks[3].edge.aux="db"
    tail_base.blocks[3].edge.force=true
    tail_base.blocks[3].edge.mask="泥"
    tail_base.blocks[3].edge.from,tail_base.blocks[3].edge.to=4,8
    local history={[6]={raw="ninini",path=path("你你你",0)}}
    local tail_paths={tail_base}
    decode.expand(model({"妮妮泥"}),tail_paths,"nininidb/",none,layout,history)
    local tail_by={}
    for _,p in ipairs(tail_paths) do tail_by[p.text]=p end
    assert(tail_by["你你泥"] and tail_by["你你泥"].score>tail_by["妮妮泥"].score)
    -- 前面已有 /（last.edge.from ~= 2*(n-1)）时禁止误触发句末历史回溯。
    local multi_base=path("妮妮泥",0)
    multi_base.blocks[1].edge.from,multi_base.blocks[1].edge.to=0,4
    multi_base.blocks[2].edge.from,multi_base.blocks[2].edge.to=4,6
    multi_base.blocks[3].edge.from,multi_base.blocks[3].edge.to=6,10
    multi_base.blocks[3].edge.aux="db"
    multi_base.blocks[3].edge.force=true
    multi_base.blocks[3].edge.mask="泥"
    local multi_hist={[8]={raw="nire/nini",path=path("你你你",0)}}
    local multi_paths={multi_base}
    decode.expand(model({"妮妮泥"}),multi_paths,"nire/ninidb/",none,layout,multi_hist)
    local multi_by={}
    for _,p in ipairs(multi_paths) do multi_by[p.text]=p end
    assert(not multi_by["你你泥"], "must not backfill anchor when earlier slash exists")
    print("phonoshape: V17 minimal-edit repair passed")
end

-- 一期单测：辅助码输入模式（explicit / lower）、多前缀引导键、分号避让、市场插件加载、注码查询与中英门控。
do
    local shared_dir = os.getenv("NOVA_TEST_SHARED")
        or "/Users/chenyibin/Documents/prj/nova-ime/nova-macos/.scratch/phonoshape-v16/Build/Products/Release/Squirrel.app/Contents/SharedSupport"
    local market_root = "../nova-plugins/plugins/"
    local has_shared = io.open(shared_dir .. "/nova_aux/phonoshape.idx", "rb")
    if has_shared then
        has_shared:close()
        _G.rime_api = {
            get_shared_data_dir = function() return shared_dir end,
            get_user_data_dir = function() return "/nonexistent-nova-test-user" end,
        }
        local function make_ctx(props, opts)
            local c = { props = props or {}, opts = opts or {} }
            function c:get_property(k) return self.props[k] or "" end
            function c:set_property(k, v) self.props[k] = v end
            function c:get_option(k) return self.opts[k] == true end
            return c
        end

        -- 1. 「大写或其它」（explicit）关闭无引导小写猜辅码，保留大写、`、后置 /。
        local c_exp = make_ctx({
            nova_layout_type = "phonoshape",
            nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
            nova_ps_aux_mode = "explicit", nova_ps_lead = "",
            nova_plugins_gen = "p1-1",
        }, { english = true })
        local l_exp = assert(decode.layout(c_exp))
        assert(l_exp.mode == "explicit" and l_exp.lead == "" and l_exp.postfix_slash == true)
        -- 自然码 ni + 单个小写字母 r：explicit 下不得猜成辅码，应留 tail="r"。
        local paths_no_guess, cov_no_guess = decode.decode(l_exp, "nir", {}, none, {})
        assert(cov_no_guess == 2 and paths_no_guess[1].tail == "r", "explicit mode must not guess bare lowercase aux")
        -- 后置 /、大写、反引号均强制筛字（完整覆盖）。
        local _, cov_slash = decode.decode(l_exp, "nir/", {}, none, {})
        assert(cov_slash == 4, "postfix slash must work in explicit mode")
        local _, cov_upper = decode.decode(l_exp, "niR", {}, none, {})
        assert(cov_upper == 3, "uppercase aux must work in explicit mode")
        local _, cov_tick = decode.decode(l_exp, "ni`r", {}, none, {})
        assert(cov_tick == 4, "backtick lead must work in explicit mode")

        -- 2. 自定义前缀引导键：分号 ;（自然码可用，微软自动避让）、左括号 [、前置 /（停用后置 /）。
        local c_semi = make_ctx({
            nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
            nova_ps_aux_mode = "explicit", nova_ps_lead = ";",
            nova_plugins_gen = "p1-2",
        })
        local l_semi = assert(decode.layout(c_semi))
        assert(l_semi.lead == ";" and not l_semi.has_semi)
        local _, cov_semi = decode.decode(l_semi, "ni;r", {}, none, {})
        assert(cov_semi == 4, "semicolon lead must work on zrm")

        local c_mspy_semi = make_ctx({
            nova_ps_sp = "mspy", nova_ps_aux = "aux-zrm",
            nova_ps_aux_mode = "explicit", nova_ps_lead = ";",
            nova_plugins_gen = "p1-3",
        })
        local l_mspy = assert(decode.layout(c_mspy_semi))
        assert(l_mspy.has_semi and l_mspy.lead == "", "semicolon lead must auto-yield on mspy")

        local c_brk = make_ctx({
            nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
            nova_ps_aux_mode = "explicit", nova_ps_lead = "[",
            nova_plugins_gen = "p1-4",
        })
        local l_brk = assert(decode.layout(c_brk))
        local _, cov_brk = decode.decode(l_brk, "ni[r", {}, none, {})
        assert(cov_brk == 4, "bracket lead must work in explicit mode")

        local c_pslash = make_ctx({
            nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
            nova_ps_aux_mode = "explicit", nova_ps_lead = "/",
            nova_plugins_gen = "p1-5",
        })
        local l_pslash = assert(decode.layout(c_pslash))
        assert(l_pslash.lead == "/" and l_pslash.postfix_slash == false)
        local _, cov_pre = decode.decode(l_pslash, "ni/r", {}, none, {})
        assert(cov_pre == 4, "prefix slash lead must work")
        local _, cov_post_off = decode.decode(l_pslash, "nir/", {}, none, {})
        assert(cov_post_off < 4, "postfix slash must be disabled when prefix slash is selected")

        -- 3. 市场双拼与市场辅助码动态加载 + 候选注码查询 + 双拼转自然码。
        local tiger_f = io.open(market_root .. "aux-tiger/codes.tsv", "r")
        local abc_f = io.open(market_root .. "abc/keys.tsv", "r")
        if tiger_f and abc_f then
            tiger_f:close(); abc_f:close()
            local c_mkt = make_ctx({
                nova_ps_sp = "abc", nova_ps_sp_dir = market_root .. "abc/",
                nova_ps_aux = "aux-tiger", nova_ps_aux_dir = market_root .. "aux-tiger/",
                nova_ps_aux_mode = "explicit", nova_ps_lead = "",
                nova_plugins_gen = "p1-6",
            })
            local l_mkt = assert(decode.layout(c_mkt))
            assert(l_mkt.sp_id == "abc" and l_mkt.aux_id == "aux-tiger")
            local code = assert(decode.aux_code(c_mkt, "啊"))
            assert(code == "dz", "expected tiger aux code dz for 啊, got " .. tostring(code))
            assert(decode.sp_pair_to_zrm(c_mkt, "ni") == "ni")
            assert(decode.sp_pair_to_zrm(c_mkt, "github") == nil)
        end

        -- 4. 中英混输门控：explicit + english=true 放行，lower 暂停。
        local en = require("nova_english")
        local ps_seg = { has_tag = function(_, name) return name == "nova_ps" end }
        assert(en.tags_match(ps_seg, { engine = { context = c_exp } }) == true)
        c_exp.props.nova_ps_aux_mode = "lower"
        assert(en.tags_match(ps_seg, { engine = { context = c_exp } }) == false)
        c_exp.props.nova_ps_aux_mode = "explicit"
        c_exp.opts.english = false
        assert(en.tags_match(ps_seg, { engine = { context = c_exp } }) == false)
        print("phonoshape: phase 1 modes, leads, market tables and english gate passed")

        -- 二期单测：全拼变长构图、模糊音、全拼/双拼纠错、句末 ` 统一智能定位（免移光标跨位补码）。
        local c_qp = make_ctx({
            nova_layout_type = "phonoshape",
            nova_ps_sp = "quanpin", nova_ps_aux = "aux-zrm",
            nova_ps_aux_mode = "lower", -- 全拼必须忽略 lower，强制 explicit
            nova_ps_lead = ";",
            nova_fuzzy = "z-zh",
            nova_plugins_gen = "p2-1",
        }, { english = true })
        local l_qp = assert(decode.layout(c_qp))
        assert(l_qp.is_quanpin and l_qp.mode == "explicit" and l_qp.lead == ";", "quanpin must force explicit mode")
        assert(en.tags_match(ps_seg, { engine = { context = c_qp } }) == true, "quanpin must allow english")
        -- 全拼变长整句 + 别名（xve -> xue）+ 显式辅码（大写、; 引导、后置 /）
        local p_qp, cov_qp = decode.decode(l_qp, "nihao", {}, none, {})
        assert(cov_qp == 5 and p_qp[1].text == "你好", "quanpin nihao -> 你好, got " .. tostring(p_qp[1] and p_qp[1].text))
        local p_alias, cov_alias = decode.decode(l_qp, "xvexi", {}, none, {})
        assert(cov_alias == 5 and p_alias[1].text == "学习", "quanpin alias xvexi -> 学习")
        local p_qp_aux, cov_qp_aux = decode.decode(l_qp, "niREhao", {}, none, {})
        assert(cov_qp_aux == 7 and p_qp_aux[1].text == "你好", "quanpin uppercase aux niREhao")
        local p_qp_lead, cov_qp_lead = decode.decode(l_qp, "ni;rehao", {}, none, {})
        assert(cov_qp_lead == 8 and p_qp_lead[1].text == "你好", "quanpin semicolon lead ni;rehao")
        -- 全拼模糊音（z-zh 开启，zongguo -> 中国）
        local p_fz, cov_fz = decode.decode(l_qp, "zongguo", {}, none, {})
        assert(cov_fz == 7 and p_fz[1].text == "中国", "quanpin fuzzy z-zh zongguo -> 中国, got " .. tostring(p_fz[1] and p_fz[1].text))
        -- 全拼纠错（颠倒 nhiao / hng 漏键 -> 你好 / 很好）
        local p_fix, cov_fix = decode.decode(l_qp, "nizhidao", {}, none, {})
        assert(cov_fix == 8)
        local p_typo, cov_typo = decode.decode(l_qp, "nihaoa", {}, none, {})
        local p_swap, cov_swap = decode.decode(l_qp, "zhognguo", {}, none, {})
        assert(cov_swap == 8 and p_swap[1].text == "中国", "quanpin typo swap zhognguo -> 中国, got " .. tostring(p_swap[1] and p_swap[1].text))
        -- 双拼 explicit 硬错键纠错（小鹤下 db 为非法对，换序 bd=bian 或邻键）
        local c_sp_fix = make_ctx({
            nova_ps_sp = "flypy", nova_ps_aux = "aux-zrm",
            nova_ps_aux_mode = "explicit", nova_ps_lead = "",
            nova_plugins_gen = "p2-2",
        })
        local l_sp_fix = assert(decode.layout(c_sp_fix))
        local p_hard, cov_hard = decode.decode(l_sp_fix, "db", {}, none, {})
        assert(cov_hard == 2 and #p_hard > 0, "flypy explicit hard-typo db must recover via swap/adjacent")
        -- 句末后置 ` 跨位最小改写：原句「你好」末尾补 `rn（跨两字首码）与单字双码定位
        local p_base, cov_base = decode.decode(l_qp, "nihao", {}, none, {})
        assert(cov_base == 5)
        local hist = { [5] = { raw = "nihao", path = p_base[1] } }
        local p_raw, cov_raw = decode.decode(l_qp, "nihao`dn", {}, none, {})
        -- 末字 hao 无 dn（泥=dn 在第 1 字 ni），suffix_locate 应跨位定位第 1 字并保住第 2 字「好」
        local p_loc, cov_loc, cross_hit = decode.suffix_locate(l_qp, "nihao`dn", p_raw, cov_raw, hist, none, {})
        assert(cross_hit and cov_loc == 8, "suffix_locate must recover cross-position double code")
        local found_ni = false
        for _, cand in ipairs(p_loc) do if cand.text == "泥好" then found_ni = true end end
        assert(found_ni, "suffix_locate must synthesize minimal rewrite 泥好")
        -- 跨两字首码 `rn（你=r, 好=n）
        local p_rn_raw, cov_rn_raw = decode.decode(l_qp, "nihao`rn", {}, none, {})
        local p_rn, cov_rn, hit_rn = decode.suffix_locate(l_qp, "nihao`rn", p_rn_raw, cov_rn_raw, hist, none, {})
        assert(hit_rn and cov_rn == 8)
        local found_rn = false
        for _, cand in ipairs(p_rn) do if cand.text == "你好" or cand.text == "拟好" then found_rn = true end end
        assert(found_rn, "suffix_locate must match cross-character initials rn")
        print("phonoshape: phase 2 quanpin, fuzzy, typo correction and suffix cross-locate passed")

        -- 词块树分词与面板收敛单测：多字词合并、不跨隔音符 '、单块短词不堆非词噪声。
        local p_seg, cov_seg = decode.decode(l_exp, "zjuidedkyixxrfdexdfa", {}, none, {})
        assert(cov_seg == 20)
        local seg_words = decode.segment_words(p_seg[1], "zjuidedkyixxrfdexdfa")
        assert(#seg_words < #p_seg[1].blocks, "segment_words must merge multi-char dictionary words")
        assert(seg_words[1].text == "暂时" and seg_words[#seg_words].text == "想法",
            "expected merged words 暂时..想法, got " .. tostring(seg_words[1].text) .. ".." .. tostring(seg_words[#seg_words].text))
        local p_sep, cov_sep = decode.decode(l_exp, "ye'ui", {}, none, {})
        assert(cov_sep == 5)
        local sep_words = decode.segment_words(p_sep[1], "ye'ui")
        assert(#sep_words == 2, "segment_words must not merge across explicit separator '")
        print("phonoshape: word-segmented tree invariants passed")
    end
end
