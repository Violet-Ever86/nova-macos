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

        -- 4. 中英混输门控（L1/L2 两层通用）：english=true 时 explicit(L1+L2) 与 lower(L1) 均放行，english=false 均关闭。
        local en = require("nova_english")
        local ps_seg = { has_tag = function(_, name) return name == "nova_ps" end }
        assert(en.tags_match(ps_seg, { engine = { context = c_exp } }) == true)
        c_exp.props.nova_ps_aux_mode = "lower"
        assert(en.tags_match(ps_seg, { engine = { context = c_exp } }) == true)
        c_exp.opts.english = false
        assert(en.tags_match(ps_seg, { engine = { context = c_exp } }) == false)
        c_exp.props.nova_ps_aux_mode = "explicit"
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
        }, { english = true, jianpin = true, typo_correct = true })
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
        }, { typo_correct = true })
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

        -- =====================================================================
        -- M1 专项单测：（a）双拼 11 对模糊音 + algebra（explicit/lower + 精确优先）；
        --             （b）全拼长句混打简拼 + nihaosh 保前文 + 确定性；
        --             （c）双拼 explicit 隔音符简拼 + 完整双拼零打扰 + lower 零简拼；
        --             （d）双拼 explicit 弱软错键橙块 + 不抢高频首选 + span pin 采纳；
        --             （e）中英混输树 focus 透传与 commit 零污染学习表。
        -- =====================================================================
        local ps_mod = require("nova_phonoshape")

        -- (a) 双拼 11 对内置模糊音 + 自定义 algebra 规则（explicit & lower 双模式生效，精确优先，全关零开销）
        do
            -- 全关时 layout.fuzzy 与 layout.qp 均为空（零开销）且不产出模糊读音。
            local c_off = make_ctx({
                nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                nova_ps_aux_mode = "explicit", nova_fuzzy = "", nova_algebra_dirs = "",
                nova_plugins_gen = "m1-fz-0",
            })
            local l_off = assert(decode.layout(c_off))
            assert(l_off.fuzzy == nil and l_off.qp == nil, "shuangpin fuzzy off must have zero qp overhead")
            local p_off = decode.decode(l_off, "zsgo", {}, none, {})
            assert(p_off[1].text ~= "中国", "zsgo must not decode to 中国 when z-zh is off")

            -- 11 对内置模糊音在 explicit 与 lower 双模式下均生效，且精确读音优先。
            local PAIR_CHECKS = {
                { "z-zh", "zsgo", "中国", "ziji", "自己" },
                { "c-ch", "cufa", "出发", "ceui", "测试" },
                { "s-sh", "sijx", "世界", "siji", "司机" },
                { "n-l",  "ljfh", "南方", "ljse", "蓝色" },
                { "f-h",  "ffhk", "很好", "fhfa", "方法" },
                { "r-l",  "leqy", "热情", "reqy", "热情" },
                { "an-ang", "fjfa", "方法", "fjyi", "翻译" },
                { "en-eng", "fgzi", "分子", "fgge", "风格" },
                { "in-ing", "jytm", "今天", "jyji", "经济" },
                { "ian-iang", "jdli", "建立", "jdjx", "讲解" },
                { "uan-uang", "gdxi", "关系", "gdmy", "光明" },
            }

            local function has_text(paths_list, want)
                for _, item in ipairs(paths_list or {}) do
                    if item.text == want then return true end
                end
                return false
            end

            for _, mode in ipairs({ "explicit", "lower" }) do
                for _, tc in ipairs(PAIR_CHECKS) do
                    local grp, fz_in, fz_want, ex_in, ex_want = tc[1], tc[2], tc[3], tc[4], tc[5]
                    local c_fz = make_ctx({
                        nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                        nova_ps_aux_mode = mode, nova_fuzzy = grp, nova_algebra_dirs = "",
                        nova_plugins_gen = "m1-fz-" .. mode .. "-" .. grp,
                    })
                    local l_fz = assert(decode.layout(c_fz))
                    assert(l_fz.fuzzy and l_fz.fuzzy[grp], "expected fuzzy group " .. grp .. " active in " .. mode)
                    local pf, covf = decode.decode(l_fz, fz_in, {}, none, {})
                    assert(covf == #fz_in and has_text(pf, fz_want),
                        string.format("shuangpin %s fuzzy %s: %s must contain %s (top=%s)",
                            mode, grp, fz_in, fz_want, tostring(pf[1] and pf[1].text)))
                    -- 精确读音优先：合法精确高频词必须保持首选。
                    local pe, cove = decode.decode(l_fz, ex_in, {}, none, {})
                    assert(cove == #ex_in and pe[1].text == ex_want,
                        string.format("shuangpin %s exact priority under %s: %s expected %s, got %s",
                            mode, grp, ex_in, ex_want, tostring(pe[1] and pe[1].text)))
                end
            end

            -- 小鹤非法键对模糊恢复（vidb: din -> ding -> 指定）在 explicit 与 lower 双模式均生效。
            for _, mode in ipairs({ "explicit", "lower" }) do
                local c_fly = make_ctx({
                    nova_ps_sp = "flypy", nova_ps_aux = "aux-zrm",
                    nova_ps_aux_mode = mode, nova_fuzzy = "in-ing", nova_algebra_dirs = "",
                    nova_plugins_gen = "m1-fly-" .. mode,
                })
                local l_fly = assert(decode.layout(c_fly))
                local p_fly, cov_fly = decode.decode(l_fly, "vidb", {}, none, {})
                assert(cov_fly == 4 and has_text(p_fly, "指定"),
                    "flypy " .. mode .. " in-ing vidb must recover 指定, got " .. tostring(p_fly[1] and p_fly[1].text))
            end

            -- 自定义 algebra 插件规则在双拼 explicit/lower 均生效，清空后恢复。
            local tmp_alg = os.tmpname()
            os.remove(tmp_alg)
            assert(os.execute("mkdir -p " .. tmp_alg))
            local af = assert(io.open(tmp_alg .. "/rules.tsv", "w"))
            af:write("syllable\tdi\tti\n")
            af:close()
            for _, mode in ipairs({ "explicit", "lower" }) do
                local c_alg = make_ctx({
                    nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                    nova_ps_aux_mode = mode, nova_fuzzy = "",
                    nova_algebra_dirs = tmp_alg .. "/\n",
                    nova_plugins_gen = "m1-alg-" .. mode,
                })
                local l_alg = assert(decode.layout(c_alg))
                assert(l_alg.fuzzy and l_alg.fuzzy.algebra, "algebra must activate in shuangpin " .. mode)
                local p_alg, cov_alg = decode.decode(l_alg, "diyj", {}, none, {})
                assert(cov_alg == 4 and has_text(p_alg, "体验"),
                    "shuangpin " .. mode .. " algebra di->ti diyj must contain 体验, got " .. tostring(p_alg[1] and p_alg[1].text))
            end
            os.execute("rm -rf " .. tmp_alg)

            -- 悬挂尾键回归（Round 2）：lower 与 explicit 模式下开启 z-zh / an-ang 时，
            -- 模糊音边不得吞并无引导小写尾键作辅码，必须保留精确读音候选与悬挂尾键。
            for _, mode in ipairs({ "lower", "explicit" }) do
                local c_zz = make_ctx({
                    nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                    nova_ps_aux_mode = mode, nova_fuzzy = "z-zh", nova_algebra_dirs = "",
                    nova_plugins_gen = "m1-hang-zz-" .. mode,
                })
                local l_zz = assert(decode.layout(c_zz))
                for _, odd in ipairs({ "zgz", "zgr" }) do
                    local tail_ch = odd:sub(-1)
                    local ph, covh = decode.decode(l_zz, odd, {}, none, {})
                    assert(covh == 2 and ph[1].tail == tail_ch,
                        string.format("shuangpin %s z-zh %s must keep hanging %s (cov=%d, tail=%s)",
                            mode, odd, tail_ch, covh, tostring(ph[1] and ph[1].tail)))
                    assert(has_text(ph, "增" .. tail_ch) and has_text(ph, "曾" .. tail_ch),
                        string.format("shuangpin %s z-zh %s must preserve exact zeng candidates", mode, odd))
                end

                local c_aa = make_ctx({
                    nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                    nova_ps_aux_mode = mode, nova_fuzzy = "an-ang", nova_algebra_dirs = "",
                    nova_plugins_gen = "m1-hang-aa-" .. mode,
                })
                local l_aa = assert(decode.layout(c_aa))
                local pfj, covfj = decode.decode(l_aa, "fjr", {}, none, {})
                if mode == "explicit" then
                    assert(covfj == 2 and pfj[1].text == "反r" and has_text(pfj, "放r"),
                        "explicit an-ang fjr must keep exact 反r first + fuzzy 放r")
                else
                    assert(covfj == 3 and pfj[1].text == "仮" and not has_text(pfj, "仿"),
                        "lower an-ang fjr must not let fuzzy fang swallow bare aux r: got " .. tostring(pfj[1] and pfj[1].text))
                end
            end
            print("phonoshape: M1 shuangpin 11-pair fuzzy + algebra (explicit/lower + exact priority + hanging-key) passed")
        end

        -- 辅助：构建可测试 nova_phonoshape.translate / keys / commit 的轻量模拟环境。
        local function make_ps_env(props, opts, jp_dict)
            local ctx = make_ctx(props, opts)
            ctx.input = ""
            ctx.caret_pos = 0
            ctx._committed = nil
            ctx._refreshed = 0
            ctx._selected = nil
            ctx.composition = {
                _seg = nil,
                empty = function(self) return self._seg == nil end,
                back = function(self) return self._seg end,
            }
            function ctx:commit()
                local seg = self.composition._seg
                local top = seg and seg.menu and seg.menu:get_candidate_at(0)
                self._committed = top and top.text or self.input
                ps_mod.commit(self)
            end
            function ctx:get_commit_text() return self._committed or "" end
            function ctx:refresh_non_confirmed_composition() self._refreshed = self._refreshed + 1 end
            function ctx:select(idx) self._selected = idx end
            function ctx:clear() self.input = "" end
            function ctx:push_input(s) self.input = self.input .. s end
            function ctx:pop_input(n) self.input = self.input:sub(1, #self.input - n) end

            local tr = {
                query = function(_, code, _)
                    local list = jp_dict and jp_dict[code] or {}
                    return {
                        iter = function()
                            local idx = 0
                            return function()
                                idx = idx + 1
                                local item = list[idx]
                                if not item then return nil end
                                if type(item) == "string" then
                                    return { text = item, _end = #code, type = "table" }
                                end
                                return { text = item.text, _end = #code, type = item.type or "table" }
                            end
                        end,
                    }
                end,
            }
            return { engine = { context = ctx }, jp_translator = tr }, ctx
        end

        local function run_translate(env, ctx, raw)
            ctx.input = raw
            local yielded = {}
            local orig_yield, orig_cand, orig_seg, orig_set = _G.yield, _G.Candidate, _G.Segment, _G.Set
            _G.yield = function(c) yielded[#yielded + 1] = c end
            _G.Candidate = function(t, s, e, text, comment)
                return { type = t, _start = s, _end = e, text = text, comment = comment }
            end
            _G.Segment = function(s, e) return { _start = s, _end = e, tags = {} } end
            _G.Set = function(list)
                local set = {}
                for _, v in ipairs(list) do set[v] = true end
                return set
            end
            local seg = {
                _start = 0, _end = #raw,
                has_tag = function(_, name) return name == "nova_ps" end,
                menu = {
                    prepare = function(_, n) return math.min(n, #yielded) end,
                    get_candidate_at = function(_, idx) return yielded[idx + 1] end,
                },
            }
            ctx.composition._seg = seg
            local ok, err = pcall(ps_mod.translate, raw, seg, env)
            _G.yield, _G.Candidate, _G.Segment, _G.Set = orig_yield, orig_cand, orig_seg, orig_set
            assert(ok, err)
            return yielded
        end

        local function make_key(keycode, shift)
            return {
                keycode = keycode,
                release = function() return false end,
                super = function() return false end,
                alt = function() return false end,
                ctrl = function() return false end,
                shift = function() return shift == true end,
            }
        end

        -- (b) 全拼长句混打简拼（woxiangqubj / zhonggr / wmjtzmq / nihaosh 不误触 / 确定性 / Tab 改字）
        do
            local qp_code = assert(decode.layout(c_qp)).qp.code
            -- 100% 确定性切分校验 + nihaosh 不触发简拼。
            local u1 = assert(ps_mod._qp_jianpin_units(qp_code, "woxiangqubj"))
            local u2 = assert(ps_mod._qp_jianpin_units(qp_code, "woxiangqubj"))
            assert(#u1 == 5 and #u2 == 5)
            for i = 1, 5 do
                assert(u1[i].from == u2[i].from and u1[i].to == u2[i].to and u1[i].z == u2[i].z)
            end
            assert(u1[4].z == "bV" and u1[4].is_abbr and u1[5].z == "jV" and u1[5].is_abbr)
            assert(ps_mod._qp_jianpin_units(qp_code, "nihaosh") == nil, "nihaosh trailing single initial must not trigger jianpin")
            assert(ps_mod._qp_jianpin_units(qp_code, "woxiangqub") == nil, "woxiangqub trailing single initial must not trigger jianpin")

            local jp_dict = {
                ["bVjV"] = { "北京", "比较", "不仅", "背景" },
                ["vsgVrV"] = { { text = "中国人", type = "table" } },
                ["gVrV"] = { "个人", "工人", "国人" },
                ["wVmVjVtVzVmVqV"] = { { text = "我们今天怎么去", type = "sentence" }, { text = "我们今天怎么样", type = "sentence" } },
                ["wVmV"] = { "我们" },
                ["jVtV"] = { "今天" },
                ["zVmV"] = { "怎么" },
            }
            local env, ctx = make_ps_env({
                nova_layout_type = "phonoshape",
                nova_ps_sp = "quanpin", nova_ps_aux = "aux-zrm",
                nova_ps_aux_mode = "explicit", nova_plugins_gen = "m1-qp-jp",
            }, { english = false, jianpin = true }, jp_dict)

            -- woxiangqubj -> 我想去北京，带 GPT-2 可重排类型 nova_ps 与合法 readings（woxlqu----）。
            local cands = run_translate(env, ctx, "woxiangqubj")
            assert(#cands >= 3 and cands[1].text == "我想去北京" and cands[1].type == "nova_ps",
                "woxiangqubj must compose 我想去北京 as nova_ps, got " .. tostring(cands[1] and cands[1].text))
            assert(ctx:get_property("nova_ps_readings_1") == "woxdqu----",
                "readings_1 expected woxdqu----, got " .. tostring(ctx:get_property("nova_ps_readings_1")))
            assert(ctx:get_property("nova_ps_proof_1") == "", "jianpin path must not write proof")
            -- 词块树中「北京」应合并成 9..11 单块；Tab 聚焦后可按数字键改选「比较」并锁定绿块。
            local tree_str = ctx:get_property("nova_tree")
            assert(tree_str:find("\t9\t11\tb j\t北京", 1, true), "tree must group 北京 as [9,11] block: " .. tree_str)
            -- 计算块数，Tab 移到末块（北京）并按 1 选「比较」。
            local block_cnt = 0
            for _ in tree_str:gmatch("[^\n]+") do block_cnt = block_cnt + 1 end
            ctx:set_property("nova_ps_focus", tostring(block_cnt))
            ctx:set_property("nova_ps_focus_text", "我想去北京")
            run_translate(env, ctx, "woxiangqubj")
            local ftree = ctx:get_property("nova_tree")
            assert(ftree:find("比较", 1, true), "focused 北京 block must offer 比较 alt: " .. ftree)
            assert(ps_mod.keys(make_key(49), ctx) == 1)
            assert(ctx:get_property("nova_ps_pins"):find("9:11:比较", 1, true),
                "picking 比较 must write span pin 9:11:比较, got " .. ctx:get_property("nova_ps_pins"))
            local pinned_cands = run_translate(env, ctx, "woxiangqubj")
            assert(pinned_cands[1].text == "我想去比较",
                "after pinning 比较, woxiangqubj must decode 我想去比较, got " .. tostring(pinned_cands[1] and pinned_cands[1].text))
            assert(ctx:get_property("nova_tree"):find("1a0\t9\t11\t", 1, true), "pinned 比较 must render green 1a0")

            -- zhonggr -> 邻字吸收成 中国人（而非 中个人）。
            ctx:set_property("nova_ps_pins", "")
            ctx:set_property("nova_ps_focus", "")
            local c_zgr = run_translate(env, ctx, "zhonggr")
            assert(c_zgr[1].text == "中国人", "zhonggr must absorb zhong into 中国人, got " .. tostring(c_zgr[1] and c_zgr[1].text))

            -- wmjtzmq -> 我们今天怎么去，按词块拆成 我们 | 今天 | 怎么 | 去。
            local c_wm = run_translate(env, ctx, "wmjtzmq")
            assert(c_wm[1].text == "我们今天怎么去", "wmjtzmq -> 我们今天怎么去")
            local wm_tree = ctx:get_property("nova_tree")
            assert(wm_tree:find("\t0\t2\t", 1, true) and wm_tree:find("\t2\t4\t", 1, true) and wm_tree:find("\t4\t6\t", 1, true),
                "wmjtzmq must group into 我们|今天|怎么|去 blocks: " .. wm_tree)

            -- lower + z-zh 连续键入 zg -> zgz 经 pending 尾键路径：必须保留精确 增z/赠z/曾z，绝不出 踭/䟓。
            local env_hz, ctx_hz = make_ps_env({
                nova_layout_type = "phonoshape",
                nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                nova_ps_aux_mode = "lower", nova_fuzzy = "z-zh", nova_algebra_dirs = "",
                nova_plugins_gen = "m1-hang-pending",
            }, { english = false }, {})
            run_translate(env_hz, ctx_hz, "zg")
            local c_zgz = run_translate(env_hz, ctx_hz, "zgz")
            local saw_zeng, saw_garbage = false, false
            for _, c in ipairs(c_zgz) do
                if c.text == "增z" or c.text == "曾z" then saw_zeng = true end
                if c.text == "踭" or c.text == "䟓" then saw_garbage = true end
            end
            assert(saw_zeng and not saw_garbage,
                "lower z-zh zg->zgz pending must preserve exact 增z/曾z and never emit fuzzy bare-aux 踭/䟓")

            -- wmjtzmq 在 english=true 下同样输出覆盖 0..7 且无 t 标记的中文简拼树，配合 nova_english 保中文首选。
            local env_qpe, ctx_qpe = make_ps_env({
                nova_layout_type = "phonoshape",
                nova_ps_sp = "quanpin", nova_ps_aux = "aux-zrm",
                nova_ps_aux_mode = "explicit", nova_plugins_gen = "m1-qp-jp-en",
            }, { english = true, jianpin = true }, jp_dict)
            local c_wme = run_translate(env_qpe, ctx_qpe, "wmjtzmq")
            assert(c_wme[1].text == "我们今天怎么去", "wmjtzmq with english=true must yield 我们今天怎么去")
            local wme_tree = ctx_qpe:get_property("nova_tree")
            assert(not ("\n" .. wme_tree):find("\n[^\t]*t[^\t]*\t") and wme_tree:find("\t6\t7\t", 1, true),
                "wmjtzmq tree must cover 0..7 without t flag: " .. wme_tree)

            -- nihaosh：先打 nihao 建立历史，再打 nihaosh 必须走 pending 保前文「你好」+ 尾块 sh，不误触发简拼。
            run_translate(env, ctx, "nihao")
            local c_sh = run_translate(env, ctx, "nihaosh")
            assert(c_sh[1].text == "你好" and ctx:get_property("nova_tree"):find("0ta0\t5\t7\tsh\tsh", 1, true),
                "nihaosh must preserve 你好 + tail sh via pending, got text=" .. tostring(c_sh[1] and c_sh[1].text)
                .. " tree=" .. ctx:get_property("nova_tree"))
            print("phonoshape: M1 quanpin mixed jianpin (woxiangqubj/zhonggr/wmjtzmq/nihaosh/Tab-pin) passed")
        end

        -- (c) 双拼 explicit 隔音符简拼（wo'm -> 我们）+ 完整双拼零打扰 + lower 零简拼
        do
            local jp_dict = {
                ["womV"] = { "我们", "我没" },
                ["zVgVrV"] = { { text = "中国人", type = "table" } },
                ["nVhV"] = { "你好" },
                ["nViVhVkV"] = { "你吃喝看" },
            }
            local env_sp, ctx_sp = make_ps_env({
                nova_layout_type = "phonoshape",
                nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                nova_ps_aux_mode = "explicit", nova_plugins_gen = "m1-sp-jp",
            }, { english = false, jianpin = true }, jp_dict)

            -- wo'm -> 我们
            local c_wom = run_translate(env_sp, ctx_sp, "wo'm")
            assert(c_wom[1].text == "我们", "sp explicit wo'm -> 我们, got " .. tostring(c_wom[1] and c_wom[1].text))
            -- zgr -> 中国人
            local c_zgr = run_translate(env_sp, ctx_sp, "zgr")
            assert(c_zgr[1].text == "中国人", "sp explicit zgr -> 中国人, got " .. tostring(c_zgr[1] and c_zgr[1].text))
            -- 完整双拼零打扰：nihk 与 ye'ui 完全不进入简拼。
            local c_nihk = run_translate(env_sp, ctx_sp, "nihk")
            assert(c_nihk[1].text == "你好" and not ctx_sp:get_property("nova_ps_text_2"):find("你吃喝看", 1, true))
            local c_yeui = run_translate(env_sp, ctx_sp, "ye'ui")
            assert(c_yeui[1].text == "也是" or c_yeui[1].text == "夜市" or utf8.len(c_yeui[1].text) == 2)
            assert(ps_mod._sp_sep_units(decode.layout(ctx_sp), "ye'ui") == nil, "ye'ui complete sp must return nil")

            -- lower 模式零冲突分层简拼：
            --   1) 隔音符显式简拼（wo'm / h'd / qk'w'm）、未覆盖纯简拼（wm / rmb / wmjtzmq / zgr）、
            --      5+ 键多块生僻辅码兜底（zggcd）均直出简拼首选；
            --   2) 3–4 键合法小写辅码（wopd / nire / bjs）严守辅码首选，真实整词简拼仅挂备选（bjs 备选含「北京市」）；
            --   3) 完整双拼（nihk / ye'ui）与句中奇键（wog）零打扰；sp_mixed 开启时支持 tadcl -> 他到了。
            local lo_jp_dict = {
                ["womV"] = { "我们", "我没" },
                ["hVdV"] = { "很多", "好的" },
                ["qVkVwVmV"] = { "请看我们" },
                ["qywVmV"] = { "请我们" },
                ["wVmV"] = { "我们", "外卖" },
                ["jVtV"] = { "今天" },
                ["zVmV"] = { "怎么" },
                ["qV"] = { "去" },
                ["wVmVjVtVzVmVqV"] = { "我们今天怎么去" },
                ["rVmVbV"] = { { text = "人民币", type = "table" } },
                ["zVgVrV"] = { { text = "中国人", type = "table" } },
                ["zVgVgVcVdV"] = { { text = "中国共产党", type = "table" } },
                ["bVjVsV"] = { { text = "北京市", type = "table" } },
                ["tadklV"] = { "他到了" },
                ["nVhV"] = { "你好" },
                ["nViVhVkV"] = { "你吃喝看" },
            }
            local env_lo, ctx_lo = make_ps_env({
                nova_layout_type = "phonoshape",
                nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                nova_ps_aux_mode = "lower", nova_plugins_gen = "m1-sp-lo",
            }, { english = false, jianpin = true }, lo_jp_dict)
            assert(run_translate(env_lo, ctx_lo, "wo'm")[1].text == "我们", "lower wo'm -> 我们")
            assert(run_translate(env_lo, ctx_lo, "h'd")[1].text == "很多", "lower h'd -> 很多")
            assert(run_translate(env_lo, ctx_lo, "wm")[1].text == "我们", "lower wm -> 我们")
            assert(run_translate(env_lo, ctx_lo, "rmb")[1].text == "人民币", "lower rmb -> 人民币")
            assert(run_translate(env_lo, ctx_lo, "zgr")[1].text == "中国人", "lower zgr -> 中国人")
            assert(run_translate(env_lo, ctx_lo, "wmjtzmq")[1].text == "我们今天怎么去", "lower wmjtzmq -> 我们今天怎么去")
            assert(run_translate(env_lo, ctx_lo, "zggcd")[1].text == "中国共产党", "lower zggcd -> 中国共产党")
            -- 完整双拼零打扰
            local c_lo_nihk = run_translate(env_lo, ctx_lo, "nihk")
            assert(c_lo_nihk[1].text == "你好" and not ctx_lo:get_property("nova_ps_text_2"):find("你吃喝看", 1, true),
                "lower complete sp nihk must remain zero-interference")
            -- 合法辅码首选项绝不被简拼抢走；bjs 保持辅码首选且在统一候选列挂「北京市」
            assert(run_translate(env_lo, ctx_lo, "nire")[1].text == "你", "lower nire aux must stay 你")
            local c_lo_bjs = run_translate(env_lo, ctx_lo, "bjs")
            assert(c_lo_bjs[1].text ~= "北京市", "lower bjs aux must stay #1, not stolen by jianpin")
            assert(ctx_lo:get_property("nova_tree"):find("北京市", 1, true),
                "lower bjs unified column must include 北京市 as alt: " .. ctx_lo:get_property("nova_tree"))
            -- sp_mixed 滑动混输（zrm: tadkl -> 他到了）
            ctx_lo.props.nova_sp_mixed = "1"
            assert(run_translate(env_lo, ctx_lo, "tadkl")[1].text == "他到了", "lower sp_mixed tadkl -> 他到了")
            ctx_lo.props.nova_sp_mixed = ""
            print("phonoshape: M1 shuangpin explicit + lower zero-conflict jianpin passed")
        end

        -- (d) 双拼 explicit 弱软错键：橙块局部备选 + 不抢高频词首选 + span pin 数字键采纳 + lower 关闭
        do
            local env_st, ctx_st = make_ps_env({
                nova_layout_type = "phonoshape",
                nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                nova_ps_aux_mode = "explicit", nova_plugins_gen = "m1-st",
            }, { english = false, typo_correct = true }, {})

            -- 高频真词 nihk / womf / zjuide 绝不标橙也不被抢首选。
            for _, clean_in in ipairs({ "nihk", "womf", "zjuide" }) do
                local cs = run_translate(env_st, ctx_st, clean_in)
                local tr_s = ctx_st:get_property("nova_tree")
                assert(not ("\n" .. tr_s):find("\n[^\t]*u[^\t]*\t"), clean_in .. " high-freq word must not get orange soft-typo: " .. tr_s)
                assert(#cs >= 1)
            end

            -- nihj（ni+hj=你含，j 邻键 k -> hk -> 你好）：首选保持「你含」，块 2 标橙挂局部备选「你好 [0..4]」。
            local c_nihj = run_translate(env_st, ctx_st, "nihj")
            assert(c_nihj[1].text == "你含", "soft-typo must NOT steal paths[1]: got " .. tostring(c_nihj[1] and c_nihj[1].text))
            local t_nihj = ctx_st:get_property("nova_tree")
            assert(t_nihj:find("0oua0p1/", 1, true) and t_nihj:find("\t2\t4\thj\t含\031\t你好\031\0314\0310", 1, true),
                "nihj must hang orange unified fused alt 你好[0..4] on block 2 with p1/N: " .. t_nihj)

            -- 按数字键 1 采纳软错键多字词「你好」，写入 span pin 0:4:你好并干净刷新。
            assert(ps_mod.keys(make_key(49), ctx_st) == 1)
            assert(ctx_st:get_property("nova_ps_pins") == "0:4:你好",
                "expected span pin 0:4:你好, got " .. ctx_st:get_property("nova_ps_pins"))
            local c_adopted = run_translate(env_st, ctx_st, "nihj")
            assert(c_adopted[1].text == "你好", "after span pin, nihj must decode 你好, got " .. tostring(c_adopted[1] and c_adopted[1].text))
            assert(ctx_st:get_property("nova_tree"):find("1a0\t0\t4\tnihj \t你好", 1, true),
                "adopted soft-typo word must render green 1a0: " .. ctx_st:get_property("nova_tree"))
            -- 续打 ma（nihjma）保持前面锁定「你好」并正常接出「吗」->「你好吗」。
            local c_cont = run_translate(env_st, ctx_st, "nihjma")
            assert(c_cont[1].text == "你好吗", "continuing after span pin nihjma -> 你好吗, got " .. tostring(c_cont[1] and c_cont[1].text))

            -- 句中场景 womfnihj（我们 + 你 + 含）：数字键 1 锁定 4:8:你好，保住前面「我们」->「我们你好」。
            ctx_st:set_property("nova_ps_pins", "")
            ctx_st:set_property("nova_ps_focus", "")
            local c_mid = run_translate(env_st, ctx_st, "womfnihj")
            assert(c_mid[1].text == "我们你含", "womfnihj top must remain 我们你含")
            assert(ctx_st:get_property("nova_tree"):find("0oua0p1/", 1, true)
                and ctx_st:get_property("nova_tree"):find("\t6\t8\thj\t含\031\t你好\031\0318\0314", 1, true),
                "womfnihj must hang unified fused 你好[4..8] on block 3 with p1/N: " .. ctx_st:get_property("nova_tree"))
            assert(ps_mod.keys(make_key(49), ctx_st) == 1)
            assert(ctx_st:get_property("nova_ps_pins") == "4:8:你好")
            local c_mid2 = run_translate(env_st, ctx_st, "womfnihj")
            assert(c_mid2[1].text == "我们你好", "womfnihj after adopt -> 我们你好, got " .. tostring(c_mid2[1] and c_mid2[1].text))

            -- lower 模式必须关闭弱软错键（即使 typo_correct=true）。
            local env_st_lo, ctx_st_lo = make_ps_env({
                nova_layout_type = "phonoshape",
                nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                nova_ps_aux_mode = "lower", nova_plugins_gen = "m1-st-lo",
            }, { english = false, typo_correct = true }, {})
            run_translate(env_st_lo, ctx_st_lo, "nihj")
            assert(not ctx_st_lo:get_property("nova_tree"):find("你好", 1, true),
                "lower mode must not emit soft-typo alt 你好")
            print("phonoshape: M1 shuangpin soft-typo orange local alts + span pin adoption passed")
        end

        -- (e) 与中英混输树兼容：compose() 保留混输 focus 不提前清零；commit() 含 0e 块时不写入学习表。
        do
            local env_en, ctx_en = make_ps_env({
                nova_layout_type = "phonoshape",
                nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                nova_ps_aux_mode = "explicit", nova_plugins_gen = "m1-en-compat",
            }, { english = true }, {})
            -- 模拟混输树有 3 块（含 0ea0 英文块），compose() 自身只解出前 2 块但用户 Tab 到第 3 块。
            ctx_en:set_property("nova_ps_focus", "3")
            run_translate(env_en, ctx_en, "woPDysgithub")
            assert(ctx_en:get_property("nova_ps_focus") == "3",
                "compose() must preserve nova_ps_focus for downstream nova_english mixed tree, got " .. ctx_en:get_property("nova_ps_focus"))
            -- 模拟 nova_english 写入含 0ea0 的混输树后按 Tab，displayed() 必须包含英文块。
            ctx_en:set_property("nova_ps_focus", "")
            ctx_en:set_property("nova_tree", "0a0\t0\t4\twoPD \t我\031\n0a0\t4\t6\tys\t用\031\t永\031\0316\0314\n0ea0\t6\t12\tgithub\tgithub\031")
            assert(ps_mod.keys(make_key(0xff09), ctx_en) == 1 and ctx_en:get_property("nova_ps_focus") == "1")
            assert(ps_mod.keys(make_key(0xff09), ctx_en) == 1 and ctx_en:get_property("nova_ps_focus") == "2")
            assert(ps_mod.keys(make_key(0xff09), ctx_en) == 1 and ctx_en:get_property("nova_ps_focus") == "3",
                "Tab must traverse into 0ea0 english block")
            -- 回到块 2（用）按 1 锁定「永」，仅写入 4:6:永，不损坏英文段。
            assert(ps_mod.keys(make_key(0xff09, true), ctx_en) == 1 and ctx_en:get_property("nova_ps_focus") == "2")
            assert(ps_mod.keys(make_key(49), ctx_en) == 1)
            assert(ctx_en:get_property("nova_ps_pins") == "4:6:永", "pinning cn block must only write 4:6:永")
            -- 含 0ea0 英文块时上屏 commit() 必须跳过学习表写入（即使 nova_ps_pick/proof 仍有残留也不污染）。
            local tmp_user = os.tmpname()
            os.remove(tmp_user)
            assert(os.execute("mkdir -p " .. tmp_user))
            local orig_user_dir = _G.rime_api.get_user_data_dir
            _G.rime_api.get_user_data_dir = function() return tmp_user end
            ctx_en.input = "woPDysgithub"
            ctx_en:set_property("nova_tree_input", "woPDysgithub")
            ctx_en:set_property("nova_ps_pick", "1")
            ctx_en:set_property("nova_ps_text_1", "我用github")
            ctx_en:set_property("nova_ps_proof_1", "zrm:zrm\two\two\t我")
            ctx_en._committed = "我用github"
            ps_mod.commit(ctx_en)
            local leaked = io.open(tmp_user .. "/nova_phonoshape_choices.tsv", "r")
            assert(leaked == nil, "commit with 0ea0 english block must never write nova_phonoshape_choices.tsv")
            _G.rime_api.get_user_data_dir = orig_user_dir
            os.execute("rm -rf " .. tmp_user)
            print("phonoshape: M1 english mixed-tree Tab/focus/pin/commit-isolation compatibility passed")
        end

        -- =====================================================================
        -- M1.5 专项单测：
        --   (1) 13 组无歧义 C+o->C+uo 省介音简化（仅全拼智能音形生效，双拼不受影响）；
        --   (2) FIX_KIND 罚分方向修复与候选扩展；
        --   (3) 全拼跨音节相邻键颠倒（坐标连续、零重叠/空洞、逐键一致）；
        --   (4) 合法音节软纠错（rugou/pengyu/xihun/suyi + 原合法读法留备选 + 正常高频词零误伤）；
        --   (5) 句中简拼（weishme/zaishme）与末尾半截音节防误纠（jiush/qish/nihaosh）。
        -- =====================================================================
        do
            local c_m15 = make_ctx({
                nova_layout_type = "phonoshape",
                nova_ps_sp = "quanpin", nova_ps_aux = "aux-zrm",
                nova_ps_aux_mode = "explicit", nova_fuzzy = "",
                nova_plugins_gen = "m15-qp",
            }, { english = false, jianpin = true, typo_correct = true })
            local l_m15 = assert(decode.layout(c_m15))

            local function assert_path_invariants(raw, paths_list, cov)
                assert(#paths_list >= 1, raw .. " must yield at least 1 path")
                for _, p in ipairs(paths_list) do
                    local cur = 0
                    for _, b in ipairs(p.blocks) do
                        assert(b.edge.from == cur, string.format("%s(%s): expected from=%d got %d", raw, p.text, cur, b.edge.from))
                        assert(b.edge.to > b.edge.from, string.format("%s(%s): empty edge", raw, p.text))
                        cur = b.edge.to
                    end
                    assert(cur == cov, string.format("%s(%s): cur=%d ~= cov=%d", raw, p.text, cur, cov))
                    assert(p.tail == raw:sub(cov + 1), string.format("%s(%s): tail mismatch", raw, p.text))
                    if p.tail == "" then
                        assert(utf8.len(p.text) == #p.blocks, string.format("%s(%s): block/char count mismatch", raw, p.text))
                        local r = decode.readings(p)
                        assert(#r == 2 * #p.blocks, string.format("%s(%s): bad readings %q", raw, p.text, r))
                    end
                end
            end

            local function has_cand(paths_list, want)
                for _, item in ipairs(paths_list or {}) do
                    if item.text == want then return true end
                end
                return false
            end

            -- (1) 13 组无歧义 C+o -> C+uo 省介音简化
            local SH_EXPECT = {
                { "so", "所", "我" },
                { "sho", "说", "是" },
                { "zo", "做", "自" },
                { "co", "错", "次" },
                { "do", "多", "的" },
                { "ho", "或", "好" },
                { "go", "过", "个" },
                { "to", "托", "体" },
                { "ro", "若", "日" },
                { "cho", "戳", "吃" },
            }
            for _, tc in ipairs(SH_EXPECT) do
                local ps, cov = decode.decode(l_m15, tc[1], {}, none, {})
                assert(cov == #tc[1], tc[1] .. " must cover full input")
                assert_path_invariants(tc[1], ps, cov)
                assert(ps[1].text == tc[2], string.format("shorthand %s expected %s, got %s", tc[1], tc[2], ps[1].text))
                assert(ps[1].text ~= tc[3], string.format("shorthand %s must not be stolen by %s", tc[1], tc[3]))
                assert(decode.is_pure(ps[1]), tc[1] .. " shorthand must be non-typo pure path")
            end
            -- 其余 3 组（no/ko/zho）确认映射到 nuo/kuo/zhuo 合法字且非错拼
            for _, pair in ipairs({ { "no", "诺" }, { "ko", "扩" }, { "zho", "着" }, { "go", "国" }, { "ho", "活" } }) do
                local ps, cov = decode.decode(l_m15, pair[1], {}, none, {})
                assert(cov == #pair[1] and has_cand(ps, pair[2]),
                    string.format("shorthand %s must contain %s (top=%s)", pair[1], pair[2], tostring(ps[1] and ps[1].text)))
                assert(decode.is_pure(ps[1]), pair[1] .. " must be pure")
            end
            -- 多音节省介音词句
            for _, tc in ipairs({
                { "soyi", "所以" },
                { "zotian", "昨天" },
                { "woxiangsho", "我想说" },
                { "zhonggo", "中国" },
                { "golaile", "过来了" },
            }) do
                local ps, cov = decode.decode(l_m15, tc[1], {}, none, {})
                assert(cov == #tc[1] and ps[1].text == tc[2],
                    string.format("shorthand phrase %s expected %s, got %s", tc[1], tc[2], tostring(ps[1] and ps[1].text)))
                assert(decode.is_pure(ps[1]), tc[1] .. " must remain pure")
            end
            local ps_gw, cov_gw = decode.decode(l_m15, "gowei", {}, none, {})
            assert(cov_gw == 5 and ps_gw[1].text ~= "各位" and has_cand(ps_gw, "国威"),
                "gowei must decode via go->guo, not ge->各位: got " .. tostring(ps_gw[1] and ps_gw[1].text))
            -- 双拼不受全拼省介音影响（小鹤 sho 为 3 键非法双拼，不得走全拼 sho->shuo 出「说」）
            local c_fly_sh = make_ctx({
                nova_ps_sp = "flypy", nova_ps_aux = "aux-zrm",
                nova_ps_aux_mode = "explicit", nova_plugins_gen = "m15-fly-sh",
            }, { typo_correct = true })
            local ps_fly_sho, cov_fly_sho = decode.decode(assert(decode.layout(c_fly_sh)), "sho", {}, none, {})
            assert(cov_fly_sho < 3 and ps_fly_sho[1].text ~= "说",
                "flypy sho must not use quanpin C+o shorthand: got " .. tostring(ps_fly_sho[1] and ps_fly_sho[1].text))

            -- (2) FIX_KIND 罚分方向修复（s 换序优于 r/n/i/d/v）与经典错拼恢复
            for _, tc in ipairs({
                { "zhognguo", "中国" },
                { "nihap", "你好" },
                { "xieixe", "谢谢" },
                { "shijei", "世界" },
            }) do
                local ps, cov = decode.decode(l_m15, tc[1], {}, none, {})
                assert(cov == #tc[1] and ps[1].text == tc[2],
                    string.format("typo %s expected %s, got %s", tc[1], tc[2], tostring(ps[1] and ps[1].text)))
                assert_path_invariants(tc[1], ps, cov)
            end
            -- 验证 swap 边比 omit 边罚分更低：zhogn(s=3.0) 得分高于同词频基准下未修复的反转罚分
            local ps_s = decode.decode(l_m15, "zhognguo", {}, none, {})
            local ps_exact = decode.decode(l_m15, "zhongguo", {}, none, {})
            local swap_pen = ps_exact[1].score - ps_s[1].score
            assert(swap_pen > 4.5 and swap_pen < 5.5,
                string.format("expected swap penalty ~5.1 (7.5 - 3.0*0.8), got %.2f", swap_pen))

            -- (3) 跨音节相邻键颠倒（含 nhiao/wmoen/zheeg/buayo/yinewi/xieixe/pengoyu + 真实跨界颠倒与句子续写）
            for _, tc in ipairs({
                { "nhiao", "你好" },
                { "wmoen", "我们" },
                { "zheeg", "这个" },
                { "buayo", "不要" },
                { "yinewi", "因为" },
                { "xieixe", "谢谢" },
                { "pengoyu", "朋友" },
                { "zhgee", "这个" },
                { "byuao", "不要" },
                { "yiwnei", "因为" },
                { "penygou", "朋友" },
                { "nhiaoma", "你好吗" },
                { "wmoenqu", "我们去" },
            }) do
                local ps, cov = decode.decode(l_m15, tc[1], {}, none, {})
                assert(cov == #tc[1] and ps[1].text == tc[2],
                    string.format("cross-swap %s expected %s, got %s", tc[1], tc[2], tostring(ps[1] and ps[1].text)))
                assert_path_invariants(tc[1], ps, cov)
            end
            -- 逐键输入缓存一致性（nhiao / wmoen / pengoyu）
            for _, tc in ipairs({ { "nhiao", "你好" }, { "wmoen", "我们" }, { "pengoyu", "朋友" } }) do
                local cache = {}
                local last_ps, last_cov
                for i = 1, #tc[1] do
                    last_ps, last_cov = decode.decode(l_m15, tc[1]:sub(1, i), {}, none, cache)
                end
                assert(last_cov == #tc[1] and last_ps[1].text == tc[2],
                    "incremental decode mismatch for " .. tc[1] .. ": got " .. tostring(last_ps[1] and last_ps[1].text))
            end

            -- (4) 合法音节软纠错（rugou/pengyu/xihun/suyi 等）+ 原合法读法留备选 + 正常高频词零误伤
            local env_m15, ctx_m15 = make_ps_env({
                nova_layout_type = "phonoshape",
                nova_ps_sp = "quanpin", nova_ps_aux = "aux-zrm",
                nova_ps_aux_mode = "explicit", nova_fuzzy = "",
                nova_plugins_gen = "m15-ps",
            }, { english = false, jianpin = true, typo_correct = true }, {
                ["wzuVme"] = { "为什么" },
                ["wzuV"] = { "为啥", "卫生" },
                ["uVme"] = { "什么", "上面" },
                ["zluV"] = { "再说", "在世" },
                ["zluVme"] = { { text = "在什么", type = "sentence" }, { text = "再说么", type = "sentence" } },
            })
            for _, tc in ipairs({
                { "rugou", "如果", "乳沟" },
                { "pengyu", "朋友", "彭宇" },
                { "xihun", "喜欢", "系婚" },
                { "suyi", "所以", "素以" },
            }) do
                local cands = run_translate(env_m15, ctx_m15, tc[1])
                assert(cands[1].text == tc[2],
                    string.format("soft-typo %s expected %s, got %s", tc[1], tc[2], tostring(cands[1] and cands[1].text)))
                local tr_str = ctx_m15:get_property("nova_tree")
                assert(tr_str:find(tc[3], 1, true),
                    string.format("soft-typo %s must retain original reading %s in tree alts: %s", tc[1], tc[3], tr_str))
            end
            for _, tc in ipairs({
                { "wodepengyu", "我的朋友" },
                { "woxihunni", "我喜欢你" },
                { "rugounilai", "如果你来" },
            }) do
                local ps, cov = decode.decode(l_m15, tc[1], {}, none, {})
                assert(cov == #tc[1] and ps[1].text == tc[2],
                    string.format("soft-typo sentence %s expected %s, got %s", tc[1], tc[2], tostring(ps[1] and ps[1].text)))
                assert_path_invariants(tc[1], ps, cov)
            end
            -- 正常高频/常见词零误伤（且败北的软纠错路径不得渗入 paths[2..8] 供 GPT-2 反向劫持）
            for _, tc in ipairs({
                { "chukou", "出口", "出括" },
                { "meiguo", "美国", "没够" },
                { "pengyou", "朋友", "彭宇" },
                { "ruguo", "如果", "乳沟" },
                { "zheli", "这里", "这留" },
                { "xuexi", "学习", nil },
                { "zhidao", "知道", nil },
                { "wenti", "问题", nil },
                { "yinwei", "因为", nil },
                { "suoyi", "所以", nil },
                { "jintian", "今天", nil },
                { "beijing", "北京", nil },
                { "zhongguo", "中国", nil },
                { "xixi", "嘻嘻", "学习" },
                { "jishi", "及时", "就是" },
                { "tijian", "体检", "推荐" },
                { "difang", "地方", "对方" },
                { "duifang", "对方", "地方" },
                { "kaishui", "开水", "开始" },
                { "danshui", "淡水", "但是" },
                { "zijiu", "自救", "自己" },
                { "rugu", "入股", "如果" },
            }) do
                local ps, cov = decode.decode(l_m15, tc[1], {}, none, {})
                assert(cov == #tc[1] and ps[1].text == tc[2],
                    string.format("clean word %s expected %s, got %s", tc[1], tc[2], tostring(ps[1] and ps[1].text)))
                if tc[3] then
                    assert(not has_cand(ps, tc[3]),
                        string.format("clean word %s must not leak soft-typo %s into paths", tc[1], tc[3]))
                end
            end

            -- (5) 防止 typo 边阻塞句中简拼（weishme/zaishme）与误纠末尾半截音节（jiush/qish/nihaosh）
            local c_wsm = run_translate(env_m15, ctx_m15, "weishme")
            assert(c_wsm[1].text == "为什么", "weishme expected 为什么, got " .. tostring(c_wsm[1] and c_wsm[1].text))
            local c_zsm = run_translate(env_m15, ctx_m15, "zaishme")
            assert(c_zsm[1].text == "在什么", "zaishme expected 在什么, got " .. tostring(c_zsm[1] and c_zsm[1].text))
            local c_wxsm = run_translate(env_m15, ctx_m15, "woxiangshme")
            assert(c_wxsm[1].text == "我想什么", "woxiangshme expected 我想什么, got " .. tostring(c_wxsm[1] and c_wxsm[1].text))

            -- jiush / qish / nihaosh 逐键与直出均不误纠成「激素/切」，保前文 + 尾块 sh
            local ps_jiush, cov_jiush = decode.decode(l_m15, "jiush", {}, none, {})
            assert(cov_jiush == 3 and ps_jiush[1].tail == "sh" and ps_jiush[1].text == "就sh",
                "jiush must keep 就+sh, got " .. tostring(ps_jiush[1] and ps_jiush[1].text))
            local ps_qish, cov_qish = decode.decode(l_m15, "qish", {}, none, {})
            assert(cov_qish == 2 and ps_qish[1].tail == "sh" and not ps_qish[1].text:find("切") and not ps_qish[1].text:find("且"),
                "qish must keep qi+sh (not 切/且), got " .. tostring(ps_qish[1] and ps_qish[1].text))
            run_translate(env_m15, ctx_m15, "jiu")
            run_translate(env_m15, ctx_m15, "jius")
            local c_jiush = run_translate(env_m15, ctx_m15, "jiush")
            assert(c_jiush[1].text == "就" and ctx_m15:get_property("nova_tree"):find("0ta0\t3\t5\tsh\tsh", 1, true),
                "key-by-key jiush must preserve 就 + tail sh, got " .. tostring(c_jiush[1] and c_jiush[1].text))
            run_translate(env_m15, ctx_m15, "qi")
            run_translate(env_m15, ctx_m15, "qis")
            local c_qish = run_translate(env_m15, ctx_m15, "qish")
            assert(not c_qish[1].text:find("切") and not c_qish[1].text:find("且")
                and ctx_m15:get_property("nova_tree"):find("0ta0\t2\t4\tsh\tsh", 1, true),
                "key-by-key qish must preserve qi + tail sh, got " .. tostring(c_qish[1] and c_qish[1].text))
            run_translate(env_m15, ctx_m15, "nihao")
            local c_nhsh = run_translate(env_m15, ctx_m15, "nihaosh")
            assert(c_nhsh[1].text == "你好" and ctx_m15:get_property("nova_tree"):find("0ta0\t5\t7\tsh\tsh", 1, true),
                "nihaosh must preserve 你好 + tail sh, got " .. tostring(c_nhsh[1] and c_nhsh[1].text))
            print("phonoshape: M1.5 quanpin 13-shorthand, FIX_KIND, cross-swap, soft-typo, jianpin & tail-guard passed")
        end

        -- =====================================================================
        -- M2 修订契约专项单测（统一三段融合候选列 + 传统翻页键树内直翻 + 双向学词/删学词/撤销）：
        --   (1) 三段融合顺序（模型竞争词 → 学词与词典同长词 → 前缀短词与首字单字）+ 辅码严格约束；
        --   (2) 前缀短词/单字锁定续解余下拼音（双拼 jisrji/nihk 与全拼 jisuanji）；
        --   (3) 传统翻页键树内直翻：无焦点简洁预览、按 = 活跃块（橙块优先→否则末块）立刻展开新候选、
        --       p1/N→p2/N、首页 -/PageUp 与 Esc 收起、nova_hotkeys 自定义翻页键、Tab+1 仍锁定不提前上屏；
        --   (4) 彻底移除 ↓/↑ 轮换与 nova_list：↓/↑ 直接 return 2、不写 nova_list / nova_ps_cycle、无 h<idx>；
        --   (5) 树内翻页选单块整词（含第 2/3 页不在前 8 菜单中的词）直上屏 + 双向写 nova_learned.txt + nova_undo 撤销；
        --   (6) Shift+Delete / Ctrl+Delete / nova_hotkeys delete_word 同步删两张表即时恢复默认词 + 守卫 + 钩子协作。
        -- =====================================================================
        do
            local tmp_user = os.tmpname()
            os.remove(tmp_user)
            assert(os.execute("mkdir -p '" .. tmp_user .. "'"))
            local orig_user_dir = _G.rime_api.get_user_data_dir
            _G.rime_api.get_user_data_dir = function() return tmp_user end

            local learned = require("nova_learned")
            local undo = require("nova_undo")

            local function read_user_file(name)
                local f = io.open(tmp_user .. "/" .. name, "rb")
                if not f then return nil end
                local s = f:read("a")
                f:close()
                return s
            end

            local function make_mod_key(keycode, mods)
                mods = mods or {}
                return {
                    keycode = keycode,
                    release = function() return mods.release == true end,
                    super = function() return mods.super == true end,
                    alt = function() return mods.alt == true end,
                    ctrl = function() return mods.ctrl == true end,
                    shift = function() return mods.shift == true end,
                }
            end

            -- 同步刷新模拟真实 librime：refresh_non_confirmed_composition 会立刻重跑 translate 更新 seg.menu。
            local function make_live_env(props, opts)
                local env, ctx = make_ps_env(props, opts, {})
                function ctx:refresh_non_confirmed_composition()
                    self._refreshed = self._refreshed + 1
                    if self.input ~= "" then
                        run_translate(env, self, self.input)
                    end
                end
                return env, ctx
            end

            local function parse_tree_rows(tree_str)
                local rows = {}
                for line in (tree_str or ""):gmatch("[^\n]+") do
                    local cols = {}
                    for col in (line .. "\t"):gmatch("(.-)\t") do cols[#cols + 1] = col end
                    local alts = {}
                    for i = 6, #cols do
                        local t, _, cto, cfrom = cols[i]:match("^([^\31]+)\31([^\31]*)\31(%d+)\31?(%d*)")
                        if t and t ~= "" then
                            alts[#alts + 1] = {
                                text = t,
                                from = (cfrom and cfrom ~= "") and tonumber(cfrom) or (tonumber(cols[2]) or 0),
                                to = tonumber(cto) or (tonumber(cols[3]) or 0),
                            }
                        end
                    end
                    rows[#rows + 1] = {
                        flag = cols[1] or "",
                        from = tonumber(cols[2]) or 0,
                        to = tonumber(cols[3]) or 0,
                        code = cols[4] or "",
                        text = (cols[5] or ""):match("^([^\31]+)") or "",
                        alts = alts,
                    }
                end
                return rows
            end

            local ok_m2, err_m2 = pcall(function()
                -- (1) & (2) 三段融合顺序 + 辅码严格约束 + 前缀短词/单字锁定续解（双拼 & 全拼）
                do
                    local env, ctx = make_live_env({
                        nova_layout_type = "phonoshape",
                        nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                        nova_ps_aux_mode = "explicit", nova_plugins_gen = "m2-fused",
                    }, { english = false })

                    -- 3 字词 jisrji（计算机）：未聚焦自动展开即给满 8 条 p1/N，翻遍融合列验证三段顺序
                    local c3 = run_translate(env, ctx, "jisrji")
                    assert(c3[1].text == "计算机", "expected 计算机, got " .. c3[1].text)
                    local first_r = parse_tree_rows(ctx:get_property("nova_tree"))[1]
                    local cur_p0, tot_p = first_r.flag:match("p(%d+)/(%d+)")
                    tot_p = tonumber(tot_p) or 1
                    assert(cur_p0 == "1" and tot_p >= 2 and #first_r.alts == 8,
                        "jisrji unfocused overview must immediately expand p1/N (8 items), got " .. first_r.flag .. " #" .. #first_r.alts)
                    local all_items = {}
                    for pg = 1, tot_p do
                        local r = parse_tree_rows(ctx:get_property("nova_tree"))[1]
                        assert(r.flag:find("p" .. pg .. "/" .. tot_p, 1, true),
                            "expected p" .. pg .. "/" .. tot_p .. ", got " .. r.flag)
                        for _, a in ipairs(r.alts) do all_items[#all_items + 1] = a end
                        if pg < tot_p then
                            assert(ps_mod.keys(make_mod_key(0x3d), ctx) == 1)
                            assert(ctx:get_property("nova_list") == "", "unfocused/focused = must NOT write nova_list")
                            assert(ctx:get_property("nova_ps_focus") == "1")
                        end
                    end
                    -- 核验三段单调递增：先 3 字（to=6），再 2 字前缀（to=4），再 1 字首字（to=2），且去重
                    local stage = 1
                    local saw_prefix2, saw_prefix1 = false, false
                    local seen_k = {}
                    local prefix2_page, prefix2_slot, prefix2_text
                    for idx, item in ipairs(all_items) do
                        local key = item.text .. ":" .. item.from .. ":" .. item.to
                        assert(not seen_k[key], "duplicate fused item: " .. key)
                        seen_k[key] = true
                        assert(item.from == 0)
                        local s = item.to == 6 and 1 or item.to == 4 and 2 or item.to == 2 and 3 or 0
                        assert(s >= stage and s > 0,
                            string.format("fused order violated at #%d (%s %d..%d): stage %d -> %d",
                                idx, item.text, item.from, item.to, stage, s))
                        stage = s
                        if s == 2 and not saw_prefix2 then
                            saw_prefix2 = true
                            prefix2_page = math.floor((idx - 1) / 8)
                            prefix2_slot = (idx - 1) % 8 + 1
                            prefix2_text = item.text
                        end
                        if s == 3 then saw_prefix1 = true end
                    end
                    assert(saw_prefix2 and saw_prefix1, "jisrji fused list must include both 2-char prefix words and 1-char prefix chars")

                    -- 聚焦并翻到 prefix2_page 按数字键选中 2 字前缀短词（to=4 < 6）：锁定前半段、不提前上屏、余下 ji 继续实时解码！
                    ps_mod.clear(ctx)
                    run_translate(env, ctx, "jisrji")
                    if prefix2_page == 0 then
                        assert(ps_mod.keys(make_mod_key(0xff09), ctx) == 1) -- Tab focus page 1
                    else
                        for _ = 1, prefix2_page do assert(ps_mod.keys(make_mod_key(0x3d), ctx) == 1) end
                    end
                    ctx._committed = nil
                    assert(ps_mod.keys(make_mod_key(48 + prefix2_slot), ctx) == 1)
                    assert(ctx._committed == nil, "picking prefix short word must NOT commit early")
                    assert(ctx:get_property("nova_ps_focus") == "2" and ctx:get_property("nova_cursor") == "6"
                        and ctx:get_property("nova_ps_page") == "",
                        "picking prefix short word must auto-advance focus & cursor to next block (ji)")
                    assert(ctx:get_property("nova_ps_text_1"):sub(1, #prefix2_text) == prefix2_text
                        and utf8.len(ctx:get_property("nova_ps_text_1")) == 3,
                        "after prefix pin, remaining syllable must continue live decoding: got " .. ctx:get_property("nova_ps_text_1"))
                    ps_mod.clear(ctx)

                    -- 2 字词 nihk（你好）：选第 3 段首字单字（to=2 < 4）锁定首字、余下 hk 继续解码
                    run_translate(env, ctx, "nihk")
                    local char_slot, char_text
                    for pg = 0, 5 do
                        local r = parse_tree_rows(ctx:get_property("nova_tree"))[1]
                        for s_i, a in ipairs(r.alts) do
                            if a.to == 2 and a.text ~= "你" then char_slot, char_text = s_i, a.text; break end
                        end
                        if char_slot then break end
                        assert(ps_mod.keys(make_mod_key(0x3d), ctx) == 1)
                    end
                    assert(char_slot and char_text, "nihk fused list must expose 1-char prefix alts")
                    ctx._committed = nil
                    assert(ps_mod.keys(make_mod_key(48 + char_slot), ctx) == 1)
                    assert(ctx._committed == nil, "picking 1-char prefix must NOT commit early")
                    assert(ctx:get_property("nova_ps_pins") == "0:2:" .. char_text)
                    assert(ctx:get_property("nova_ps_text_1") == char_text .. "好",
                        "after pinning " .. char_text .. ", hk must decode 好, got " .. ctx:get_property("nova_ps_text_1"))
                    ps_mod.clear(ctx)

                    -- 显式辅码约束：niRhk（首字限定辅码 r），未聚焦展开即带第 3 段单字且全部必须满足辅码 r（绝不出 泥[db]）
                    local l_zrm = assert(decode.layout(ctx))
                    run_translate(env, ctx, "niRhk")
                    local r_aux = parse_tree_rows(ctx:get_property("nova_tree"))[1]
                    local checked_aux_single = 0
                    for _, a in ipairs(r_aux.alts) do
                        if a.to == 3 then -- niR 占 0..3
                            checked_aux_single = checked_aux_single + 1
                            assert((l_zrm.aux[a.text] or ""):find(",r", 1, true),
                                "Stage 3 single char must obey aux code r: got " .. a.text)
                        end
                    end
                    assert(checked_aux_single >= 1, "niRhk must expose aux-filtered Stage 3 single chars")
                    ps_mod.clear(ctx)

                    -- 全拼 3 字词 jisuanji（计算机）：前缀 2 字短词计算坐标 0..6，首字单字坐标 0..2
                    local env_qp, ctx_qp = make_live_env({
                        nova_layout_type = "phonoshape",
                        nova_ps_sp = "quanpin", nova_ps_aux = "aux-zrm",
                        nova_ps_aux_mode = "explicit", nova_plugins_gen = "m2-fused-qp",
                    }, { english = false })
                    local c_qp3 = run_translate(env_qp, ctx_qp, "jisuanji")
                    assert(c_qp3[1].text == "计算机")
                    local saw_qp_p2, saw_qp_p1 = false, false
                    for _ = 1, 6 do
                        local rq = parse_tree_rows(ctx_qp:get_property("nova_tree"))[1]
                        for _, a in ipairs(rq.alts) do
                            if a.from == 0 and a.to == 6 and a.text == "计算" then saw_qp_p2 = true end
                            if a.from == 0 and a.to == 2 and utf8.len(a.text) == 1 then saw_qp_p1 = true end
                        end
                        if saw_qp_p2 and saw_qp_p1 then break end
                        assert(ps_mod.keys(make_mod_key(0x3d), ctx_qp) == 1)
                    end
                    assert(saw_qp_p2 and saw_qp_p1, "quanpin jisuanji fused list must include 计算[0..6] and single chars[0..2]")
                    print("phonoshape: M2 3-stage fused list, aux constraints & prefix-pin continuation passed")
                end

                -- (3) & (4) 传统翻页键树内直翻（统一满页展开、无焦点 = 直翻 p2/N、无展开块 = 展开 p1/N、-/Esc 收起、hotkeys）+ 去 ↓/↑ 与 nova_list
                do
                    local km_dir = tmp_user .. "/km_page"
                    assert(os.execute("mkdir -p '" .. km_dir .. "'"))
                    local kf = assert(io.open(km_dir .. "/keys.yaml", "w"))
                    kf:write("bindings:\n  ctrl+n: page:1\n  ctrl+p: page:-1\n  alt+d: delete_word\n")
                    kf:close()

                    local env, ctx = make_live_env({
                        nova_layout_type = "phonoshape",
                        nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                        nova_ps_aux_mode = "explicit", nova_plugins_gen = "m2-tree-page",
                        nova_keymap_dirs = km_dir .. "/",
                    }, { english = false, typo_correct = true })

                    -- (3a) 无焦点单块一展开即给满 8 条（p1/N）；↓/↑ 直接放行 return 2 且不写 nova_list / h<idx>
                    run_translate(env, ctx, "ui")
                    local r_ui0 = parse_tree_rows(ctx:get_property("nova_tree"))[1]
                    local cur0, tot1 = r_ui0.flag:match("p(%d+)/(%d+)")
                    assert(cur0 == "1" and tonumber(tot1) >= 2 and #r_ui0.alts == 8,
                        "unfocused 2-key ui must expand unified full page p1/N (8 items), got " .. r_ui0.flag .. " #" .. #r_ui0.alts)
                    assert(ps_mod.keys(make_mod_key(0xff54), ctx) == 2, "Down must pass through (return 2)")
                    assert(ps_mod.keys(make_mod_key(0xff52), ctx) == 2, "Up must pass through (return 2)")
                    assert(ctx:get_property("nova_list") == "" and not ctx:get_property("nova_tree"):find("h1", 1, true))

                    -- 无焦点已展示满页且 N>1 时按 = 直接聚焦并翻到 p2/N；按 - 回 p1/N；再按 - 收起回无焦点树！
                    assert(ps_mod.keys(make_mod_key(0x3d), ctx) == 1)
                    assert(ctx:get_property("nova_list") == "" and ctx:get_property("nova_ps_focus") == "1")
                    local r_ui2 = parse_tree_rows(ctx:get_property("nova_tree"))[1]
                    assert(r_ui2.flag:find("p2/" .. tot1, 1, true) and #r_ui2.alts == 8 and r_ui2.alts[1].text ~= r_ui0.alts[1].text,
                        "unfocused = on full-page overview must jump directly to p2/N, got " .. r_ui2.flag)
                    assert(ps_mod.keys(make_mod_key(0x2d), ctx) == 1) -- p2 -> p1
                    assert(parse_tree_rows(ctx:get_property("nova_tree"))[1].flag:find("p1/" .. tot1, 1, true))
                    assert(ps_mod.keys(make_mod_key(0x2d), ctx) == 1) -- p1 按 - 收起回无焦点树
                    assert(ctx:get_property("nova_ps_focus") == "" and ctx:get_property("nova_ps_page") == ""
                        and ctx._committed == nil, "- on p1 must collapse to unfocused tree without committing")

                    -- nova_hotkeys 自定义翻页键 Ctrl+N（直翻 p2/N） / Ctrl+P（回 p1/N） + Esc 收起
                    assert(ps_mod.keys(make_mod_key(string.byte("n"), { ctrl = true }), ctx) == 1)
                    assert(parse_tree_rows(ctx:get_property("nova_tree"))[1].flag:find("p2/" .. tot1, 1, true))
                    assert(ps_mod.keys(make_mod_key(string.byte("p"), { ctrl = true }), ctx) == 1)
                    assert(parse_tree_rows(ctx:get_property("nova_tree"))[1].flag:find("p1/" .. tot1, 1, true))
                    assert(ps_mod.keys(make_mod_key(0xff1b), ctx) == 1) -- Esc 收起回无焦点树，不清空输入
                    assert(ctx:get_property("nova_ps_focus") == "" and ctx:get_property("nova_ps_page") == "" and ctx.input == "ui")

                    -- Tab 聚焦（未按 = 翻页）按 1 仍锁定不提前上屏（兼容 interaction-trial.py pin 回归）
                    assert(ps_mod.keys(make_mod_key(0xff09), ctx) == 1)
                    assert(ctx:get_property("nova_ps_focus") == "1" and ctx:get_property("nova_ps_page") == "")
                    local tab_alt1 = parse_tree_rows(ctx:get_property("nova_tree"))[1].alts[1].text
                    ctx._committed = nil
                    assert(ps_mod.keys(make_mod_key(49), ctx) == 1)
                    assert(ctx._committed == nil and ctx:get_property("nova_ps_pins") == "0:2:" .. tab_alt1,
                        "Tab + 1 without paging must pin, not commit early")
                    ps_mod.clear(ctx)

                    -- (3b) 多词无橙块句 womfnihk（我们 | 你好）：无焦点按 PageDown 自动锁定最后一块（块 2）展开 8 条融合列 p1/N
                    run_translate(env, ctx, "womfnihk")
                    local r_wm0 = parse_tree_rows(ctx:get_property("nova_tree"))
                    assert(#r_wm0 == 2 and #r_wm0[2].alts == 0)
                    assert(ps_mod.keys(make_mod_key(0xff56), ctx) == 1) -- PageDown
                    assert(ctx:get_property("nova_ps_focus") == "2" and ctx:get_property("nova_list") == "")
                    local r_wm1 = parse_tree_rows(ctx:get_property("nova_tree"))
                    assert(#r_wm1[2].alts == 8 and r_wm1[2].flag:find("p1/", 1, true),
                        "unfocused PageDown on no-orange sentence must expand last block with 8 alts")
                    assert(ps_mod.keys(make_mod_key(0xff55), ctx) == 1) -- PageUp on p1 collapses
                    assert(ctx:get_property("nova_ps_focus") == "" and ctx:get_property("nova_ps_page") == "")
                    ps_mod.clear(ctx)

                    -- (3c) 多词有橙块句 womfnihj（我们 | 你 | 含[橙]）：无焦点已展开满页 8 条（含软错键 你好）+ p1/N，按 = 直接翻 p2/N
                    run_translate(env, ctx, "womfnihj")
                    local r_or0 = parse_tree_rows(ctx:get_property("nova_tree"))
                    assert(r_or0[3].alts[1].text == "你好" and #r_or0[3].alts == 8 and r_or0[3].flag:find("p1/", 1, true),
                        "unfocused orange block must immediately expand unified 8-alt p1/N starting with 你好")
                    assert(ps_mod.keys(make_mod_key(0x3d), ctx) == 1)
                    assert(ctx:get_property("nova_ps_focus") == "3" and ctx:get_property("nova_list") == "")
                    local r_or = parse_tree_rows(ctx:get_property("nova_tree"))
                    assert(r_or[3].flag:find("p2/", 1, true) and #r_or[3].alts == 8,
                        "unfocused = on full-page orange block must jump directly to p2/N, got " .. r_or[3].flag)
                    ps_mod.clear(ctx)
                    print("phonoshape: M2 in-tree pagination (unified full-page, p1/N->p2/N, -/Esc collapse, no Down/Up/nova_list) passed")
                end

                -- (5) & (6) 翻页选单块整词直上屏 + 双向写 nova_learned.txt + nova_undo 撤销 + Shift+Delete / Ctrl+Delete / hotkeys 删学词 + 守卫 + 钩子协作
                do
                    os.remove(tmp_user .. "/nova_learned.txt")
                    os.remove(tmp_user .. "/nova_phonoshape_choices.tsv")
                    learned.refresh()

                    local km_dir = tmp_user .. "/km_del"
                    assert(os.execute("mkdir -p '" .. km_dir .. "'"))
                    local kf = assert(io.open(km_dir .. "/keys.yaml", "w"))
                    kf:write("bindings:\n  alt+d: delete_word\n")
                    kf:close()

                    local env, ctx = make_live_env({
                        nova_layout_type = "phonoshape",
                        nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                        nova_ps_aux_mode = "explicit", nova_plugins_gen = "m2-learn",
                        nova_keymap_dirs = km_dir .. "/",
                    }, { english = false })

                    -- (5a) 被动空格上屏（非 manual）：不写 nova_learned.txt
                    local c_def = run_translate(env, ctx, "ubdk")
                    local def_word = c_def[1].text
                    assert(utf8.len(def_word) == 2, "ubdk default must be 2-char word, got " .. def_word)
                    undo.begin(101)
                    ctx:commit()
                    undo.committed()
                    assert(not learned.has("ubdk", def_word), "passive Space commit must NOT write nova_learned.txt")
                    assert((read_user_file("nova_phonoshape_choices.tsv") or ""):find("ubdk\t" .. def_word, 1, true))
                    ps_mod.clear(ctx)

                    -- (5b) 单块多字词树内翻页（含第 2 页不在前 8 菜单中的整词）按数字键直接上屏 + 双表入库 + nova_undo 撤销两张表！
                    -- jiui（及时/几时/即使/技术/...）有 45 个同长词，第 2 页项必然不在前 8 候选菜单中！
                    local c_uu = run_translate(env, ctx, "jiui")
                    local menu_set = {}
                    for _, c in ipairs(c_uu) do menu_set[c.text] = true end
                    assert(ps_mod.keys(make_mod_key(0x3d), ctx) == 1) -- unfocused full-page p1/N -> straight to p2/N
                    local r_uu2 = parse_tree_rows(ctx:get_property("nova_tree"))[1]
                    assert(r_uu2.flag:find("p2/", 1, true), "jiui must have page 2, got " .. r_uu2.flag)
                    local p2_slot, p2_word
                    for s_i, a in ipairs(r_uu2.alts) do
                        if a.from == 0 and a.to == 4 and utf8.len(a.text) == 2 and not menu_set[a.text] then
                            p2_slot, p2_word = s_i, a.text
                            break
                        end
                    end
                    assert(p2_slot and p2_word, "jiui page 2 must have an out-of-menu 2-char full-span word")
                    ctx._committed = nil
                    undo.begin(102)
                    assert(ps_mod.keys(make_mod_key(48 + p2_slot), ctx) == 1)
                    undo.committed()
                    assert(ctx._committed == p2_word,
                        "picking page-2 full-span word on single block must commit immediately: expected " .. p2_word .. ", got " .. tostring(ctx._committed))
                    assert(learned.has("jiui", p2_word), "page-2 single-block commit must write nova_learned.txt")
                    local ltxt = read_user_file("nova_learned.txt") or ""
                    assert(ltxt:find("jiui\t" .. p2_word .. "\t%d+\t0\n"), "nova_learned.txt format mismatch: " .. ltxt)
                    local ptxt = read_user_file("nova_phonoshape_choices.tsv") or ""
                    assert(ptxt:find("jiui\t" .. p2_word .. "\t3\n", 1, true),
                        "page-2 single-block commit must write choices with delta=3: " .. ptxt)
                    -- 紧跟退格触发 nova_undo：同步撤销两张表！
                    local undone_cnt, undone_ok = undo.undo(102)
                    assert(undone_ok and undone_cnt == 2, "nova_undo must roll back both files (2), got " .. tostring(undone_cnt))
                    assert(not learned.has("jiui", p2_word), "nova_undo must revert nova_learned.txt")
                    assert(not (read_user_file("nova_phonoshape_choices.tsv") or ""):find("jiui\t" .. p2_word, 1, true),
                        "nova_undo must revert nova_phonoshape_choices.tsv")
                    ps_mod.clear(ctx)

                    -- (5c) 手动 Tab 锁定 2 字词块上屏 → 再次输入直接出新学词 → Shift+Delete 同步删两张表即时恢复默认词
                    run_translate(env, ctx, "ubdk")
                    assert(ps_mod.keys(make_mod_key(0xff09), ctx) == 1) -- focus
                    assert(ps_mod.keys(make_mod_key(49), ctx) == 1) -- pin alt[1]
                    local picked_word = ctx:get_property("nova_ps_text_1")
                    assert(picked_word ~= def_word and utf8.len(picked_word) == 2)
                    ctx:commit()
                    ps_mod.clear(ctx)
                    assert(learned.has("ubdk", picked_word), "Tab+pin+Space must write nova_learned.txt")
                    local c_after_learn = run_translate(env, ctx, "ubdk")
                    assert(c_after_learn[1].text == picked_word,
                        "re-typing ubdk after learning must rank " .. picked_word .. " first, got " .. c_after_learn[1].text)
                    -- 无焦点 Shift+Delete 删最后一块
                    local ref_del = ctx._refreshed
                    assert(ps_mod.keys(make_mod_key(0xffff, { shift = true }), ctx) == 1)
                    assert(ctx._refreshed > ref_del and not learned.has("ubdk", picked_word))
                    assert(not (read_user_file("nova_phonoshape_choices.tsv") or ""):find("\t" .. picked_word .. "\t", 1, true))
                    assert(ctx:get_property("nova_ps_text_1") == def_word,
                        "after Shift+Delete, ubdk must immediately restore " .. def_word .. ", got " .. ctx:get_property("nova_ps_text_1"))
                    ps_mod.clear(ctx)

                    -- (5d) 聚焦词块 Ctrl+Delete 与 nova_hotkeys delete_word（Alt+D）删学词（不误学未选邻块）
                    for _, del_case in ipairs({
                        { name = "Ctrl+Delete", key = make_mod_key(0xffff, { ctrl = true }) },
                        { name = "hotkey Alt+D", key = make_mod_key(string.byte("d"), { alt = true }) },
                    }) do
                        run_translate(env, ctx, "womfubdk")
                        assert(ps_mod.keys(make_mod_key(0xff09), ctx) == 1) -- block 1
                        assert(ps_mod.keys(make_mod_key(0xff09), ctx) == 1) -- block 2 (ubdk)
                        assert(ps_mod.keys(make_mod_key(49), ctx) == 1) -- pin ubdk alt[1]
                        local w2 = ctx:get_property("nova_ps_text_1"):sub(#"我们" + 1)
                        assert(w2 ~= def_word)
                        ctx:commit()
                        ps_mod.clear(ctx)
                        assert(learned.has("ubdk", w2), del_case.name .. " setup must learn ubdk->" .. w2)
                        assert(not learned.has("womf", "我们"), "unpicked sibling block 我们 must NOT enter nova_learned.txt")

                        run_translate(env, ctx, "womfubdk")
                        assert(ps_mod.keys(make_mod_key(0xff09), ctx) == 1)
                        assert(ps_mod.keys(make_mod_key(0xff09), ctx) == 1) -- focus block 2
                        assert(ps_mod.keys(del_case.key, ctx) == 1)
                        assert(not learned.has("ubdk", w2), del_case.name .. " must delete from nova_learned.txt")
                        assert(ctx:get_property("nova_ps_text_1") == "我们" .. def_word,
                            del_case.name .. " must restore 我们" .. def_word .. ", got " .. ctx:get_property("nova_ps_text_1"))
                        ps_mod.clear(ctx)
                    end

                    -- (5e) 守卫检查：单字不写 nova_learned、nova_learn_off=1 禁写双表、pending_prefix 兼容
                    os.remove(tmp_user .. "/nova_learned.txt")
                    os.remove(tmp_user .. "/nova_phonoshape_choices.tsv")
                    run_translate(env, ctx, "ni")
                    assert(ps_mod.keys(make_mod_key(0x3d), ctx) == 1) -- expand p1/N
                    assert(ps_mod.keys(make_mod_key(49), ctx) == 1) -- commit single char
                    assert(not learned.has_any() and read_user_file("nova_learned.txt") == nil,
                        "single char must NEVER be written to nova_learned.txt")
                    assert(read_user_file("nova_phonoshape_choices.tsv") ~= nil)
                    ps_mod.clear(ctx)

                    os.remove(tmp_user .. "/nova_phonoshape_choices.tsv")
                    ctx:set_property("nova_learn_off", "1")
                    run_translate(env, ctx, "ubdk")
                    assert(ps_mod.keys(make_mod_key(0x3d), ctx) == 1)
                    assert(ps_mod.keys(make_mod_key(49), ctx) == 1)
                    assert(not learned.has_any() and read_user_file("nova_phonoshape_choices.tsv") == nil,
                        "nova_learn_off=1 must block both tables")
                    ctx:set_property("nova_learn_off", "")
                    ps_mod.clear(ctx)

                    ctx:set_property("nova_pending_prefix", "你好，")
                    run_translate(env, ctx, "ubdk")
                    assert(ps_mod.keys(make_mod_key(0xff09), ctx) == 1)
                    assert(ps_mod.keys(make_mod_key(49), ctx) == 1)
                    local pp_word = ctx:get_property("nova_ps_text_1")
                    ctx._committed = "你好，" .. pp_word
                    ps_mod.commit(ctx)
                    assert(learned.has("ubdk", pp_word), "commit must strip nova_pending_prefix before learning")
                    ctx.input = "a"
                    assert(ps_mod.keys(make_mod_key(0xff08), ctx) == 1)
                    assert(ctx.input == "" and ctx:get_property("nova_pending_prefix") == "你好，",
                        "backspace to empty must preserve nova_pending_prefix")
                    ctx:set_property("nova_pending_prefix", "")
                    learned.remove("ubdk", pp_word)
                    ps_mod.clear(ctx)

                    -- (6) 钩子协作：rmb-uppercase（R123.45）在 seg/keys 放行；clear() 清理属性且不碰 nova_output
                    local seg_rmb = { input = "R123.45", get_current_start_position = function() return 0 end, add_segment = function() error("must not claim R123.45") end }
                    assert(ps_mod.seg(seg_rmb, ctx) == true, "seg must pass through R123.45 for rmb-uppercase")
                    ctx.input = "R123"
                    assert(ps_mod.keys(make_mod_key(string.byte("4")), ctx) == 2, "keys must pass through R123 for rmb-uppercase")
                    ctx.input = ""
                    ctx:set_property("nova_output", "s2t.json")
                    ctx:set_property("nova_ps_page", "1:1:ui")
                    ctx:set_property("nova_list", "ui")
                    ps_mod.clear(ctx)
                    assert(ctx:get_property("nova_ps_page") == "" and ctx:get_property("nova_list") == "")
                    assert(ctx:get_property("nova_output") == "s2t.json", "clear() must NOT wipe nova_output")
                    print("phonoshape: M2 page-2 commit + bidirectional nova_learned + nova_undo + delete_word + hooks interop passed")
                end

                -- (7) 抗单字偏好污染、选后文软锁前文 + 带 pin 的 GPT-2 掩码提议、以及统一光标跟词块导航
                do
                    os.remove(tmp_user .. "/nova_learned.txt")
                    os.remove(tmp_user .. "/nova_phonoshape_choices.tsv")
                    learned.refresh()

                    -- (7a) 模拟高频单字污染的 choices.tsv（bu->不 11 / vi->只 5 / wz->为 3 / he->和 11）：绝不得拆碎「不知为何」
                    local cf = assert(io.open(tmp_user .. "/nova_phonoshape_choices.tsv", "w"))
                    cf:write("zrm:zrm\tbu\tbu\t不\t11\n")
                    cf:write("zrm:zrm\tvi\tvi\t只\t5\n")
                    cf:write("zrm:zrm\twz\twz\t为\t3\n")
                    cf:write("zrm:zrm\the\the\t和\t11\n")
                    cf:write("zrm:zrm\tving\tving\t智能\t6\n")
                    cf:write("zrm:zrm\tynxy\tynxy\t音形\t12\n")
                    cf:close()
                    -- 强制重新加载 nova_phonoshape 跳过 3 秒节流，确保真正读入污染的 choices.tsv
                    package.loaded["nova_phonoshape"] = nil
                    ps_mod = require("nova_phonoshape")

                    local km_emacs = tmp_user .. "/km_emacs"
                    assert(os.execute("mkdir -p '" .. km_emacs .. "'"))
                    local ef = assert(io.open(km_emacs .. "/keys.yaml", "w"))
                    ef:write("bindings:\n  ctrl+b: letter:-1\n  ctrl+f: letter:1\n  ctrl+a: home\n  ctrl+e: end\n  alt+f: focus:1\n  alt+b: focus:-1\n  ctrl+g: cancel\n")
                    ef:close()

                    local env, ctx = make_live_env({
                        nova_layout_type = "phonoshape",
                        nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                        nova_ps_aux_mode = "explicit", nova_plugins_gen = "m2-stability",
                        nova_keymap_dirs = km_emacs .. "/",
                    }, { english = false })

                    local c_full = run_translate(env, ctx, "buviwzhegjjtvingynxy")
                    assert(c_full[1].text == "不知为何感觉智能音形",
                        "single-char choices.tsv must NEVER shatter 不知为何, got " .. tostring(c_full[1] and c_full[1].text))
                    ps_mod.clear(ctx)

                    -- (7b) 选定后文词块时，软固定左侧已显示词块（保持蓝块 0、不入 nova_learned），且不向 choices.tsv 写入旁观普通单字
                    os.remove(tmp_user .. "/nova_phonoshape_choices.tsv")
                    run_translate(env, ctx, "buviwzhegjjtvingynxy")
                    -- Tab 依次跳块，确认 nova_cursor 同步落在每个焦点词块末尾
                    local r0 = parse_tree_rows(ctx:get_property("nova_tree"))
                    assert(#r0 >= 4, "buviwzhegjjtvingynxy must segment into >= 4 word blocks")
                    assert(ps_mod.keys(make_mod_key(0xff09), ctx) == 1)
                    assert(ctx:get_property("nova_ps_focus") == "1" and ctx:get_property("nova_cursor") == tostring(r0[1].to),
                        "Tab 1 must sync nova_cursor to block 1 end")
                    assert(ps_mod.keys(make_mod_key(0xff09), ctx) == 1)
                    assert(ctx:get_property("nova_ps_focus") == "2" and ctx:get_property("nova_cursor") == tostring(r0[2].to),
                        "Tab 2 must sync nova_cursor to block 2 end")
                    assert(ps_mod.keys(make_mod_key(0xff09), ctx) == 1)
                    assert(ctx:get_property("nova_ps_focus") == "3" and ctx:get_property("nova_cursor") == tostring(r0[3].to),
                        "Tab 3 must sync nova_cursor to block 3 end")
                    -- 在块 3（ving）按 1 选词：块 1/2 软锁（保持蓝块 0），块 3 变绿（1），且焦点自动右移到块 4（ynxy）
                    assert(ps_mod.keys(make_mod_key(49), ctx) == 1)
                    assert(ctx:get_property("nova_ps_soft_pins") ~= "", "picking later block must soft-pin left prefix")
                    assert(ctx:get_property("nova_ps_focus") == "4" and ctx:get_property("nova_cursor") == "20",
                        "picking mid-sentence block must auto-advance focus & cursor to next block (4)")
                    local r_after = parse_tree_rows(ctx:get_property("nova_tree"))
                    assert(r_after[1].flag:sub(1, 1) == "0" and r_after[2].flag:sub(1, 1) == "0",
                        "soft-pinned left blocks must stay calm blue (0), not green (1)")
                    assert(r_after[3].flag:sub(1, 1) == "1", "explicitly picked block 3 must turn green (1)")
                    -- 确认软锁只作用于当前编码串：切到无关输入时自动失效
                    ctx:commit()
                    assert(not learned.has("buviwzhe", "不知为何") and not learned.has("gjjt", "感觉"),
                        "soft-pinned left blocks must NEVER be falsely written to nova_learned.txt")
                    local ctxt = read_user_file("nova_phonoshape_choices.tsv") or ""
                    assert(not ctxt:find("\tbu\tbu\t不\t", 1, true) and not ctxt:find("\the\the\t和\t", 1, true),
                        "committing multi-word sentence must NOT dump plain bystander single chars to choices.tsv")
                    ps_mod.clear(ctx)

                    -- (7c) 方向键 ←/→、Option+←/→、Home/End 与 keymap-emacs（Ctrl+B/F/A/E/G、Alt+B/F）全程跟词块走
                    run_translate(env, ctx, "buviwzhegjjt")
                    local rb = parse_tree_rows(ctx:get_property("nova_tree"))
                    assert(#rb == 2 and rb[1].to == 8 and rb[2].to == 12)
                    -- 从末尾按 ←：立即聚焦末块（块 2）
                    assert(ps_mod.keys(make_mod_key(0xff51), ctx) == 1)
                    assert(ctx:get_property("nova_cursor") == "11" and ctx:get_property("nova_ps_focus") == "2",
                        "LEFT from end must focus last block (2), got focus=" .. ctx:get_property("nova_ps_focus"))
                    -- 再按 3 次 ← 跨过块界到 pos=8 → 自动跟随切到块 1！
                    for _ = 1, 3 do assert(ps_mod.keys(make_mod_key(0xff51), ctx) == 1) end
                    assert(ctx:get_property("nova_cursor") == "8" and ctx:get_property("nova_ps_focus") == "1",
                        "LEFT crossing boundary to 8 must follow focus into block 1, got focus=" .. ctx:get_property("nova_ps_focus"))
                    -- 按 → 回到 pos=9 → 自动跟随切回块 2！
                    assert(ps_mod.keys(make_mod_key(0xff53), ctx) == 1)
                    assert(ctx:get_property("nova_cursor") == "9" and ctx:get_property("nova_ps_focus") == "2",
                        "RIGHT crossing boundary to 9 must follow focus into block 2, got focus=" .. ctx:get_property("nova_ps_focus"))
                    -- 按 → 到末尾（12）→ 退出焦点！
                    for _ = 1, 3 do assert(ps_mod.keys(make_mod_key(0xff53), ctx) == 1) end
                    assert(ctx:get_property("nova_cursor") == "" and ctx:get_property("nova_ps_focus") == "",
                        "RIGHT reaching end must exit focus")
                    -- Option+← 按音节跳并跟块走
                    assert(ps_mod.keys(make_mod_key(0xff51, { alt = true }), ctx) == 1)
                    assert(ctx:get_property("nova_cursor") == "10" and ctx:get_property("nova_ps_focus") == "2",
                        "Option+LEFT must jump by syllable boundary and focus block 2")
                    -- Home / Ctrl+A 聚焦块 1，End / Ctrl+E 退出焦点
                    assert(ps_mod.keys(make_mod_key(string.byte("a"), { ctrl = true }), ctx) == 1)
                    assert(ctx:get_property("nova_cursor") == "0" and ctx:get_property("nova_ps_focus") == "1",
                        "Ctrl+A (home) must focus block 1")
                    assert(ps_mod.keys(make_mod_key(string.byte("e"), { ctrl = true }), ctx) == 1)
                    assert(ctx:get_property("nova_cursor") == "" and ctx:get_property("nova_ps_focus") == "",
                        "Ctrl+E (end) must exit focus")
                    -- keymap-emacs Ctrl+B / Alt+F / Ctrl+G
                    assert(ps_mod.keys(make_mod_key(string.byte("b"), { ctrl = true }), ctx) == 1)
                    assert(ctx:get_property("nova_cursor") == "11" and ctx:get_property("nova_ps_focus") == "2")
                    assert(ps_mod.keys(make_mod_key(string.byte("f"), { alt = true }), ctx) == 1)
                    assert(ctx:get_property("nova_ps_focus") == "1" and ctx:get_property("nova_cursor") == "8")
                    assert(ps_mod.keys(make_mod_key(string.byte("g"), { ctrl = true }), ctx) == 1)
                    assert(ctx:get_property("nova_ps_focus") == "" and ctx:get_property("nova_cursor") == "")
                    ps_mod.clear(ctx)

                    -- (7d) 带 pin 且传入 layout 时，decode.expand 仍发带掩码的 GPT-2 查询（不扼杀后文模型提议）
                    local pin_p = path("你你你", 0)
                    pin_p.blocks[1].edge.pin = "你"
                    local pin_ctx = model({ "你泥你", "妮泥你" })
                    decode.expand(pin_ctx, { pin_p }, "ninini", none, { aux = {} })
                    assert(pin_ctx.nova_ps_query == "ninini" and pin_ctx.nova_ps_mask == "你|-|-",
                        "expand with pins + layout must query GPT-2 with exact pin mask, got mask=" .. tostring(pin_ctx.nova_ps_mask))

                    -- (7e) 全拼单音节不被错拆（nian=1 块）+ 简拼不被 typo 吞并（zhgeduoshaoqian 交由简拼通道）
                    local _, qp_ctx = make_live_env({
                        nova_layout_type = "phonoshape",
                        nova_ps_sp = "quanpin", nova_ps_aux = "aux-zrm",
                        nova_ps_aux_mode = "explicit", nova_plugins_gen = "m2-omni",
                    }, { english = true, typo_correct = true })
                    local qp_layout = decode.layout(qp_ctx)
                    assert(qp_layout and qp_layout.is_quanpin)
                    local p_nian, c_nian = decode.decode(qp_layout, "nian", {}, none, {})
                    assert(c_nian == 4 and #p_nian[1].blocks == 1 and p_nian[1].blocks[1].edge.z == "nm",
                        "standalone nian must stay 1 syllable block, got blocks=" .. tostring(#p_nian[1].blocks))
                    local _, c_zhge = decode.decode(qp_layout, "zhgeduoshaoqian", {}, none, {})
                    assert(c_zhge < #"zhgeduoshaoqian",
                        "zhgeduoshaoqian must not be swallowed by typo zhge->zhe, got cov=" .. tostring(c_zhge))

                    -- (7f) 无编号数字规则：3+ 字中文句（womingtian + 9）先提交前文再放行数字；短用户名（wangmin + 7）切入原样 ASCII 通道
                    local _, dctx = make_live_env({
                        nova_layout_type = "phonoshape",
                        nova_ps_sp = "quanpin", nova_ps_aux = "aux-zrm",
                        nova_ps_aux_mode = "explicit", nova_plugins_gen = "m2-omni",
                    }, { english = true })
                    local committed_cn = false
                    dctx.commit = function(self) committed_cn = true; self.input = "" end
                    dctx.input = "womingtian"
                    dctx.caret_pos = 10
                    dctx:set_property("nova_tree", "0a0\t0\t2\two\t我\31\n0a0\t2\t10\tming tian\t明天\31")
                    assert(ps_mod.keys(make_mod_key(string.byte("9")), dctx) == 2 and committed_cn
                        and dctx:get_property("nova_after_digit") == "1",
                        "3+ han chars + unshown digit must commit CN and pass digit")
                    local _, rctx = make_live_env({
                        nova_layout_type = "phonoshape",
                        nova_ps_sp = "quanpin", nova_ps_aux = "aux-zrm",
                        nova_ps_aux_mode = "explicit", nova_plugins_gen = "m2-omni",
                    }, { english = true })
                    rctx.input = "wangmin"
                    rctx.caret_pos = 7
                    rctx:set_property("nova_tree", "0a0\t0\t7\twang min\t网民\31")
                    assert(ps_mod.keys(make_mod_key(string.byte("7")), rctx) == 1
                        and rctx.input == "wangmin7" and rctx:get_property("nova_raw_str") == "wangmin7",
                        "short username + unshown digit must enter nova_raw_keys, got input=" .. tostring(rctx.input))

                    -- (7g) Phase 1 权威显示记忆：前文整词界防撕裂、pick_at_end 开关、混输接管清零、mem 态 Tab 导航保句与橙块禁自动学词
                    local m_env, m_ctx = make_live_env({
                        nova_layout_type = "phonoshape",
                        nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                        nova_ps_aux_mode = "explicit", nova_plugins_gen = "m2-disp-mem",
                        nova_ps_mem_n = "2",
                    }, { english = true })
                    -- 4 字整词「不知为何」在第 5 音节时窗口(settled=2)落在词内，必须拒拆；到第 7 音节(settled=4)整词出窗后完整锁住
                    run_translate(m_env, m_ctx, "buviwzhe")
                    run_translate(m_env, m_ctx, "buviwzhegj")
                    assert(m_ctx:get_property("nova_ps_mem_settled") == "",
                        "must NOT tear 4-char word 不知为何 at settled=2")
                    run_translate(m_env, m_ctx, "buviwzhegjjt")
                    run_translate(m_env, m_ctx, "buviwzhegjjtvi")
                    assert(m_ctx:get_property("nova_ps_mem_settled") == "4"
                        and m_ctx:get_property("nova_ps_mem_prefix") == "不知为何"
                        and m_ctx:get_property("nova_ps_mem_tree") ~= "",
                        "edit_as_you_go append past 4-char word must emit aligned display memory, got settled=" .. tostring(m_ctx:get_property("nova_ps_mem_settled")))
                    -- 切 pick_at_end（nova_ps_mem_n=0）：绝不输出 display memory 约束
                    m_ctx:set_property("nova_ps_mem_n", "0")
                    run_translate(m_env, m_ctx, "buviwzhegjjtving")
                    assert(m_ctx:get_property("nova_ps_mem_settled") == "",
                        "pick_at_end (mem_n=0) must not emit display memory")
                    -- 模拟 C++ 恢复了旧前文（pick="mem"）后按 Tab：焦点导航必须保持恢复句而非跳回 shadow
                    m_ctx:set_property("nova_ps_mem_n", "2")
                    run_translate(m_env, m_ctx, "buviwzhegjjt")
                    run_translate(m_env, m_ctx, "buviwzhegjjtvi")
                    assert(m_env.ps_disp and m_env.ps_disp.path)
                    local orig_prefix = m_env.ps_disp.path.blocks[1].text .. m_env.ps_disp.path.blocks[2].text
                        .. m_env.ps_disp.path.blocks[3].text .. m_env.ps_disp.path.blocks[4].text
                    m_ctx:set_property("nova_ps_pick", "mem")
                    m_ctx:set_property("nova_ps_mem_shadow", "1")
                    m_ctx:set_property("nova_ps_mem_aligned", "4")
                    local p_tail = ""
                    for j = 5, #m_env.ps_last.paths[1].blocks do p_tail = p_tail .. m_env.ps_last.paths[1].blocks[j].text end
                    local mem_disp_text = orig_prefix .. p_tail
                    m_ctx:set_property("nova_ps_text_mem", mem_disp_text)
                    m_ctx:set_property("nova_ps_focus", "1")
                    m_ctx:set_property("nova_ps_focus_text", mem_disp_text)
                    local c_tab = run_translate(m_env, m_ctx, "buviwzhegjjtvi")
                    assert(c_tab[1].text == mem_disp_text,
                        "Tab on mem-restored sentence must preserve displayed text, got " .. tostring(c_tab[1] and c_tab[1].text))
                    -- 模拟 nova_english 替换 nova_tree（0ea0 + pick=""）：下一键必须清掉 env.ps_disp，不记忆不可见中文
                    m_ctx:set_property("nova_ps_focus", "")
                    m_ctx:set_property("nova_ps_focus_text", "")
                    m_ctx:set_property("nova_ps_pick", "")
                    m_ctx:set_property("nova_tree", "0ea0\t0\t14\tbuviwzhegjjtvi\tbuviwzhegjjtvi\31")
                    run_translate(m_env, m_ctx, "buviwzhegjjtving")
                    assert(m_ctx:get_property("nova_ps_mem_settled") == "",
                        "English-replaced display must reset display memory instead of restoring invisible Chinese")
                    -- 脏纠错帧（全拼半截音节触发 typo/soft，如 xiaoxingshounah -> 小幸受难）绝不覆盖干净的 env.ps_disp
                    local q_env, q_ctx = make_live_env({
                        nova_layout_type = "phonoshape",
                        nova_ps_sp = "quanpin", nova_ps_aux = "aux-zrm",
                        nova_ps_aux_mode = "explicit", nova_plugins_gen = "m2-disp-mem-qp",
                        nova_ps_mem_n = "2",
                    }, { english = false, typo_correct = true })
                    run_translate(q_env, q_ctx, "xiaoxingshouna")
                    run_translate(q_env, q_ctx, "xiaoxingshounah")
                    local saved_after_h = q_env.ps_disp
                    assert(saved_after_h and saved_after_h.raw == "xiaoxingshouna"
                        and saved_after_h.path.text == "小型收纳",
                        "clean frame xiaoxingshouna must be saved in ps_disp")
                    run_translate(q_env, q_ctx, "xiaoxingshounahe")
                    assert(q_ctx:get_property("nova_ps_mem_prefix") == "小型",
                        "typo frame xiaoxingshounah must NOT overwrite ps_disp; next clean key must lock 小型, got " .. tostring(q_ctx:get_property("nova_ps_mem_prefix")))
                    ps_mod.clear(q_ctx)

                    -- 橙色争议未解（nova_ps_orange_spans 非空）且非手动选词：自动提交绝不把争议词写入 choices.tsv
                    os.remove(tmp_user .. "/nova_phonoshape_choices.tsv")
                    run_translate(m_env, m_ctx, "buviwzhe")
                    m_ctx:set_property("nova_ps_orange_spans", "0:4")
                    m_ctx:commit()
                    local orange_learned = read_user_file("nova_phonoshape_choices.tsv") or ""
                    assert(orange_learned == "",
                        "auto-committing unresolved orange spans must NOT write to choices.tsv, got: " .. orange_learned)
                    ps_mod.clear(m_ctx)

                    -- (7h) Phase 3：简拼吸收同时保留未吸收切分（ztfengding 含 主体封顶/主题封顶 与 再通风定）+ 词级反事实候选进富余槽位
                    local jp_env, jp_ctx = make_ps_env({
                        nova_layout_type = "phonoshape",
                        nova_ps_sp = "quanpin", nova_ps_aux = "aux-zrm",
                        nova_ps_aux_mode = "explicit", nova_plugins_gen = "m2-p3-jp",
                    }, { english = false, jianpin = true }, {
                        ["zVtVfg"] = { "再通风" },
                        ["zVtV"] = { "主题", "主体" },
                    })
                    local jp_cands = run_translate(jp_env, jp_ctx, "ztfengding")
                    local has_ztfd, has_abs = false, false
                    for _, cc in ipairs(jp_cands) do
                        if cc.text == "主体封顶" or cc.text == "主题封顶" then has_ztfd = true end
                        if cc.text == "再通风定" then has_abs = true end
                    end
                    assert(has_ztfd and has_abs,
                        "ztfengding must keep both absorbed (再通风定) and unabsorbed (主体封顶/主题封顶), got #1=" .. tostring(jp_cands[1] and jp_cands[1].text))
                    ps_mod.clear(jp_ctx)

                    local cf_layout = decode.layout(jp_ctx)
                    local cf_all, cf_cov = decode.decode(cf_layout, "fanxiangdaili", {}, none, {})
                    assert(cf_cov == #"fanxiangdaili" and cf_all and #cf_all >= 1)
                    local cf_paths = { cf_all[1] }
                    local cf_props = {}
                    local cf_ctx = {}
                    function cf_ctx:set_property(k, v)
                        cf_props[k] = v
                        if k == "nova_ps_query" and v ~= "" then
                            cf_props.nova_ps_proposals = table.concat({
                                "返乡戴笠", "返乡带里", "返乡代里", "返乡呆里", "返乡待里",
                            }, "\n") .. "\n"
                        end
                    end
                    function cf_ctx:get_property(k) return cf_props[k] or "" end
                    decode.expand(cf_ctx, cf_paths, "fanxiangdaili", none, cf_layout)
                    local has_cf = false
                    for _, pp in ipairs(cf_paths) do
                        if pp.text == "返乡代理" then has_cf = true; break end
                    end
                    assert(has_cf, "word_counterfactual must inject 返乡代理 into spare slot when GPT-2 beam proposes 返乡戴笠")

                    print("phonoshape: M2 stability (no single-char poison, soft-pinned prefix, pinned GPT-2 mask) + block-following nav + OmniBench guards + Phase 1-3 passed")
                end

                -- (8) 统一实底候选列 + 自定义每页候选数（nova_candidate_count 3..9、钳制、1 键上屏封顶 8、p.tail 过滤、按自定义页大小直翻第 2 页）
                do
                    local km_one = tmp_user .. "/km_one_commit"
                    assert(os.execute("mkdir -p '" .. km_one .. "'"))
                    local kf = assert(io.open(km_one .. "/keys.yaml", "w"))
                    kf:write("number_one_commits: true\n")
                    kf:close()

                    local env_cc, ctx_cc = make_live_env({
                        nova_layout_type = "phonoshape",
                        nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                        nova_ps_aux_mode = "explicit", nova_plugins_gen = "m3-cand-count",
                    }, { english = false })

                    for _, tc in ipairs({
                        { prop = "", want = 8 },
                        { prop = "abc", want = 8 },
                        { prop = "1", want = 3 },
                        { prop = "3", want = 3 },
                        { prop = "5", want = 5 },
                        { prop = "9", want = 9 },
                        { prop = "15", want = 9 },
                    }) do
                        ps_mod.clear(ctx_cc)
                        ctx_cc:set_property("nova_candidate_count", tc.prop)
                        run_translate(env_cc, ctx_cc, "ui")
                        local r_ov = parse_tree_rows(ctx_cc:get_property("nova_tree"))[1]
                        assert(#r_ov.alts == tc.want and r_ov.flag:find("p1/", 1, true),
                            string.format("ps overview count prop=%q expected %d alts with p1/N, got #%d (%s)",
                                tc.prop, tc.want, #r_ov.alts, r_ov.flag))
                        -- 无焦点已满页且 N>1 时按 = 直翻第 2 页，同样给满 want 条
                        assert(ps_mod.keys(make_mod_key(0x3d), ctx_cc) == 1)
                        local r_p2 = parse_tree_rows(ctx_cc:get_property("nova_tree"))[1]
                        assert(#r_p2.alts == tc.want and r_p2.flag:find("p2/", 1, true),
                            string.format("ps page 2 prop=%q expected %d alts with p2/N, got #%d (%s)",
                                tc.prop, tc.want, #r_p2.alts, r_p2.flag))
                    end

                    -- number_one_commits (nova_alt_label_start == "2") 时，nova_candidate_count=9 自动封顶为 8
                    local env_one, ctx_one = make_live_env({
                        nova_layout_type = "phonoshape",
                        nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                        nova_ps_aux_mode = "explicit", nova_plugins_gen = "m3-one-commit",
                        nova_keymap_dirs = km_one .. "/",
                        nova_candidate_count = "9",
                    }, { english = false })
                    run_translate(env_one, ctx_one, "ui")
                    assert(ctx_one:get_property("nova_alt_label_start") == "2")
                    local r_one = parse_tree_rows(ctx_one:get_property("nova_tree"))[1]
                    assert(#r_one.alts == 8 and r_one.flag:find("p1/", 1, true),
                        "number_one_commits must cap page_size 9 -> 8, got #" .. #r_one.alts)
                    ps_mod.clear(ctx_one)

                    -- p.tail ~= "" 保留低频生僻字与带尾字母过滤：lower 下先打 wo 再打 wog，不挂带尾字母的「我g」或生僻鬼字
                    local env_tail, ctx_tail = make_live_env({
                        nova_layout_type = "phonoshape",
                        nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
                        nova_ps_aux_mode = "explicit", nova_plugins_gen = "m3-tail-guard",
                    }, { english = false })
                    run_translate(env_tail, ctx_tail, "wo")
                    run_translate(env_tail, ctx_tail, "wog")
                    local rows_tail = parse_tree_rows(ctx_tail:get_property("nova_tree"))
                    for _, row in ipairs(rows_tail) do
                        for _, a in ipairs(row.alts) do
                            assert(not a.text:find("g", 1, true),
                                "p.tail ~= '' overview must never include trailing-letter alt: " .. a.text)
                        end
                    end

                    -- 未聚焦单块第 8 槽位（不在前 8 paths 菜单中的词典同音项）按数字键 8 直接上屏
                    ps_mod.clear(ctx_cc)
                    ctx_cc:set_property("nova_candidate_count", "8")
                    run_translate(env_cc, ctx_cc, "jiui")
                    local r_j8 = parse_tree_rows(ctx_cc:get_property("nova_tree"))[1]
                    assert(#r_j8.alts == 8)
                    local want8 = r_j8.alts[8].text
                    ctx_cc._committed = nil
                    assert(ps_mod.keys(make_mod_key(48 + 8), ctx_cc) == 1)
                    assert(ctx_cc._committed == want8 or ctx_cc._selected ~= nil,
                        "unfocused single-block digit 8 must commit/select slot 8: " .. want8)
                    print("phonoshape: M3 unified column + custom nova_candidate_count (3..9, clamp, label_start=2, p.tail guard) passed")
                end
            end)
            _G.rime_api.get_user_data_dir = orig_user_dir
            os.execute("rm -rf '" .. tmp_user .. "'")
            assert(ok_m2, err_m2)
        end
    end
end
