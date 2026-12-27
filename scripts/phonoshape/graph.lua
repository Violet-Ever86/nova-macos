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
