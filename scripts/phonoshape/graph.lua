-- Usage: lua scripts/phonoshape/graph.lua /path/to/SharedSupport
-- The pure search only reads its shared index. No user profile is created.
local root = assert(arg[1])
package.path = root.."/lua/?.lua;"..package.path
rime_api = {
    get_shared_data_dir = function() return root end,
    get_user_data_dir = function() return root.."/nonexistent-ps-test-user" end,
}
log = {error=error}
local decoder = require("nova_ps_decode")
local function none() return 0 end
local function signature(paths)
    local rows = {}
    for i,path in ipairs(paths) do
        local row = {path.text, path.tail, string.format("%.7f",path.score)}
        for _,b in ipairs(path.blocks) do
            row[#row+1] = b.edge.z..":"..b.edge.aux..":"..b.edge.to
        end
        rows[i] = table.concat(row, "|")
    end
    return table.concat(rows,"\n")
end

local function verify(sp,aux)
    local layout = assert(decoder.layout({get_property=function(_,key)
        if key=="nova_ps_sp" then return sp end
        if key=="nova_ps_aux" then return aux end
        return ""
    end}))
    local n,checked=0,0
    local keys={}
    for pair in pairs(layout.sp) do keys[#keys+1]=pair end
    table.sort(keys)
    for _,pair in ipairs(keys) do
        local cache={}
        local paths=decoder.decode(layout,pair,{},none,cache)
        local codes=layout.aux[paths[1].text]
        local shape=codes and codes:match("^,([a-z][a-z])")
        if shape then
            n=n+1
            local a,b=shape:sub(1,1),shape:sub(2)
            for _,suffix in ipairs({a.."/",shape.."/",shape:upper(),string.char(96)..shape}) do
                local raw=pair..suffix
                local found,stop=decoder.decode(layout,raw,{},none,cache)
                assert(stop==#raw and #found>0 and #found<=8,sp..":"..aux..":"..raw)
                for _,path in ipairs(found) do
                    local want=suffix==a.."/" and a or shape
                    assert(#path.blocks==1 and path.blocks[1].edge.aux==want)
                    assert((layout.aux[path.text] or ""):find(","..want,1,true))
                    checked=checked+1
                end
            end
            if n%20==0 then
                local raw=pair..shape.."/"..pair..a.."/"
                for i=1,#raw*2-1 do
                    local code=raw:sub(1,i<=#raw and i or #raw*2-i)
                    local warm=decoder.decode(layout,code,{},none,cache)
                    local fresh=decoder.decode(layout,code,{},none,{})
                    assert(signature(warm)==signature(fresh),sp..":"..aux..":"..code)
                end
            end
        end
    end
    assert(n>300)
    print(sp,aux,n,checked)
end
for _,sp in ipairs({"zrm","flypy","mspy","sogou"}) do
    for _,aux in ipairs({"zrm","flypy","moqi"}) do verify(sp,aux) end
end

-- 所有位置均能切成两、三、四键；有个人词条时第一条分支能单独耗尽词典预算。
local learned=require("nova_learned")
local old=learned.has_any
learned.has_any=function() return true end
local layout=decoder.layout({get_property=function() return "zrm" end})
-- Context review takes only one substitution on a complete, unpinned
-- phonetic path. Changes to cuts or multiple characters carry no evidence.
do
    local function block(z,text)
        return {edge={z=z,aux=""},text=text}
    end
    local function path(last)
        return {tail="",blocks={block("ci","次"),block("mz","没"),block("le",last)}}
    end
    local a,b=path("了"),path("乐")
    local d,supported=decoder.pair_delta(a,b)
    assert(supported and not select(2,decoder.pair_delta(b,a)))
    assert(d>0 and d<=0.6 and decoder.pair_delta(b,a)==-d)
    assert(decoder.pair_delta(a,a)==0)
    local left,right=path("了"),path("乐")
    -- A strong left pair alone must not trigger an interior rewrite.
    left.blocks[4],right.blocks[4]=block("da","龘"),block("da","龘")
    local one_sided,review=decoder.pair_delta(left,right)
    assert(one_sided>0 and not review)
    for _,change in ipairs({
        function(p) p.blocks[1].text="此" end,
        function(p) p.blocks[2].edge.pin="没" end,
        function(p) p.blocks[1].edge.aux="d" end,
        function(p) p.blocks[3].edge.z="yt" end,
        function(p) p.tail="n" end,
        function(p) table.remove(p.blocks,1) end,
    }) do
        local p=path("乐")
        change(p)
        assert(decoder.pair_delta(a,p)==0 and decoder.pair_delta(p,a)==0)
    end
end
-- Compare different first proposals at the same rank. Only the new proposal
-- pays for breaking a dictionary word; the shared beam and proof stay intact.
local function proposed(text,raw)
    local paths=decoder.decode(layout,raw,{},none,{})
    local first=paths[1]
    assert(first.text=="不可思议了")
    for _,p in ipairs(paths) do assert(p.text~=text) end
    local mock={}
    function mock:set_property(k,v) self[k]=v end
    function mock:get_property(k)
        if k=="nova_ps_proposals" and self.nova_ps_mask=="" then return text end
        return ""
    end
    local score,token=first.score,first.token
    decoder.expand(mock,paths,raw,none,layout)
    assert(paths[1]==first and first.score==score and first.token==token)
    for _,p in ipairs(paths) do
        if p.text==text then
            assert(p.token.raw==raw and p.text==p.token.text)
            return score-p.score
        end
    end
    error("proposal lost")
end
local raw_word="bukesiyile"
local interior=proposed("不可丝议了",raw_word)
assert(interior>0 and interior<=24)
-- An unattested suffix may instead belong to the next word.
assert(proposed("不可思义了",raw_word)==0)
assert(proposed("不可丝亦了",raw_word)==0)
assert(proposed("部可思议了",raw_word)==0)
assert(proposed("不可丝议了","bu'kesiyile")==0)

-- A new right context may still win. Simulate an isolated late rewrite on
-- a different reading from the live replay, without depending on LM ranks.
do
    local raw="nihkmaaa"
    local history={}
    for i,text in ipairs({"你","你好","你好吗"}) do
        local blocks={}
        for _,c in utf8.codes(text) do blocks[#blocks+1]={text=utf8.char(c)} end
        history[2*i]={raw=raw:sub(1,2*i),path={text=text,blocks=blocks},options={[text]=true}}
    end
    local mock={}
    function mock:set_property(k,v) self[k]=v end
    function mock:get_property(k)
        if k=="nova_ps_proposals" then
            return "泥好吗啊\n你好嘛啊\n你好马啊\n你好妈啊\n拟好吗啊"
        end
        return ""
    end
    local function run(pin)
        local base={blocks={},text="你好嘛啊",score=0,tail=""}
        for i,ch in ipairs({"你","好","嘛","啊"}) do
            base.blocks[i]={text=ch,edge={aux="",z=raw:sub(2*i-1,2*i)}}
        end
        base.blocks[1].edge.pin=pin
        local paths={base}
        decoder.expand(mock,paths,raw,none,layout,history)
        local scores={}
        for _,p in ipairs(paths) do
            assert(not scores[p.text])
            scores[p.text]=p.score
        end
        assert(#paths<=8 and paths[1]==base)
        if not pin then assert(scores["泥好吗啊"]==0) end
        return scores["你好吗啊"]
    end
    local bonus=run()
    assert(bonus>0 and bonus<=20 and not run("你"))
    history[4].options={}
    assert(run()<0) -- one sighting is enough for recall, not promotion
    history[4].options={["你好"]=true}
    history[6].raw="nihkme"
    assert(run()<0) -- stale history must behave like a cold start
    -- A BPE query must use this cut’s dictionary anchor. A previously
    -- stable prefix alone must not add a new, unsupported fourth proposal.
    function mock:get_property(k)
        if k=="nova_ps_proposals" then
            assert(self.nova_ps_base=="你好嘛啊" and self.nova_ps_query==raw)
            return "泥好吗啊\n泥好嘛啊\n泥好马啊"
        end
        return ""
    end
    assert(not run())
    history[6].raw="nihkma"
    assert(not run())
end

-- A long word may ask for an equal-suffix comparison, not a forced winner.
-- Stale frames, a pin or a different model must clear the request.
do
    local raw="bukesiyilemaaa"
    local ctx={}
    function ctx:set_property(k,v) self[k]=v end
    function ctx:get_property(k)
        if k=="nova_ps_proposals" then return "部可思议了吗啊\n部可思议了嘛啊\n部可思议了马啊" end
        if k=="nova_ps_char_search" then return self.char and "1" or "" end
        return self[k] or ""
    end
    local function path(n)
        local p={blocks={},text="",score=0,tail=""}
        for i,ch in ipairs({"不","可","思","议","了","吗","啊"}) do
            if i>n then break end
            p.blocks[i]={text=ch,edge={from=2*i-2,to=2*i,aux="",z=raw:sub(2*i-1,2*i)}}
            p.text=p.text..ch
        end
        return p
    end
    local history={}
    for i=4,6 do
        local p=path(i)
        history[2*i]={path=p,raw=raw:sub(1,2*i),options={[p.text]=true}}
    end
    local function run(pin)
        local p=path(7)
        p.token={text="了吗啊",edges={1,2,3},z="lemaaa"}
        p.prev={token={text="不可思议",edges={1,2,3,4},z="bukesiyi"}}
        p.blocks[1].edge.pin=pin
        local paths={p}
        decoder.expand(ctx,paths,raw,none,layout,history)
        assert(paths[1]==p and #paths<=8)
        return ctx.nova_ps_recheck
    end
    ctx.char=true
    assert(run():find("部可思议了吗啊\n不可思议了吗啊\n",1,true)==1)
    assert(run("不")=="")
    ctx.char=false
    assert(run()=="")
    ctx.char=true
    history[8].raw="stale"
    assert(run()=="")
end

-- Mixed endpoints are indexed in raw keys, not 2 * syllable count.
do
    local mock={}
    function mock:set_property(k,v) self[k]=v end
    function mock:get_property(k)
        if k=="nova_ps_proposals" then return "泥好吗啊\n泥好吗阿" end
        return ""
    end
    local function path(n)
        local p={blocks={},score=0,tail="",text=""}
        local pos=0
        for i,ch in ipairs({"你","好","吗","啊"}) do
            if i>n then break end
            local e={from=pos,z=({"ni","hk","ma","aa"})[i],aux=i==2 and "n" or ""}
            pos=pos+2+#e.aux
            e.to=pos
            p.blocks[i]={edge=e,text=ch}
            p.text=p.text..ch
        end
        return p
    end
    local function score(raw,history,pin)
        local base=path(4)
        base.blocks[1].edge.pin=pin
        local paths={base}
        decoder.expand(mock,paths,raw,none,layout,history)
        assert(#paths<=8 and paths[1]==base)
        for _,p in ipairs(paths) do assert(p.blocks[2].text=="好") end
        return base.score
    end
    local raw="nihknmaaa"
    local history={}
    for i,n in ipairs({2,5,7}) do history[n]={raw=raw:sub(1,n),path=path(i)} end
    assert(score(raw,history)>0)
    assert(score(raw,history,"你")==0)
    history[5].path.blocks[1].edge.to=3
    assert(score(raw,history)==0)
end
local cache={}
decoder.decode(layout,("e"):rep(26),{},function(z,keys)
    return z=="ee" and #keys==4 and 100 or 0
end,cache)
learned.has_any=old
local first=cache.beam[4][1]
assert(first.token.z=="ee" and first.token.raw=="eeee","词典搜索挤掉双辅边")

-- Verify all offsets, including the first/last row and absent keys, not
-- just the subset of pages encountered in sentence replays.
local rows=0
for row in io.lines(root.."/nova_aux/phonoshape.idx") do
    local key,off,size=row:match("^(%l+)\t(%d+)\t(%d+)$")
    local got,len=decoder._position(key)
    assert(got==tonumber(off) and len==tonumber(size),row)
    rows=rows+1
end
assert(rows>0 and not decoder._position("a") and not decoder._position("zzzzy"))
-- A consumer may leave hundreds of Lua translators paused at their
-- first yield. Only the current candidate set may retain a search graph.
local translator=require("nova_phonoshape")
local ctx={nova_ps_sp="zrm",nova_ps_aux="zrm",nova_learn_off="1"}
function ctx:get_property(k) return self[k] or "" end
function ctx:set_property(k,v) self[k]=v end
function ctx:get_option() return false end
local env={engine={context=ctx}}
Candidate=function(kind,a,b,text) return {text=text} end
yield=coroutine.yield
local paused,seconds={},{}
local live=setmetatable({},{__mode="v"})
for i=1,64 do
    local co=coroutine.create(translator.translate)
    paused[i]=co
    local raw=i%2==0 and "nihk" or "nirehk"
    ctx.input=raw
    local ok,c=coroutine.resume(co,raw,{_start=0,_end=#raw},env)
    assert(ok,c)
    assert(c.text=="你好" and coroutine.status(co)=="suspended")
    live[i]=env.ps_last.paths
    seconds[i]=env.ps_last.paths[2].text
end
collectgarbage("collect")
local retained=0
for _ in pairs(live) do retained=retained+1 end
print("paused",#paused,"retained",retained)
assert(retained==1 and live[#paused]==env.ps_last.paths)
for i,co in ipairs(paused) do
    local ok,c=coroutine.resume(co)
    assert(ok and c and c.text==seconds[i])
end

-- A new initial can otherwise borrow the end of the previous shape
-- code. The LM gets both cuts, but the incomplete one cannot be learned.
ctx.nova_tree_input=""
local raw="jyvirvrgyb"
for i=1,#raw do
    ctx.input=raw:sub(1,i)
    local ok,c=coroutine.resume(coroutine.create(translator.translate),
        raw:sub(1,i),{_start=0,_end=i},env)
    assert(ok,c)
    if i==8 then
        assert(c.text=="净值仍")
    elseif i==9 then
        local held,complete
        for j,p in ipairs(env.ps_last.paths) do
            if p.tail=="" then complete=true end
            if p.text=="净值仍" and p.tail=="y" then
                assert(ctx:get_property("nova_ps_proof_"..j)=="")
                held=true
            end
        end
        assert(held and complete)
    elseif i==10 then
        assert(c.text=="净值仍有" and env.ps_last.paths[1].tail=="")
    end
end

print("phonoshape index verified",rows)
