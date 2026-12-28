-- Standalone Lua only. Read a corpus.py *.in subset on stdin, one scheme
-- per invocation. Compare stdout byte-for-byte between two builds.
local root=assert(arg[1],"expected SharedSupport directory")
local recall=arg[2]=="--recall"
package.path=root.."/lua/?.lua;"..package.path
rime_api={
    get_shared_data_dir=function() return root end,
    get_user_data_dir=function() return root.."/nonexistent-ps-test-user" end,
}
log={error=error}
local decoder=require("nova_ps_decode")
local function none() return 0 end
local count,kib=0,0
for row in io.lines() do
    local id,sp,aux,raw=row:match("^(%d+)\t[^\t]*\t(%l+)\t(%l+)\t([a-z;]+)$")
    assert(raw and #raw<=256,"expected corpus.py input")
    local layout=assert(decoder.layout({get_property=function(_,key)
        if key=="nova_ps_sp" then return sp end
        if key=="nova_ps_aux" then return aux end
        return ""
    end}))
    local cache={}
    -- The host must not change GC policy. Stop collection only inside
    -- this short-lived test process, resetting it between sentences.
    if not recall then
        collectgarbage("collect")
        collectgarbage("stop")
    end
    for i=1,#raw do
        local prefix=raw:sub(1,i)
        local before=collectgarbage("count")
        local paths,covered=decoder.decode(layout,prefix,{},none,cache)
        kib=kib+collectgarbage("count")-before
        count=count+1
        if recall then
            if i==#raw then
                assert(covered==i,"incomplete syllable: "..id)
                local function texts(states)
                    local row={}
                    for j,state in ipairs(states) do row[j]=assert(state.text) end
                    return table.concat(row," ")
                end
                print(id,texts(cache.beam[i]),texts(paths))
            end
        else
            local fields={id,i,covered}
            for _,p in ipairs(paths) do
                fields[#fields+1]=p.text..":"..string.format("%.9f",p.score)..":"..p.tail
                for _,b in ipairs(p.blocks) do
                    local e=b.edge
                    fields[#fields+1]=e.from..":"..e.to..":"..e.z..":"..e.aux
                end
            end
            print(table.concat(fields,"\t"))
        end
    end
    if not recall then collectgarbage("restart") end
end
assert(count>0,"no input")
if not recall then
    io.stderr:write(string.format("keys=%d gross_lua_kib_per_key=%.3f\n",count,kib/count))
end
