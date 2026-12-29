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
