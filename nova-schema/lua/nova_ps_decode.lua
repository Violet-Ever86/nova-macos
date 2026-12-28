-- 音形专用只读词典。按首两个音节分页；所有会话共用一份有界缓存。
local M = {}
local keymaps = {}
local learned = require("nova_learned")
local dicts = require("nova_dicts")
local index, lex, pages, order, tables = nil, nil, {}, {}, {}
local names, name_prefix, syllables = {}, {}, {}
local function init()
    if index then return true end
    local dir = rime_api.get_shared_data_dir()
    local root = dir .. "/nova_aux/phonoshape."
    local f = io.open(root .. "idx", "rb")
    if not f then return false end
    local data = f:read("a")
    f:close()
    if not data or data=="" then return false end
    -- Only the s rows are needed. Do not initialize ordinary-session
    -- bigrams, spelling correction, fuzzy tables or plugin state here.
    f = io.open(dir .. "/nova_quanpin.txt", "r")
    if not f then return false end
    for line in f:lines() do
        if line:sub(1,2)=="b\t" then break end
        local py,z=line:match("^s\t(%l+)\t(%l%l)\t")
        if py then syllables[py]=z end
    end
    f:close()
    lex = io.open(root .. "lex", "rb")
    if not lex then return false end
    index = data
    f=io.open(root.."names","r")
    if f then
        for line in f:lines() do
            local z,text=line:match("^(%l+)\t([^\t]+)$")
            if z and #z>=6 and #z<=16 and utf8.len(text)==#z/2 then
                local set=names[z] or {}
                set[#set+1]=text
                names[z]=set
                for j=4,#z-2,2 do name_prefix[z:sub(1,j)]=true end
            end
        end
        f:close()
    end
    return true
end

-- The on-disk index is sorted by ASCII key. Search byte offsets in the
-- original string instead of allocating a table per row on the first key.
local function position(key)
    local lo,hi=1,#index+1
    while lo<hi do
        local mid=(lo+hi)//2
        local at=(index:find("\n",mid,true) or #index)+1
        if at>=hi then at=lo end
        local k,off,size,next_at=index:match("^(%l+)\t(%d+)\t(%d+)\r?\n?()",at)
        if not k then return end
        if k==key then return tonumber(off),tonumber(size) end
        if k<key then lo=next_at else hi=at end
    end
end

-- Internal test seam: compare every sorted row with its seek position.
M._position=position

local function page(key)
    if pages[key]~=nil then return pages[key] or nil end
    local off,size=position(key)
    if #order>=1024 then pages[table.remove(order,1)]=nil end
    order[#order+1]=key
    if not off then pages[key]=false;return end
    lex:seek("set",off)
    local data=lex:read(size)
    local t = {prefix = {}}
    for code, entries in data:gmatch("(%l+)\t([^\n]+)") do
        t[code] = entries
        for i = 4, #code-2, 2 do t.prefix[code:sub(1,i)] = true end
    end
    pages[key]=t
    return t
end

local function lookup(code)
    local bucket = page(code:sub(1,4))
    local hits = bucket and bucket[code]
    if type(hits) == "string" then
        local words = {}
        for text, freq in hits:gmatch("([^\t]+):(%d+)") do
            words[#words+1] = {text, tonumber(freq)}
        end
        bucket[code], hits = words, words
    end
    return hits, bucket and bucket.prefix[code]
end

local schemes = {zrm=true, flypy=true, mspy=true, sogou=true}
local shapes = {zrm=true, flypy=true, moqi=true}
function M.layout(ctx)
    local sp, aux = ctx:get_property("nova_ps_sp"), ctx:get_property("nova_ps_aux")
    if not schemes[sp] or not shapes[aux] or not init() then return end
    local root = rime_api.get_shared_data_dir() .. "/plugins/"
    if not tables[aux] then
        local f = io.open(root .. "aux-" .. aux .. "/codes.tsv", "r")
        if not f then return end
        local t = {}
        for line in f:lines() do
            local c, codes = line:match("^([^\t]+)\t([a-z,]+)")
            if c then t[c] = "," .. codes end
        end
        f:close()
        tables[aux] = t
    end
    -- 只读随包键表，不能覆盖普通双拼会话已解析的同名插件或回退到用户目录。
    if not keymaps[sp] then
        local f=io.open(root..sp.."/keys.tsv","r")
        if not f then return end
        local map={}
        for line in f:lines() do
            local pair,py=line:match("^([a-z;][a-z;])\t([a-z]+)")
            if pair then map[pair]=py end
        end
        f:close()
        keymaps[sp]=map
    end
    return {name=sp .. ":" .. aux, sp=keymaps[sp], aux=tables[aux],
            codes=syllables}
end

local function matches(layout, edge, ch)
    return (not edge.pin or edge.pin == ch) and
        (edge.aux == "" or (layout.aux[ch] or ""):find("," .. edge.aux, 1, true))
end

-- 边使用 0 基、左闭右开的原始按键坐标。/ 归前一条带辅助码的边，' 不得跨越。
local function edges(layout, raw, pos, pins)
    local pair = raw:sub(pos+1,pos+2)
    local z = layout.codes[layout.sp[pair]]
    local out = {}
    if not z then return out end
    local list = lookup(z)
    if not list then return out end
    local rest = raw:sub(pos+3)
    local tick = rest:sub(1,1) == "`"
    if tick then rest = rest:sub(2) end
    local upper = rest:match("^%u") ~= nil
    local explicit = upper or tick
    local max = #(rest:match(upper and "^%u%u?" or "^%l%l?") or "")
    for n = explicit and max or 0, max do
        local aux = rest:sub(1,n):lower()
        local at = pos+2+n+(tick and 1 or 0)
        local mark = raw:sub(at+1,at+1)
        local stop = at + ((mark=="'" or mark=="/") and 1 or 0)
        local valid = (mark ~= "/" or n > 0) and not (tick and n == 0)
        for p, pin in pairs(pins) do
            if pos < pin.to and stop > p and (p ~= pos or stop ~= pin.to) then valid=false end
        end
        if valid then
            local e = {from=pos,to=stop,z=z,aux=aux,force=explicit or mark=="/",
                       slash=mark=="/",pin=pins[pos] and pins[pos].text, chars={}}
            for _, word in ipairs(list) do
                if matches(layout,e,word[1]) then
                    e.chars[#e.chars+1] = word
                    if #e.chars == 12 then break end
                end
            end
            if #e.chars > 0 then
                -- A selective shape is stronger evidence than a common radical.
                local discount = n>0 and math.min(0.42,0.10*math.log(#list/#e.chars)) or 0
                e.cost = e.force and 0 or n*1.65-discount
                out[#out+1]=e
            end
        end
    end
    return out
end

-- Pair statistics only live as long as their dictionary page.
local pairs_by_list=setmetatable({},{__mode="k"})
local function pair_score(z,text)
    local list=lookup(z)
    if not list then return 0 end
    local scores=pairs_by_list[list]
    if not scores then
        scores={}
        for _,v in ipairs(list) do
            if not scores[v[1]] then scores[v[1]]=0.16*math.log(1+v[2]) end
        end
        pairs_by_list[list]=scores
    end
    return scores[text] or 0
end

-- Most expansions are discarded. Build the full strings only for ties
-- and survivors; a head is always settled before its children are created.
local function state_text(p)
    if not p.text then p.text=p.prev.text..p.token.text end
    return p.text
end

local function state_key(p)
    if not p.key then p.key=p.prev.key..":"..p.token.z end
    return p.key
end

local function better(a,b)
    if a.score ~= b.score then return a.score>b.score end
    local x,y=state_text(a),state_text(b)
    if x~=y then return x<y end
    return state_key(a)<state_key(b)
end

-- 每个位置只保留有竞争力的状态；纯双拼不能被较短的音形路径挤掉。
local function prune(paths,limit,pool)
    table.sort(paths,better)
    local seen,out,plain,shape = {},{}
    for _,p in ipairs(paths) do
        if p.plain and not plain then plain=p end
        if not p.plain and not shape then shape=p end
        if #out<limit and not seen[state_text(p)] then
            seen[p.text]=true
            out[#out+1]=p
        end
        if plain and shape and #out==limit then break end
    end
    if plain and not seen[state_text(plain)] then out[limit]=plain end
    if shape and not seen[state_text(shape)] then out[limit]=shape end
    -- Only recycle rejected, not-yet-linked expansions. Never recycle
    -- the 32 retained heads when selecting the eight display paths.
    if pool then
        for _,p in ipairs(out) do
            state_key(p)
            p.kept=true
        end
        for _,p in ipairs(paths) do
            if p.kept then
                p.kept=nil
            elseif #pool<416 then
                p.text,p.key,p.prev,p.token=nil,nil,nil,nil
                pool[#pool+1]=p
            end
        end
    end
    return out
end

local function allow(layout,parts,text)
    if utf8.len(text)~=#parts then return false end
    local i=0
    for _,cp in utf8.codes(text) do
        i=i+1
        if not matches(layout,parts[i],utf8.char(cp)) then return false end
    end
    return true
end

-- 把一条词典匹配当作一条跨音节边；只展开仍有前缀的部分。
local function words(layout,graph,start,frozen,emit)
    local parts,budget={},192
    -- 先为其他切分保留前三个音节的搜索额度（每层至多三条边）。
    -- 有个人词库时，即便第一条路径的深搜耗尽额度，也不能挤掉单辅和双辅。
    local function walk(pos,code,penalty,plain,reserved)
        local edges=graph[pos]
        if not edges or #parts>=8 or budget<=reserved then return end
        local per_sibling=#parts==0 and 13 or #parts==1 and 4 or #parts==2 and 1 or 0
        for i,e in ipairs(edges) do
            if budget<=reserved then return end
            budget=budget-1
            local z=code..e.z
            local cost=penalty+e.cost
            if #parts>0 and #e.aux==2 and #parts[#parts].aux==2 then cost=cost-3.5 end
            local pure=plain and e.aux==""
            parts[#parts+1]=e
            local hits,more=lookup(z)
            local count=0
            local function add(text,weight,checked)
                if checked or allow(layout,parts,text) then
                    emit(e.to,text,z,parts,math.log(1+weight)-17.8-cost,pure)
                    count=count+1
                end
            end
            if e.to>frozen and #parts>1 then
                for _,name in ipairs(names[z] or {}) do add(name,70000) end
                for _,item in ipairs(learned.lookup(z) or {}) do
                    if not item.rejected then add(item.text,50000*math.min(item.picks or 1,5)) end
                end
                for _,item in ipairs(dicts.lookup(z) or {}) do
                    add(item[1],item[3] and 70000 or math.max(1,item[2]))
                end
            end
            for _,v in ipairs(e.to<=frozen and {} or #parts==1 and e.chars or hits or {}) do
                add(v[1],v[2],#parts==1)
                if count>=12 then break end
            end
            if #parts==1 or more or name_prefix[z] or (#parts<6 and (learned.has_any() or dicts.has_any())) then
                walk(e.to,z,cost,pure,reserved+(#edges-i)*per_sibling)
            end
            parts[#parts]=nil
        end
    end
    walk(start,"",0,true,0)
end

function M.decode(layout,raw,pins,preference,cache,locks)
    learned.refresh()
    if cache.generation~=learned.generation() then
        cache.generation=learned.generation()
        cache.raw,cache.beam=nil,nil
    end
    local graph,reachable={}, {[0]=true}
    local last=0
    for pos=0,#raw-1 do
        if reachable[pos] then
            local key=raw:sub(pos+1,pos+6)
            local old=cache[pos]
            local es=old and old.key==key and old.edges or edges(layout,raw,pos,pins)
            cache[pos]={key=key,edges=es}
            graph[pos]=es
            for _,e in ipairs(es) do
                reachable[e.to]=true
                last=math.max(last,e.to)
            end
        end
    end
    -- A slash remembers an interval, never its character. If an edit has
    -- invalidated that interval, prefer the longest remaining legal suffix.
    local chosen={}
    for i=1,#raw do
        if raw:sub(i,i)=="/" then
            local best
            local preferred=locks and locks[i]
            for p=math.max(0,i-6),i-1 do
                for _,e in ipairs(graph[p] or {}) do
                    if e.to==i and e.slash and (not best or p==preferred or
                        (best.from~=preferred and #e.aux>#best.aux)) then best=e end
                end
            end
            if best then
                chosen[i]=best.from
                for p=math.max(0,i-6),i-1 do
                    local keep={}
                    for _,e in ipairs(graph[p] or {}) do
                        if e.to~=i or e==best then keep[#keep+1]=e end
                    end
                    if graph[p] then graph[p]=keep end
                end
            end
        end
    end
    local beam={[0]={{text="",key="",score=0,plain=true}}}
    -- 新键只改变后缀。保留公共前缀内的 beam；重查跨界词，不复用末尾显式码。
    local old,common=cache.raw or "",0
    while common<math.min(#old,#raw) and raw:byte(common+1)==old:byte(common+1) do
        common=common+1
    end
    local frozen=math.max(0,common-1)
    -- Lowercase appends create edges ending at the new boundary, but
    -- never consume the preceding edge. Explicit markers can change it.
    if common==#old and #raw==common+1 and raw:match("[a-z;]$")
        and not raw:find("[^a-z;]") and not learned.has_any() and not dicts.has_any() then
        frozen=common
    end
    local pool=cache.pool or {}
    cache.pool=pool
    for i=1,frozen do beam[i]=cache.beam[i] end
    for pos=math.max(0,frozen-47),last-1 do
        if beam[pos] then
            local heads=pos<=frozen and beam[pos] or prune(beam[pos],32,pool)
            beam[pos]=heads
            words(layout,graph,pos,frozen,function(stop,text,z,parts,weight,plain)
                local bucket=beam[stop] or {}
                beam[stop]=bucket
                local rawpart=raw:sub(pos+1,stop)
                local bonus=preference(z,rawpart,text)
                local token={text=text,z=z,edges={table.unpack(parts)},raw=rawpart}
                for _,head in ipairs(heads) do
                    local score=head.score+weight+bonus
                    -- 连续使用双辅是切分证据，单处重码仍保留双拼真词优势。
                    if head.token and #parts[1].aux>0 then
                        local prev=head.token.edges
                        local n=#prev[#prev].aux
                        if n==2 and #parts[1].aux==2 then score=score+3.5
                        elseif n>0 then score=score+0.6 end
                    end
                    if head.token and #parts==1 and #head.token.edges==1 then
                        score=score+pair_score(head.token.z..z,head.token.text..text)
                    end
                    local slot=#pool
                    local state=pool[slot] or {}
                    if slot>0 then pool[slot]=nil end
                    state.score,state.prev,state.token,state.plain=score,head,token,plain and head.plain
                    bucket[#bucket+1]=state
                end
                if #bucket>384 then beam[stop]=prune(bucket,32,pool) end
            end)
        end
    end
    while not beam[last] do last=last-1 end
    if last>frozen then beam[last]=prune(beam[last],32,pool) end
    cache.beam,cache.raw=beam,raw
    local paths=prune(beam[last],8)
    for n,state in ipairs(paths) do
        local path={text=state.text,score=state.score,token=state.token,prev=state.prev,blocks={}}
        paths[n]=path
        local h=path
        while h.token do
            local i=#h.token.edges
            for j=i,1,-1 do
                local e=h.token.edges[j]
                local text=h.token.text:sub(utf8.offset(h.token.text,j), (utf8.offset(h.token.text,j+1) or #h.token.text+1)-1)
                path.blocks[#path.blocks+1]={edge=e,text=text}
            end
            h=h.prev
        end
        local blocks=path.blocks
        for i=1,#blocks//2 do
            local j=#blocks-i+1
            blocks[i],blocks[j]=blocks[j],blocks[i]
        end
        path.tail=raw:sub(last+1)
        path.text=path.text..path.tail
    end
    return paths,last,chosen
end

-- 终排按快照取标准读音，不能借用最后一次模型查询的切分。
-- 混输的模型提议已经按掩码筛选。多音词表只列部分读法，不能据此
-- 压低整条混输路径。纯音路径中，用户固定的字也不参与校验。
function M.readings(path)
    local codes={}
    for i,b in ipairs(path.blocks) do
        local e=b.edge
        if e.aux~="" then return "" end
        codes[i]=e.pin and "--" or e.z
    end
    return table.concat(codes)
end

-- 只复核纯双拼、仅一字不同的整句。左右字对共用词典页缓存，
-- 句中改字必须左右字对都支持；句尾必须有左证。句首允许右侧中性，
-- 由模型保留上文已出现的首字。返回分差和是否允许无上文复核。
function M.pair_delta(anchor,other)
    local a,b=anchor.blocks,other.blocks
    if #a~=#b or #a<3 or #a>16 or anchor.tail~="" or other.tail~="" then return 0 end
    local changed
    for i,x in ipairs(a) do
        local y=b[i]
        if x.edge.z~=y.edge.z or x.edge.aux~="" or y.edge.aux~="" or x.edge.pin or y.edge.pin then return 0 end
        if x.text~=y.text then
            if changed then return 0 end
            changed=i
        end
    end
    if not changed then return 0 end
    local delta,supported=0,true
    for i=math.max(1,changed-1),math.min(#a-1,changed) do
        local z=a[i].edge.z..a[i+1].edge.z
        local diff=pair_score(z,a[i].text..a[i+1].text)-pair_score(z,b[i].text..b[i+1].text)
        if diff<0 or (diff==0 and changed~=1) then supported=false end
        delta=delta+math.max(-0.6,math.min(0.6,diff))
    end
    return delta,supported
end

-- 模型提议会借用纯音路径的分数，但不能照搬其中长词的词频。
-- 仅当提议改掉词内一个字时，对比同一读音下的整词证据。
local function word_cost(base,blocks)
    local cost,at=0,#blocks
    local anchor=base.blocks
    -- 合成候选可能只有整句凭证，没有可定位的词典边。
    while base and base.token and base.token.edges do
        local t=base.token
        local n=#t.edges
        local first=at-n+1
        if n>=3 and blocks[first].text==anchor[first].text then
            local changes=0
            for i=first+1,at do
                if blocks[i].text~=anchor[i].text then
                    changes=changes+1
                    if changes>1 then break end
                end
            end
            if changes==1 then
                local alt=""
                for i=first,at do alt=alt..blocks[i].text end
                local a,b=0,0
                for _,v in ipairs(lookup(t.z) or {}) do
                    if v[1]==t.text then a=v[2] end
                    if v[1]==alt then b=v[2] end
                end
                -- 词尾可能是下一个词的开头。替代词未收录时，只保护
                -- 首尾都对齐、仅内部一字不同的长词，不能惩罚跨词切分。
                local interior=n>=4 and blocks[at].text==anchor[at].text
                if a>b and (b>0 or interior) then
                    local weight=math.log((1+a)/(1+b))
                    -- 未收录的内部改字按相邻字对数放大证据。
                    if b==0 then weight=weight*(n-1) end
                    -- 只扣一次最大差值，不随句长累加。
                    cost=math.max(cost,weight)
                end
            end
        end
        at=at-n
        base=base.prev
    end
    return math.min(24,cost)
end

-- 只用纯音提议空出的两个名额。保留第四项；另一个优先保留词典与模型
-- 都找到的写法。两条次选在同一位置都支持词典时，可只改首选的这一字。
local function supplement(texts,base,existing)
    if #texts<4 then return end
    local extra
    for i=5,#texts do
        if existing[texts[i]] then extra=texts[i];break end
    end
    if not extra then
        local a,b,c=texts[1],texts[2],texts[3]
        local at,replacement
        for i,block in ipairs(base.blocks) do
            local start,stop=utf8.offset(a,i),utf8.offset(a,i+1)
            local ch=block.text
            if a:sub(start,stop-1)~=ch and b:sub(utf8.offset(b,i),utf8.offset(b,i+1)-1)==ch
                and c:sub(utf8.offset(c,i),utf8.offset(c,i+1)-1)==ch then
                if at then replacement=nil;break end
                at,replacement=i,a:sub(1,start-1)..ch..a:sub(stop)
            end
        end
        if replacement then
            extra=replacement
            for i=1,4 do if texts[i]==extra then extra=nil;break end end
        end
    end
    texts[5]=extra or texts[5]
end

-- 只查看上一轮完整纯双拼的候选。稳定度按连续完整音节计算，
-- 不把待定声母的重复显示算作一次支持。离光标越近，上限越低。
local function advance(texts,base,raw,history)
    if not history or #texts<4 or #raw<8 or raw:find("[^a-z;]") then return end
    local n=#base.blocks
    local frames={}
    for k=1,math.min(n-1,5) do
        local size=#raw-2*k
        local frame=history[size]
        if not frame or not frame.options or frame.raw~=raw:sub(1,size) then break end
        frames[k]=frame
    end
    if #frames<2 then return end
    local last=frames[1].path
    local function age(at)
        for k=2,#frames do
            local b=frames[k].path.blocks[at]
            if not b or b.text~=last.blocks[at].text then return k-1 end
        end
        return #frames
    end

    -- 逐字模型可能必须保留词典真词。给它同一尾词、不同前文的
    -- 选择，避免为保尾而整句退回词典。真实尾词与释放阈值不变。
    local tail=base.token and base.token.edges
    local anchor
    if tail and #tail>=2 and #tail<n and #frames>=3 then
        local first=n-#tail+1
        local prefix=texts[1]:sub(1,utf8.offset(texts[1],first)-1)
        if last.text:sub(1,#prefix)==prefix then
            for j=1,first-1 do
                if base.blocks[j].text~=last.blocks[j].text and age(j)>=3 then
                    anchor=prefix..base.token.text
                    break
                end
            end
        end
    end

    -- 旧备选必须有本轮右文支持：仅恢复一个词典也支持的稳定字，
    -- 其余位置（含新尾字）全部取自本轮同一提议。
    local function char(text,j)
        return text:sub(utf8.offset(text,j),utf8.offset(text,j+1)-1)
    end
    for i,text in ipairs(texts) do
        local at
        for j=1,n-2 do
            local ch=base.blocks[j].text
            if ch==last.blocks[j].text and char(text,j)~=ch and age(j)>=2 then
                if at then at=nil;break end
                at=j
            end
        end
        if at then
            local b=base.blocks[at]
            local start,stop=utf8.offset(text,at),utf8.offset(text,at+1)
            local alt=text:sub(1,start-1)..b.text..text:sub(stop)
            local prefix=alt:sub(1,utf8.offset(alt,-1)-1)
            if frames[1].options[prefix] and alt~=texts[1] and alt~=texts[2] and alt~=texts[3] then
                -- 召回不等于提权。仅首提议改写远端稳定字、两条次选
                -- 均反对且旧写法连续入围时，给有限的同音字频先验。
                local bonus
                if i==1 and age(at)>=3 and char(texts[2],at)==b.text and char(texts[3],at)==b.text
                    and frames[2].options[prefix:sub(1,utf8.offset(prefix,-1)-1)] then
                    local before,after=0,0
                    local rival=char(text,at)
                    for _,v in ipairs(lookup(b.edge.z) or {}) do
                        if v[1]==b.text then before=v[2] end
                        if v[1]==rival then after=v[2] end
                    end
                    if before>after and after>0 then
                        bonus=math.min(20,(age(at)+2)*math.log((1+before)/(1+after)))
                    end
                end
                return alt,bonus,anchor
            end
        end
    end
    return nil,nil,anchor
end

-- 只占用补充名额。前三条模型提议和原有词典、音形锚点不动。
local function reserve(texts,carry,anchor)
    local slot=5
    for _,extra in ipairs({carry or false,anchor or false}) do
        if extra then
            local found
            for j=1,5 do if texts[j]==extra then found=j;break end end
            if not found then texts[slot]=extra end
            if not found or found==slot then slot=slot-1 end
        end
    end
end

-- 先圈定需要保留的路径，再替换末尾候选。不能边去重边覆盖：
-- 模型首选可能恰好在词典第七位，若让后续提议覆盖该槽位就会丢掉首选。
function M.expand(ctx,paths,raw,preference,layout,history)
    local plain,shape
    local existing={}
    for _,p in ipairs(paths) do
        existing[p.text]=p
        local pure=true
        for _,b in ipairs(p.blocks) do
            if b.edge.pin then return end
            if b.edge.aux~="" then pure=false end
        end
        if pure then plain=plain or p else shape=shape or p end
    end
    local keep={[paths[1]]=true}
    if plain then keep[plain]=true end
    if shape then keep[shape]=true end
    local added={}
    local function propose(base,masked,limit)
        if not base or #base.blocks<3 or #base.blocks>64 then return end
        local codes,parts,masks={},{},{}
        for i,b in ipairs(base.blocks) do
            local e=b.edge
            codes[i],parts[i],masks[i]=e.z,e,"-"
            if masked and e.aux~="" then
                -- Filter before model pruning, not only after it. The 12
                -- dictionary display choices are not the legal character set.
                if not e.mask then
                    local chars={}
                    for _,v in ipairs(lookup(e.z)) do
                        if matches(layout,e,v[1]) then chars[#chars+1]=v[1] end
                    end
                    e.mask=table.concat(chars)
                end
                masks[i]=e.mask
            end
        end
        local z=table.concat(codes)
        -- 只在最后一轮查询时附带高位词典前缀。提示不含末字，
        -- 不进入模型提议、掩码和排序；模型不支持时按原顺序评分。
        local hints={}
        if #codes<=16 and (not masked or not plain) then
            local seen={}
            for _,p in ipairs(paths) do
                if #p.blocks>=2 and #p.blocks<=#codes then
                    local prefix=p.text:sub(1,utf8.offset(p.text,-1)-1)
                    if not seen[prefix] then
                        hints[#hints+1]=prefix
                        seen[prefix]=true
                        if #hints==5 then break end
                    end
                end
            end
        end
        ctx:set_property("nova_ps_prefill",table.concat(hints,"\n"))
        ctx:set_property("nova_ps_proposals","")
        ctx:set_property("nova_ps_mask",masked and table.concat(masks,"|") or "")
        ctx:set_property("nova_ps_query",z)
        local texts={}
        for text in ctx:get_property("nova_ps_proposals"):gmatch("[^\n]+") do
            if utf8.len(text)==#codes and (not masked or allow(layout,parts,text)) then
                texts[#texts+1]=text
                if #texts==(limit==5 and 10 or limit) then break end
            end
        end
        local carried,bonus,anchor
        if limit==5 then
            carried,bonus,anchor=advance(texts,base,raw,history)
            supplement(texts,base,existing)
            if carried or anchor then reserve(texts,carried,anchor) end
        end
        for i=1,math.min(#texts,limit) do
            local text,rank=texts[i],i-1
            local p=existing[text]
            local prior=base.score+(text==carried and bonus or -0.6*rank)
            if p then
                p.score=math.max(p.score,prior)
            else
                local blocks={}
                for i,b in ipairs(base.blocks) do
                    blocks[i]={edge=b.edge,text=text:sub(utf8.offset(text,i),utf8.offset(text,i+1)-1)}
                end
                if layout and not masked and base==paths[1] and #raw==#codes*2 then
                    prior=prior-word_cost(base,blocks)
                end
                p={text=text,blocks=blocks,tail="",score=prior+preference(z,raw,text),
                    token={text=text,z=z,raw=raw},prev={}}
                existing[text]=p
                added[#added+1]=p
            end
            keep[p]=true
        end
    end
    -- At most three dictionary anchors + five proposals. Plain and mixed
    -- queries have disjoint LM prefix caches; the ordinary beam is never used.
    local mixed=layout and shape and (not plain or shape.score>=plain.score-2)
    if mixed then
        propose(shape,true,plain and 2 or 3)
    end
    local spare=layout and not mixed and plain and plain==paths[1] and #raw==2*#plain.blocks and #raw<=32
    propose(plain,false,spare and 5 or 3)
    local slot=8
    for _,p in ipairs(added) do
        while paths[slot] and keep[paths[slot]] do slot=slot-1 end
        paths[math.min(#paths+1,slot)]=p
    end
end

-- Apply terminology evidence after merging proposals. Giving this bonus to
-- the source beam would also reward every unrelated model homophone.
function M.term_bonus(p)
    local bonus=0
    local sentence=p.text
    while p and p.token do
        local t=p.token
        local terms=names[t.z]
        if terms then
            for _,term in ipairs(terms) do
                if term==t.text then
                    -- A complete shipped label has independent evidence even
                    -- when short. Do not amplify a substring inside a sentence.
                    local exact=sentence==term and p.tail=="" and 12 or 0
                    bonus=bonus+1.6*#t.z+exact
                    break
                end
            end
        end
        local boost=dicts.lookup_boost(t.z)
        if boost then
            for _,entry in ipairs(boost) do
                if entry[1]==t.text then bonus=bonus+math.min(8,#t.z);break end
            end
        end
        p=p.prev
    end
    return bonus
end

return M
