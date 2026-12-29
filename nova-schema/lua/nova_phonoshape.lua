-- 智能音形。只在独立方案下加载；普通拼音和形码不读本模块的数据。
local decode = require("nova_ps_decode")
local undo = require("nova_undo")
local dicts = require("nova_dicts")
local phrases_ok, phrases = pcall(require, "nova_phrases")
if not phrases_ok then phrases = nil end
local qp_ok, quanpin = pcall(require, "nova_quanpin")
if not qp_ok then quanpin = nil end
local M = {}
local SEP = string.char(31)
local FILE = "nova_phonoshape_choices.tsv"
local store = require("nova_store").new({
    name=FILE, check_seconds=3, max_entries=5000,
    parse=function(line)
        local key,n=line:match("^([a-z:]+\t[a-z]+\t[%a;'/`]+\t[^\t]+)\t(%d+)$")
        if key then return {key=key,n=math.min(1000,tonumber(n))} end
    end,
    format=function(v) return v.key.."\t"..v.n end,
    key=function(v) return v.key end,
})
local freq,cuts,habits,revision={},{},{},0
local function reindex()
    freq,cuts,habits={},{},{}
    revision=revision+1
    for _,v in ipairs(store.entries) do
        -- 用户主动消歧时的选择也用于下次不带 / 的同一串小写编码。
        local key=v.key:gsub("/","")
        local weight=v.n*(v.key:find("[/A-Z`]") and 2 or 1)
        freq[key]=(freq[key] or 0)+weight
        local name,z,raw=key:match("^([^\t]+)\t([^\t]+)\t([^\t]+)")
        if name then
            local cut=table.concat({name,z,raw},"\t")
            cuts[cut]=(cuts[cut] or 0)+weight
            local h=habits[name] or {0,0,0}
            habits[name]=h
            if #z==2 and raw:match("^[a-z;]+$") and #raw>=2 and #raw<=4 then
                h[#raw-1]=h[#raw-1]+math.min(8,weight)
            end
        end
    end
end

local function proof(layout,p)
    local rows={}
    while p.token do
        local t=p.token
        rows[#rows+1]=table.concat({layout.name,t.z,t.raw,t.text},"\t")
        p=p.prev
    end
    return table.concat(rows,"\n")
end

function M.commit(ctx)
    if ctx:get_property("nova_learn_off")=="1" or ctx.input~=ctx:get_property("nova_tree_input") then return end
    local id=ctx:get_property("nova_ps_pick")
    if id=="" or ctx:get_commit_text()~=ctx:get_property("nova_ps_text_"..id) then return end
    local records=ctx:get_property("nova_ps_proof_"..id)
    if records=="" then return end
    store:load(true)
    undo.touch(FILE,store,reindex)
    local keys={}
    -- Explicit corrections count more; repeated passive confirmations saturate.
    local manual=ctx:get_property("nova_ps_manual")=="1" or ctx:get_property("nova_ps_pins")~=""
    local delta=manual and 3 or 1
    for key in records:gmatch("[^\n]+") do keys[key]=delta end
    for i=#store.entries,1,-1 do
        local v=store.entries[i]
        if keys[v.key] then
            local cap=manual and 1000 or 8
            keys[v.key]=math.max(v.n,math.min(v.n+delta,cap))
            table.remove(store.entries,i)
        end
    end
    for key in records:gmatch("[^\n]+") do
        if keys[key] then
            store.entries[#store.entries+1]={key=key,n=keys[key]}
            keys[key]=nil
        end
    end
    store:save()
    reindex()
end

local function clear(ctx)
    for i=1,9 do
        for _,part in ipairs({"proof","text","score","tree","readings","pairs"}) do
            ctx:set_property("nova_ps_"..part.."_"..i,"")
        end
    end
    for _,k in ipairs({"nova_ps_focus","nova_ps_pins","nova_ps_pick","nova_cursor","nova_tree_input",
            "nova_tree","nova_ps_mode","nova_ps_focus_text","nova_ps_proposals","nova_ps_count",
            "nova_ps_query","nova_ps_mask","nova_ps_prefill","nova_ps_manual","nova_ps_locks","nova_ps_tail_word","nova_alt_label_start"}) do
        ctx:set_property(k,"")
    end
end
M.clear=clear

local function pins(ctx)
    local out={}
    for a,b,ch in ctx:get_property("nova_ps_pins"):gmatch("(%d+):(%d+):([^\n]+)") do
        out[tonumber(a)]={to=tonumber(b),text=ch}
    end
    return out
end

local function save(ctx,selected)
    local lines={}
    for a,v in pairs(selected) do lines[#lines+1]=a..":"..v.to..":"..v.text end
    table.sort(lines)
    ctx:set_property("nova_ps_pins",table.concat(lines,"\n"))
end

local function tree(raw,p,paths,focus)
    local lines={}
    for i,b in ipairs(p.blocks) do
        local e=b.edge
        local selected=i==focus
        local overview=focus==0 and i==1 and #paths>1
        local flag=(e.pin and "1" or "0")..(selected and "f" or overview and "o" or "").."a0"
        local row={flag,e.from,e.to,raw:sub(e.from+1,e.to),b.text..SEP}
        if selected then
            for j,word in ipairs(e.chars) do
                if j>8 then break end
                row[#row+1]=table.concat({word[1],"",e.to,e.from},SEP)
            end
        elseif overview then
            for _,other in ipairs(paths) do
                if other~=p then row[#row+1]=table.concat({other.text,"",#raw,0},SEP) end
            end
        end
        lines[#lines+1]=table.concat(row,"\t")
    end
    if p.tail~="" then
        local flags=#p.tail==1 and "0a0" or "0ta0"
        lines[#lines+1]=table.concat({flags,#raw-#p.tail,#raw,p.tail,p.tail..SEP},"\t")
    end
    return table.concat(lines,"\n")
end

-- Slash positions are one-based, edge starts zero-based. These are session
-- intervals only: they are never stored in the user's preference file.
local function locks(ctx)
    local result={}
    for pos,start in ctx:get_property("nova_ps_locks"):gmatch("(%d+):(%d+)") do
        result[tonumber(pos)]=tonumber(start)
    end
    return result
end

local function save_locks(ctx,map)
    local rows={}
    for pos,start in pairs(map) do rows[#rows+1]=pos..":"..start end
    table.sort(rows)
    ctx:set_property("nova_ps_locks",table.concat(rows,","))
end

-- A pending initial is a separate display hypothesis, never a decoded word.
-- Use the previous *winning* snapshot, not the dictionary leader. It has no
-- learning proof, cannot feed the beam, and lives for just one extra key.
local function pending(raw,previous,paths,preference,prior,layout,history)
    local lead = layout and layout.lead or ""
    local best = paths[1]
    -- 全拼未完成半截音节（1–5 键，如 zhongg 里的 g）：从历史帧保住已完成前文，避免闪烁。
    if layout and layout.is_quanpin and best and best.tail ~= "" and best.tail:match("^[a-z]+$") then
        local done_len = #raw - #best.tail
        local frame = history and done_len > 0 and history[done_len]
        local prev_path = frame and frame.raw == raw:sub(1, done_len) and frame.path
        if prev_path and prev_path.tail == "" and #prev_path.blocks > 0 then
            local path = { blocks = prev_path.blocks, text = prev_path.text, tail = best.tail, score = best.score }
            table.insert(paths, 1, path)
            paths[9] = nil
            return true
        end
    end
    if not previous or previous.tail~="" then return false end
    local last_ch=raw:sub(-1)
    local is_lead_tail=last_ch=="`" or (lead~="" and last_ch==lead)
    if not is_lead_tail and not last_ch:match("%l") then return false end
    local n=#previous.blocks
    local last=previous.blocks[n]
    if not last then return false end
    if is_lead_tail then
        if #best.tail==1 and last.edge.to==#raw-1 then
            local path={blocks=previous.blocks,text=previous.text,tail=last_ch,score=best.score}
            table.insert(paths,1,path)
            paths[9]=nil
            return true
        end
        return false
    end
    if layout and layout.is_quanpin then return false end
    local tail=best.blocks[#best.blocks]
    if tail and tail.edge.to==#raw and tail.edge.force then return false end
    -- A lone initial cannot by itself add a complete syllable. If a
    -- different cut borrows a letter from a well-supported shape prefix,
    -- let the previous snapshot compete for this key only. Do not replace
    -- a complete pure reading or a real dictionary tail with this guess.
    if n>=3 and #raw-1>2*n+1 and not raw:find("[^a-z;]")
        and #best.blocks>n and #raw>2*#best.blocks
        and best.token and #best.token.edges==1
        and tail and tail.edge.to==#raw and tail.edge.from~=last.edge.from
        and prior and prior.text==previous.text and prior.score-best.score>=math.log(100)
        and best.text:sub(1,#previous.text)~=previous.text then
        return "mixed"
    end
    -- Even-length mixed input can still end in a new initial. When
    -- splitting it would rewrite earlier syllables, let the LM compare a
    -- one-key continuation. Do not compete with a shape which extends the
    -- very same last syllable or with a longer complete reading.
    -- A complete dictionary tail outranks a speculative pending initial;
    -- do not let a previously longer mis-segmentation hide a real word.
    -- A new complete pair normally wins. Allow the previous path to
    -- compete only on comparable shape evidence, or when the new cut
    -- destroys a dictionary-backed prefix with a large log-score drop.
    if n>=3 and #raw-1>2*n and not raw:find("[^a-z;]")
        and best.token and #best.token.edges==1
        and tail and tail.edge.to==#raw and #best.blocks==n
        and tail.edge.from~=last.edge.from and best.text~=previous.text then
        if #raw%2==0 and #last.edge.aux>0 and #tail.edge.aux==#last.edge.aux then
            return "mixed"
        end
        if prior and prior.text==previous.text and prior.token and #prior.token.edges>=2
            and prior.score-best.score>=math.log(100) then
            return "mixed"
        end
    end
    -- If there is no complete path at all, the previous LM selection
    -- is stronger evidence than the partial graph's dictionary leader.
    if #best.tail==1 and last.edge.to==#raw-1 and not raw:find("[^a-z;]") then
        local path={blocks=previous.blocks,text=previous.text,tail=raw:sub(-1),score=best.score}
        table.insert(paths,1,path)
        paths[9]=nil
        return true
    end
    if #last.edge.aux==1 and not last.edge.force then return false end
    if tail and tail.edge.to==#raw and #tail.edge.aux==2 then return false end
    if tail and #tail.edge.aux==1 and tail.edge.from==last.edge.from then
        local e=tail.edge
        if best.text==previous.text then return false end
        local count=e.chars[1][2]
        local base=last.edge.chars[1][2]
        local bonus=preference(e.z,raw:sub(e.from+1),tail.text)
        if bonus>=1 or (n==1 and count>=5000 and count>=base*0.075) then return false end
    end
    -- Don't hold back a complete mixed path after a prior ambiguous single
    -- shape. A clean pair boundary or a completed double shape is stable.
    if tail and tail.edge.aux=="" and #best.blocks>n then return false end
    local suffix=raw:match("[a-z;]+$") or ""
    if #suffix%2==0 and not last.edge.force then return false end
    -- A full *new* syllable after a different cut may be stronger than
    -- an accidental ordinary pair. Let the LM compare it with the prefix.
    if tail and tail.edge.to==#raw and tail.edge.aux=="" and not last.edge.force
        and #best.blocks>=n and #last.edge.aux==0 then return "compete" end
    for j,p in ipairs(paths) do
        if p.text==previous.text then
            table.remove(paths,j)
            table.insert(paths,1,p)
            return true
        end
    end
    local path={blocks=previous.blocks,text=previous.text,tail=raw:sub(-1),score=best.score}
    table.insert(paths,1,path)
    paths[9]=nil
    return true
end

-- 第九项只供手选。先找模型对上轮首选的另一种续写；若整个前缀消失，
-- 可接本轮首提议的末字。其他前缀必须两轮都有证据。绝不回流评分或历史。
local function continuation(ctx,raw,paths,frame)
    if #paths~=8 or not frame then return end
    local base,last=paths[1],frame.path.text
    local n=#base.blocks
    local prev_to=n>=2 and base.blocks[n-1] and base.blocks[n-1].edge.to
    if not prev_to or frame.raw~=raw:sub(1,prev_to) or #last==0 then return end
    local present,prefixes={},{}
    for _,p in ipairs(paths) do
        present[p.text]=true
        if #p.blocks==n then prefixes[p.text:sub(1,utf8.offset(p.text,-1)-1)]=true end
    end
    local best,fallback,tail
    for text in ctx:get_property("nova_ps_proposals"):gmatch("[^\n]+") do
        if utf8.len(text)==n then
            local pos=utf8.offset(text,-1)
            local prefix=text:sub(1,pos-1)
            tail=tail or text:sub(pos)
            if not present[text] then
                if prefix==last then best=text;break end
                if not fallback and frame.options[prefix] and not prefixes[prefix] then fallback=text end
            end
        end
    end
    if not prefixes[last] and tail then best=best or last..tail end
    local text=best or fallback
    if not text or present[text] then return end
    local blocks={}
    for i,b in ipairs(base.blocks) do
        blocks[i]={edge=b.edge,text=text:sub(utf8.offset(text,i),utf8.offset(text,i+1)-1)}
    end
    paths[9]={text=text,blocks=blocks,tail="",score=base.score,prev={},
              token={text=text,z=decode.readings(base),raw=raw}}
end

-- 只读查 script_translator 的简拼词表（nova_wx_jp）：
-- 1) 全拼含声母简拼（无法切为完整全拼时，如 wm/zgr/zhonggr）；
-- 2) 双拼「大写或其它」模式、非完整双拼时的声母简拼备选（完整双拼零打扰）。
local function query_jianpin(env, ctx, layout, raw, paths, covered)
    if layout.mode ~= "explicit" or raw:find("[^a-z']") or (ctx:get_property("nova_ps_pins") or "") ~= "" then
        return paths, covered, false
    end
    local jp_code, unit_ranges
    if layout.is_quanpin then
        if covered == #raw or not quanpin or not quanpin._tokenize then return paths, covered, false end
        local fz = layout.fuzzy and next(layout.fuzzy) and layout.fuzzy or nil
        local ok, units = pcall(quanpin._tokenize, raw, "", false, "quanpin", fz)
        if not ok or type(units) ~= "table" or #units == 0 then return paths, covered, false end
        local parts, has_abbr, pos = {}, false, 0
        unit_ranges = {}
        for _, u in ipairs(units) do
            if u.kind == "g" then return paths, covered, false end
            if u.kind == "j" then has_abbr = true end
            if u.code and u.code ~= "" then
                parts[#parts + 1] = u.code
                unit_ranges[#unit_ranges + 1] = { from = pos, to = pos + #u.raw, z = u.code }
            end
            pos = pos + #u.raw
        end
        if not has_abbr or #parts == 0 then return paths, covered, false end
        jp_code = table.concat(parts)
    else
        if not raw:match("^[a-z]+$") or #raw < 2 or #raw > 8 then return paths, covered, false end
        -- 完整双拼零打扰。
        if decode.sp_pair_to_zrm(ctx, raw) ~= nil then return paths, covered, false end
        local imap = layout.initial_map
        if not imap then return paths, covered, false end
        local parts = {}
        unit_ranges = {}
        for i = 1, #raw do
            local zi = imap[raw:sub(i, i)]
            if not zi then return paths, covered, false end
            local code = zi .. "V"
            parts[#parts + 1] = code
            unit_ranges[#unit_ranges + 1] = { from = i - 1, to = i, z = code }
        end
        jp_code = table.concat(parts)
    end

    if not env.jp_translator and Component and Component.Translator then
        local ok_tr, tr = pcall(Component.Translator, env.engine, "", "script_translator@translator")
        if ok_tr then env.jp_translator = tr end
    end
    if not env.jp_translator or not Segment or not Set then return paths, covered, false end
    local jp_seg = Segment(0, #jp_code)
    jp_seg.tags = Set { "abc" }
    local ok_q, xlation = pcall(function() return env.jp_translator:query(jp_code, jp_seg) end)
    if not ok_q or not xlation then return paths, covered, false end
    local want_len = #unit_ranges
    local hits, seen = {}, {}
    for _, p in ipairs(paths) do if p.tail == "" then seen[p.text] = true end end
    local checked = 0
    for cand in xlation:iter() do
        checked = checked + 1
        if checked > 24 then break end
        if cand._end == #jp_code and utf8.len(cand.text) == want_len and not seen[cand.text] then
            seen[cand.text] = true
            local blocks = {}
            local idx = 0
            for _, cp in utf8.codes(cand.text) do
                idx = idx + 1
                local r = unit_ranges[idx]
                local ch = utf8.char(cp)
                blocks[idx] = {
                    edge = { from = r.from, to = r.to, z = r.z, aux = "", force = false, slash = false, chars = { { ch, 1 } } },
                    text = ch,
                }
            end
            hits[#hits + 1] = {
                text = cand.text, blocks = blocks, tail = "",
                score = (paths[1] and paths[1].score or 0) - 0.3 * (#hits),
                prev = {}, token = { text = cand.text, z = jp_code, raw = raw },
                no_proof = true,
            }
            if #hits >= (covered < #raw and 6 or 3) then break end
        end
    end
    if #hits == 0 then return paths, covered, false end
    if covered < #raw then
        return hits, #raw, true
    end
    -- 已有合法完整路径（如双拼硬错键纠错）：简拼词只作为只读备选挂在末尾，不抢首位。
    local out = {}
    for _, p in ipairs(paths) do out[#out + 1] = p end
    for _, h in ipairs(hits) do
        if #out >= 8 then break end
        h.score = (out[#out] and out[#out].score or 0) - 1.5
        out[#out + 1] = h
    end
    return out, covered, false
end

-- librime may stop consuming a translation before the last yield. Finish
-- the entire graph-building frame first: a suspended coroutine should keep
-- candidate strings, not every old beam, edge and history snapshot.
local function compose(raw,env)
    local ctx=env.engine.context
    local layout=decode.layout(ctx)
    if not layout then return end
    if store:load(false) then reindex() end
    dicts.sync(ctx)
    local function preference(z,keys,text)
        keys=keys:gsub("/","")
        local prefix=table.concat({layout.name,z,keys},"\t")
        local exact=freq[prefix.."\t"..text] or 0
        local h=habits[layout.name]
        local style=0
        if h and #z==2 and #keys>=3 and #keys<=4 then
            style=0.35*h[#keys-1]/(16+h[1]+h[2]+h[3])
        end
        return 2*math.log(1+exact)+math.min(0.8,0.25*math.log(1+(cuts[prefix] or 0)))+style
    end
    local stamp=table.concat({layout.name,layout.mode or "",layout.lead or "",
        layout.is_quanpin and (ctx:get_property("nova_fuzzy") or "") or "",
        ctx:get_property("nova_ps_pins"),ctx:get_property("nova_plugins_gen") or "",
        dicts.generation(),revision},"|")
    local old=ctx:get_property("nova_tree_input")
    if env.ps_stamp~=stamp or old=="" then
        env.ps_history,env.ps_last,env.ps_edit,env.ps_anchor={},nil,nil,nil
        env.ps_stamp=stamp
    end
    local history=env.ps_history
    local prev=env.ps_last
    if prev and prev.raw==old then
        local winner=prev.paths[tonumber(ctx:get_property("nova_ps_pick")) or 1]
        if winner then
            -- Only the visible blocks are needed for pending initials. Do
            -- not retain old beam chains after a mid-sentence edit.
            local frame={raw=old,path={text=winner.text,tail=winner.tail,blocks=winner.blocks}}
            if prev.ranked and #winner.blocks<=63 and decode.is_pure(winner) then
                frame.options={}
                for i,p in ipairs(prev.paths) do
                    if i>8 then break end
                    if decode.is_pure(p) then frame.options[p.text]=true end
                end
            end
            history[#old]=frame
        end
    end
    local mask=ctx:get_property("nova_ps_locks")
    -- 在句中插入再删掉一个键，不应永久丢失该位置之后的前缀证据。
    -- 只保留一个编辑起点，不缓存候选或分数。原键和锁区间都恢复时，
    -- 用原历史重新解码；普通追加和末尾退格不额外复制历史。
    local edit=env.ps_edit
    if edit and edit.raw==raw and edit.mask==mask then
        history,env.ps_edit,env.ps_anchor=edit.history,nil,nil
        env.ps_history=history
    elseif not edit and prev and prev.raw==old and raw:sub(1,#old)~=old and old:sub(1,#raw)~=raw then
        env.ps_edit={raw=old,mask=prev.mask,history=history}
        local winner=prev.paths[tonumber(ctx:get_property("nova_ps_pick")) or 1]
        if not env.ps_anchor and winner and winner.tail=="" and #winner.blocks>=2 then
            env.ps_anchor={text=winner.text,blocks=winner.blocks}
        end
        history={}
        for size,frame in pairs(env.ps_edit.history) do history[size]=frame end
        env.ps_history=history
    elseif edit and ctx:get_property("nova_cursor")=="" then
        env.ps_edit=nil
    end
    if #raw<#old or raw:sub(1,#old)~=old then
        for size,frame in pairs(history) do
            if size>#raw or frame.raw~=raw:sub(1,size) then history[size]=nil end
        end
    end
    local prefix=history[#raw-1]
    local previous=prefix and prefix.raw==raw:sub(1,-2) and prefix.path
    local cache_stamp=stamp.."|"..mask
    if env.ps_cache_stamp~=cache_stamp then
        env.ps_cache,env.ps_cache_stamp={},cache_stamp
    end
    local cur_pins = pins(ctx)
    local paths,covered=decode.decode(layout,raw,cur_pins,preference,env.ps_cache,locks(ctx))
    if env.ps_anchor and ctx:get_property("nova_cursor")=="" and #raw>#old
        and raw:sub(1,#old)==old and raw:sub(-1)~="/" and #paths[1].blocks>#env.ps_anchor.blocks then
        env.ps_anchor=nil
    end
    local cross_hit = false
    paths, covered, cross_hit = decode.suffix_locate(layout, raw, paths, covered, history, preference, cur_pins)
    local jp_only = false
    if not cross_hit then
        paths, covered, jp_only = query_jianpin(env, ctx, layout, raw, paths, covered)
    end
    -- Scores before model proposal/term bonuses, both from this graph.
    local preceding=env.ps_cache.beam[#raw-1]
    local held=(cross_hit or jp_only) and false or pending(raw,previous,paths,preference,preceding and preceding[1],layout,history)
    local frame
    if not cross_hit and not jp_only and held~=true and covered==#raw then
        frame=decode.expand(ctx,paths,raw,preference,layout,history,env.ps_anchor)
        if held=="compete" or held=="mixed" then
            local found
            for _,p in ipairs(paths) do
                if p.text==previous.text then found=p;break end
            end
            if not found then
                found={blocks=previous.blocks,text=previous.text,tail=raw:sub(-1),score=paths[1].score}
                paths[math.min(8,#paths+1)]=found
            end
            if held=="compete" then
                found.score=paths[1].score+1.2
            end
        end
    end
    if not cross_hit and not jp_only and held~=true and covered==#raw then
        for _,path in ipairs(paths) do path.score=path.score+decode.term_bonus(path) end
    end
    env.ps_last={raw=raw,paths=paths,mask=mask}
    ctx:set_property("nova_ps_tail_word",(not cross_hit and not jp_only and paths[1].token) and paths[1].token.text or "")
    local focus=tonumber(ctx:get_property("nova_ps_focus")) or 0
    if focus>0 then
        local current=ctx:get_property("nova_ps_focus_text")
        for j,p in ipairs(paths) do
            if p.text==current then paths[1],paths[j]=p,paths[1];break end
        end
        if not paths[1].blocks[focus] then focus=0 end
    end
    local rank=held~=true and focus==0 and covered==#raw and not jp_only
    env.ps_last.ranked=rank and mask=="" and not cross_hit and ctx:get_property("nova_ps_pins")==""
    if env.ps_last.ranked then continuation(ctx,raw,paths,frame) end
    ctx:set_property("nova_tree_input",raw)
    ctx:set_property("nova_ps_pick","1")
    ctx:set_property("nova_ps_mode",layout.name)
    ctx:set_property("nova_ps_count",tostring(#paths))
    ctx:set_property("nova_ps_focus",focus>0 and tostring(focus) or "")
    ctx:set_property("nova_alt_label_start",require("nova_hotkeys").number_one_commits(ctx) and "2" or "")
    local texts={}
    for i,p in ipairs(paths) do
        texts[i]=p.text
        local snapshot=tree(raw,p,paths,focus)
        ctx:set_property("nova_ps_tree_"..i,snapshot)
        ctx:set_property("nova_ps_text_"..i,p.text)
        ctx:set_property("nova_ps_readings_"..i,rank and i<=8 and not p.cross_suffix and decode.readings(p) or "")
        local delta,supported
        if rank and i>1 and i<=8 and not layout.is_quanpin and #raw==2*#p.blocks and #raw<=32 then
            delta,supported=decode.pair_delta(paths[1],p)
        end
        ctx:set_property("nova_ps_pairs_"..i,supported and tostring(delta) or "")
        ctx:set_property("nova_ps_score_"..i,tostring(p.score-paths[1].score))
        ctx:set_property("nova_ps_proof_"..i,(p.tail=="" and not p.no_proof) and proof(layout,p) or "")
        if i==1 then ctx:set_property("nova_tree",snapshot) end
    end
    return texts,rank
end

function M.translate(raw,seg,env)
    -- 局部编辑移动 librime 光标时会同步请求两次临时前缀。
    -- 它们不是用户退格后的整串，不能用来裁掉后半句的历史。
    if raw~=env.engine.context.input then return end
    local texts,rank=compose(raw,env)
    if not texts then
        yield(Candidate("nova_ps_raw",seg._start,seg._end,raw,"音形词典不可用"))
        return
    end
    for i,text in ipairs(texts) do
        local c=Candidate(rank and i<=8 and "nova_ps" or "nova_ps_local",seg._start,seg._end,text,"")
        c.preedit=raw
        yield(c)
    end
end

function M.seg(segmentation, ctx)
    local raw=segmentation.input
    if segmentation:get_current_start_position()~=0 or not raw:match("^[a-z][%a;'/`%[]*$") then return true end
    -- 空输入引导类符号插件（o 引导如 orq/ofh/obq）与置顶自定义短语直接放行给标准通道。
    if ctx and phrases and raw:match("^[a-z]+$") then
        if (phrases.is_symbol_code and phrases.is_symbol_code(ctx, raw))
            or (phrases.has_top_phrase and phrases.has_top_phrase(ctx, raw)) then
            return true
        end
    end
    local s=Segment(0,#raw)
    s.tags=Set{"nova_ps"}
    segmentation:add_segment(s)
    return false
end

local function displayed(ctx)
    local list={}
    for line in ctx:get_property("nova_tree"):gmatch("[^\n]+") do
        local flag,a,b,code,body=line:match("^([^\t]+)\t(%d+)\t(%d+)\t([^\t]+)\t(.+)$")
        if flag and not flag:find("t") and #code>=2 then
            local choices={}
            for text in body:gmatch("\t([^\31]+)\31") do choices[#choices+1]=text end
            list[#list+1]={from=tonumber(a),to=tonumber(b),choices=choices}
        end
    end
    return list
end

local function pick(ctx,n)
    local seg=ctx.composition:back()
    if not seg or seg.menu:prepare(n+1)<=n then return end
    local top=seg.menu:get_candidate_at(0)
    local cand=seg.menu:get_candidate_at(n)
    -- 中英混输或短语候选排入列表时，避免用错位索引覆写音形树或误写入中文学习表。
    if not cand or (cand.type~="nova_ps" and cand.type~="nova_ps_local")
        or (top and top.type~="nova_ps" and top.type~="nova_ps_local") then
        ctx:set_property("nova_ps_pick","")
        ctx:select(n)
        return
    end
    local total=tonumber(ctx:get_property("nova_ps_count")) or 0
    local id
    for i=1,total do
        if ctx:get_property("nova_ps_text_"..i)==cand.text then id=i;break end
    end
    if not id then
        local winner=tonumber(ctx:get_property("nova_ps_pick"))
        if not winner then return end
        id=n>=winner and n+1 or n
        if id>total then return end
    end
    ctx:set_property("nova_ps_manual","1")
    ctx:set_property("nova_ps_pick",tostring(id))
    ctx:set_property("nova_tree",ctx:get_property("nova_ps_tree_"..id))
    ctx:select(n)
end

function M.keys(key,ctx)
    if key:release() or key:super() or key:alt() or key:ctrl() or ctx:get_option("ascii_mode") then return 2 end
    local k,raw=key.keycode,ctx.input
    if raw~="" and not raw:match("^[a-z][%a;'/`%[]*$") then return 2 end
    if raw=="" and (k<97 or k>122 or key:shift()) then return 2 end
    local seg=not ctx.composition:empty() and ctx.composition:back() or nil
    local in_ps_seg=not seg or seg:has_tag("nova_ps")
    if raw~="" and not in_ps_seg and (k==32 or (k>=49 and k<=57) or k==0xff09 or k==0xfe20 or k==0xff1b) then
        return 2
    end
    local focus=tonumber(ctx:get_property("nova_ps_focus")) or 0
    local cursor=math.min(#raw,tonumber(ctx:get_property("nova_cursor")) or #raw)
    if k==0xff09 or k==0xfe20 or k==0xffd1 then
        local blocks=displayed(ctx)
        if #blocks==0 then return 1 end
        if k==0xffd1 then
            focus=0
            for i,b in ipairs(blocks) do if cursor<=b.to then focus=i;break end end
        elseif key:shift() or k==0xfe20 then focus=focus<=1 and #blocks or focus-1
        else focus=focus%#blocks+1 end
        ctx:set_property("nova_ps_focus_text",ctx:get_property("nova_ps_text_"..ctx:get_property("nova_ps_pick")))
        ctx:set_property("nova_ps_focus",tostring(focus))
        ctx:refresh_non_confirmed_composition()
        return 1
    end
    if k>=49 and k<=57 then
        local first=ctx:get_property("nova_alt_label_start")=="2" and 50 or 49
        if k<first then ctx:commit();return 1 end
        local n=k-first+1
        if focus>0 then
            local b=displayed(ctx)[focus]
            if b and b.choices[n] then
                local p=pins(ctx)
                p[b.from]={to=b.to,text=b.choices[n]}
                save(ctx,p)
                ctx:set_property("nova_ps_focus","")
                ctx:refresh_non_confirmed_composition()
            end
        else pick(ctx,n) end
        return 1
    end
    if k==0xff1b then
        if focus>0 then ctx:set_property("nova_ps_focus","");ctx:refresh_non_confirmed_composition()
        else ctx:clear() end
        return 1
    end
    if k==32 then ctx:commit();return 1 end
    if k==0xff51 or k==0xff53 or k==0xff50 or k==0xff57 then
        local at=k==0xff50 and 0 or k==0xff57 and #raw or cursor+(k==0xff51 and -1 or 1)
        ctx:set_property("nova_cursor",at>=#raw and "" or tostring(math.max(at,0)))
        ctx:set_property("nova_ps_focus","")
        ctx:refresh_non_confirmed_composition()
        return 1
    end
    local ins=k>=32 and k<=126 and string.char(k) or ""
    if key:shift() then ins=ins:upper() end
    local remove,lock=0,nil
    if k==0xff08 or k==0xffff then
        if k==0xff08 then cursor=cursor-1 end
        if cursor<0 or cursor>=#raw then return 1 end
        remove=1
    elseif ins=="/" then
        local layout=decode.layout(ctx)
        if not layout then return 2 end
        if layout.lead=="/" and layout.mode=="explicit" then
            -- 前置 / 引导模式：直接收入编码串（停用后置 / 锁区间），要求前面有已输入内容。
            if cursor==0 then return 2 end
        else
            local prefix=raw:sub(1,cursor).."/"
            local current=locks(ctx)
            local starts={}
            for _,b in ipairs(displayed(ctx)) do
                if b.to==cursor and b.to-b.from>=3 then current[cursor+1]=b.from end
                if b.to<=cursor then starts[b.to]=true end
            end
            -- When the displayed tail is pure, prefer a legal interpretation
            -- starting on an existing visible boundary. Double shape wins ties.
            if not current[cursor+1] and starts[cursor-3] and not starts[cursor-4] then
                current[cursor+1]=cursor-3
            end
            local _,n,chosen=decode.decode(layout,prefix,pins(ctx),function() return 0 end,{},current)
            lock=chosen[cursor+1]
            if n~=#prefix then
                -- 不让未匹配的 / 被 speller 吞进编码区，交给原标点处理器。
                ctx:commit()
                return 2
            end
        end
    elseif ins==";" then
        local layout=decode.layout(ctx)
        if not layout then return 2 end
        local as_sp = (not layout.is_quanpin) and layout.sp and layout.sp[raw:sub(cursor,cursor)..";"] ~= nil
        local as_lead = layout.mode=="explicit" and layout.lead==";" and not layout.has_semi and cursor>0
        if not as_sp and not as_lead then return 2 end
    elseif ins=="[" then
        local layout=decode.layout(ctx)
        if not layout or layout.mode~="explicit" or layout.lead~="[" or cursor==0 then return 2 end
    elseif not ins:match("^[%a'`]$") then
        if ins=="." or ins=="@" or ins==":" then
            if ins=="@" or raw=="www" or raw=="http" or raw=="https" or
               raw=="ftp" or raw=="file" or raw=="mailto" then return 2 end
        end
        if ins~="" then ctx:commit() end
        return 2
    end
    local next_raw=raw:sub(1,cursor)..ins..raw:sub(cursor+remove+1)
    -- 64 个双辅音节已用满 256 键。每个音节还可以有一个 /；
    -- 分隔标记不应挤掉下一音节，非标记键的预算保持不变。
    if #next_raw>320 or (#next_raw>256 and #next_raw:gsub("/","")>256) then return 1 end
    local updated={}
    for a,v in pairs(pins(ctx)) do
        if v.to<=cursor then updated[a]=v
        elseif a>=cursor+remove then
            local d=#ins-remove
            updated[a+d]={to=v.to+d,text=v.text}
        end
    end
    local shifted={}
    for pos,start in pairs(locks(ctx)) do
        if pos<=cursor then shifted[pos]=start
        elseif start>=cursor+remove then
            local d=#ins-remove
            shifted[pos+d]=start+d
        end
    end
    if lock then shifted[cursor+1]=lock end
    save_locks(ctx,shifted)
    save(ctx,updated)
    ctx:set_property("nova_ps_focus","")
    local at=cursor+#ins
    ctx:set_property("nova_cursor",at>=#next_raw and "" or tostring(at))
    if next_raw=="" then ctx:clear()
    elseif cursor==#raw and remove==0 then ctx:push_input(ins)
    else
        -- 始终保留原始按键；只在编辑位置插入或删除用户指定的一个键。
        ctx.caret_pos=cursor+remove
        if remove>0 then ctx:pop_input(remove) else ctx:push_input(ins) end
        ctx.caret_pos=#next_raw
    end
    return 1
end
return M
