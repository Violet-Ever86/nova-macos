-- 智能音形。只在独立方案下加载；普通拼音和形码不读本模块的数据。
local decode = require("nova_ps_decode")
local undo = require("nova_undo")
local dicts = require("nova_dicts")
local phrases_ok, phrases = pcall(require, "nova_phrases")
if not phrases_ok then phrases = nil end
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
        if t.z and t.z~="" and not t.z:find("[^a-z]") then
            rows[#rows+1]=table.concat({layout.name,t.z,t.raw,t.text},"\t")
        end
        p=p.prev
    end
    return table.concat(rows,"\n")
end

function M.commit(ctx)
    if ctx:get_property("nova_learn_off")=="1" or ctx.input~=ctx:get_property("nova_tree_input") then return end
    local cur_tree=ctx:get_property("nova_tree") or ""
    if ("\n"..cur_tree):find("\n[01]e") then return end
    local id=ctx:get_property("nova_ps_pick")
    local committed=ctx:get_commit_text()
    if id=="" or committed:find("%a") or committed~=ctx:get_property("nova_ps_text_"..id) then return end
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

local COLUMN_ALTS = 4

local function span_z(path, first, last)
    local parts = {}
    for j = first, last do
        local b = path.blocks[j]
        parts[#parts + 1] = b and b.edge and b.edge.z or ""
    end
    return table.concat(parts)
end

local function tree(ctx,layout,raw,p,paths,focus)
    local words = decode.segment_words(p, raw)
    local n_words = #words
    local overview_mode = ctx and (ctx:get_property("nova_overview_mode") or "") or ""
    local overview_allowed = overview_mode ~= "off" and overview_mode ~= "focus_only"
    -- 收集各词块来自竞争整句（前 8 条，忽略第 9 条手选续写噪声）的局部替换词，并区分真词与低分噪声。
    local rivals, real_rivals = {}, {}
    local cross_len = {}
    local n_chars = #p.blocks
    local has_sep = raw:find("'", 1, true) ~= nil
    local own_freqs = {}
    for k, w in ipairs(words) do
        own_freqs[k] = decode.word_freq(w.z, w.text)
    end
    local max_scan = math.min(8, #paths)
    for idx = 1, max_scan do
        local other = paths[idx]
        if other ~= p then
            local gap = (p.score or 0) - (other.score or 0)
            if #other.blocks ~= n_chars or other.tail ~= p.tail then
                -- 仅对单块短词保留有竞争力的异长候选，过滤极低分保底路径。
                if n_words == 1 and gap <= 6.0 then
                    cross_len[#cross_len + 1] = other
                elseif n_words >= 2 and other.tail == p.tail and gap <= 3.5 then
                    -- 多词长句中的高分异长读法（如某 4 键词块解成 1 字双辅）：按字节区间挂到对应词块，绝不污染成整句列表。
                    for k, w in ipairs(words) do
                        local a, b
                        for j, ob in ipairs(other.blocks) do
                            if ob.edge.from == w.from then a = j end
                            if ob.edge.to == w.to then b = j; break end
                        end
                        if a and b and a <= b then
                            local parts = {}
                            for j = a, b do parts[#parts + 1] = other.blocks[j].text end
                            local sub = table.concat(parts)
                            if sub ~= w.text then
                                local list = rivals[k] or {}
                                rivals[k] = list
                                local dup = false
                                for _, x in ipairs(list) do if x == sub then dup = true; break end end
                                if not dup then
                                    list[#list + 1] = sub
                                    local rlist = real_rivals[k] or {}
                                    real_rivals[k] = rlist
                                    rlist[#rlist + 1] = sub
                                end
                            end
                        end
                    end
                end
            else
                for k, w in ipairs(words) do
                    if other.blocks[w.first].edge.from == w.from and other.blocks[w.last].edge.to == w.to then
                        local parts = {}
                        for j = w.first, w.last do parts[#parts + 1] = other.blocks[j].text end
                        local sub = table.concat(parts)
                        if sub ~= w.text then
                            local list = rivals[k] or {}
                            rivals[k] = list
                            local dup = false
                            for _, x in ipairs(list) do if x == sub then dup = true; break end end
                            if not dup then
                                list[#list + 1] = sub
                                local other_z = span_z(other, w.first, w.last)
                                local sub_freq = decode.word_freq(other_z, sub)
                                local own_f = own_freqs[k]
                                local is_multi = w.last > w.first
                                local is_exact_orig = other_z ~= w.z and decode.is_pure(other)
                                    and (sub_freq > 0 or gap <= 5.5)
                                local competitive
                                if is_exact_orig then
                                    competitive = true
                                elseif is_multi then
                                    if own_f > 0 then
                                        competitive = sub_freq > 0 and (sub_freq >= own_f * 0.08 or gap < 0 or (gap <= 1.2 and sub_freq >= own_f * 0.01))
                                    else
                                        competitive = sub_freq > 0 or gap <= 2.0
                                    end
                                else
                                    competitive = sub_freq >= math.max(500, own_f * 0.25) and gap <= 2.0
                                end
                                if competitive then
                                    local rlist = real_rivals[k] or {}
                                    real_rivals[k] = rlist
                                    rlist[#rlist + 1] = sub
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    -- 双拼 explicit 弱软错键：孤立低频单字若经换序/邻键可与邻块成高频多字真词，仅挂橙块局部备选，不抢首选。
    local soft_alts = decode.soft_typo_alts(layout, raw, p, words)

    -- 仅对多词长句中存在真实竞争词或弱软错键备选的未固定块标橙（u）；单块短词（如 你/你好/我更/其中）保持平静蓝块。
    local last_pinned = 0
    local aux_idx = 0
    for k, w in ipairs(words) do
        if w.pinned then last_pinned = k end
        if n_words >= 2 and not w.pinned
            and ((real_rivals[k] and #real_rivals[k] > 0) or (soft_alts and soft_alts[k] and #soft_alts[k] > 0)) then
            w.uncertain = true
        end
        if w.force_aux then
            local cands = decode.word_alts(layout, p.blocks, w.first, w.last, w.text, 2)
            if #cands > 0 then aux_idx = k end
        end
    end

    local whole_overview = n_chars == 1 or n_words == 1 or (n_chars == 2 and has_sep)
    -- 预计算总览列的实际条目，无实质备选时不标 o，避免空挂或堆满低频散字。
    local overview_idx, overview_alts = 0, nil
    if focus == 0 then
        if aux_idx > 0 and #cross_len == 0 then
            local w = words[aux_idx]
            local seen = { [w.text] = true }
            local alts = {}
            if n_chars <= 2 then
                seen[p.text] = true
                for idx = 1, max_scan do
                    local other = paths[idx]
                    if other ~= p and #other.blocks == n_chars and not seen[other.text] then
                        seen[other.text] = true
                        alts[#alts + 1] = { text = other.text, from = 0, to = #raw }
                    end
                end
            else
                for _, sub in ipairs(rivals[aux_idx] or {}) do
                    if not seen[sub] and #alts < 7 then
                        seen[sub] = true
                        alts[#alts + 1] = { text = sub, from = w.from, to = w.to }
                    end
                end
                if #alts < 7 then
                    for _, sub in ipairs(decode.word_alts(layout, p.blocks, w.first, w.last, seen, 7 - #alts)) do
                        alts[#alts + 1] = { text = sub, from = w.from, to = w.to }
                    end
                end
            end
            if #alts > 0 then overview_idx, overview_alts = aux_idx, alts end
        elseif overview_allowed then
            if whole_overview then
                local seen = { [p.text] = true }
                local alts = {}
                if n_chars == 1 then
                    -- 纯单音节（#raw <= 2）保留最多 7 个同音字（满足数字键 1–7 直选）；
                    -- 已进入第 3/4 键或待定尾字母时最多 COLUMN_ALTS 条，并过滤低频生僻扩展区鬼字与带尾字母的半截项。
                    local lim = (#raw <= 2 and p.tail == "") and 7 or COLUMN_ALTS
                    for idx = 1, max_scan do
                        local other = paths[idx]
                        if other ~= p and not seen[other.text] and #alts < lim then
                            local keep = true
                            if p.tail ~= "" then
                                -- 正在敲下一音节声母（如 wog / wom / nih）：绝不挂带尾字母的项（我g），
                                -- 且仅保留真正高频的常用单字（如 uiy -> 式/诗/试/识），屏蔽 㦱/𢦴/𣂽 等生僻字。
                                if other.tail ~= "" then
                                    keep = false
                                elseif #other.blocks == 1 then
                                    local f = decode.word_freq(other.blocks[1].edge.z, other.blocks[1].text)
                                    keep = f >= 500
                                end
                            elseif #raw > 2 and #other.blocks == 1 then
                                local gap = (p.score or 0) - (other.score or 0)
                                local f = decode.word_freq(other.blocks[1].edge.z, other.blocks[1].text)
                                keep = f >= 500 or (f >= 50 and gap <= 4.0)
                            end
                            if keep then
                                seen[other.text] = true
                                alts[#alts + 1] = { text = other.text, from = 0, to = #raw }
                            end
                        end
                    end
                elseif #cross_len > 0 then
                    -- 单块短词异长竞争（如小写混输中 使用 vs 诗）：优先列有竞争力的异长候选，再用真词及软纠错原合法读法补齐至多 COLUMN_ALTS 条。
                    local w = words[1]
                    for idx = 1, max_scan do
                        local other = paths[idx]
                        if other ~= p and #other.blocks == n_chars and not seen[other.text] and #alts < COLUMN_ALTS then
                            local other_z = span_z(other, 1, n_chars)
                            if other_z ~= w.z and decode.is_pure(other) and decode.word_freq(other_z, other.text) > 0 then
                                seen[other.text] = true
                                alts[#alts + 1] = { text = other.text, from = 0, to = #raw }
                            end
                        end
                    end
                    for _, other in ipairs(cross_len) do
                        if not seen[other.text] and #alts < COLUMN_ALTS then
                            seen[other.text] = true
                            alts[#alts + 1] = { text = other.text, from = 0, to = #raw }
                        end
                    end
                    for idx = 1, max_scan do
                        local other = paths[idx]
                        if other ~= p and #other.blocks == n_chars and not seen[other.text] and #alts < COLUMN_ALTS then
                            local gap = (p.score or 0) - (other.score or 0)
                            local other_z = span_z(other, 1, n_chars)
                            local exact_alt = other_z ~= w.z and decode.is_pure(other) and gap <= 5.5
                            if decode.word_freq(w.z, other.text) > 0 or gap <= 1.5 or exact_alt then
                                seen[other.text] = true
                                alts[#alts + 1] = { text = other.text, from = 0, to = #raw }
                            end
                        end
                    end
                    if #alts < COLUMN_ALTS then
                        for _, sub in ipairs(decode.word_alts(layout, p.blocks, 1, n_chars, seen, COLUMN_ALTS - #alts)) do
                            alts[#alts + 1] = { text = sub, from = 0, to = #raw }
                        end
                    end
                elseif n_words == 1 then
                    -- 单块多字词（如 你好/其中/我更）：只列真词或极接近的同音词，最多 COLUMN_ALTS 条；无真词则零弹窗。
                    -- 若首选经软纠错得到，同时保留原合法读法真词（如 乳沟/彭宇）以便一键切回。
                    local w = words[1]
                    local exact_word_alts = {}
                    for idx = 1, max_scan do
                        local other = paths[idx]
                        if other ~= p and #other.blocks == n_chars and not seen[other.text] then
                            local other_z = span_z(other, 1, n_chars)
                            if other_z ~= w.z and decode.is_pure(other) and decode.word_freq(other_z, other.text) > 0 then
                                seen[other.text] = true
                                exact_word_alts[#exact_word_alts + 1] = { text = other.text, from = 0, to = #raw }
                            end
                        end
                    end
                    for _, item in ipairs(exact_word_alts) do
                        if #alts < COLUMN_ALTS then alts[#alts + 1] = item end
                    end
                    for idx = 1, max_scan do
                        local other = paths[idx]
                        if other ~= p and #other.blocks == n_chars and not seen[other.text] and #alts < COLUMN_ALTS then
                            local gap = (p.score or 0) - (other.score or 0)
                            local other_z = span_z(other, 1, n_chars)
                            local exact_alt = other_z ~= w.z and decode.is_pure(other) and gap <= 5.5
                            if decode.word_freq(w.z, other.text) > 0 or gap <= 1.5 or exact_alt then
                                seen[other.text] = true
                                alts[#alts + 1] = { text = other.text, from = 0, to = #raw }
                            end
                        end
                    end
                    if #alts < COLUMN_ALTS then
                        for _, sub in ipairs(decode.word_alts(layout, p.blocks, 1, n_chars, seen, COLUMN_ALTS - #alts)) do
                            alts[#alts + 1] = { text = sub, from = 0, to = #raw }
                        end
                    end
                else
                    -- 带显式隔音符的 2 字输入（如 ye'ui）：仅列相近 2 字备选，不跨越分隔符，最多 COLUMN_ALTS 条。
                    for idx = 1, max_scan do
                        local other = paths[idx]
                        if other ~= p and #other.blocks == n_chars and not seen[other.text] and #alts < COLUMN_ALTS then
                            local gap = (p.score or 0) - (other.score or 0)
                            if gap <= 2.5 then
                                seen[other.text] = true
                                alts[#alts + 1] = { text = other.text, from = 0, to = #raw }
                            end
                        end
                    end
                end
                if #alts > 0 then overview_idx, overview_alts = 1, alts end
            else
                -- 多词长句：从最后一个已选词块右边起，挑最左 1 个真实分歧或弱软错键的橙块挂局部词备选（最多 COLUMN_ALTS 条）。
                for k = last_pinned + 1, n_words do
                    local has_rivals = real_rivals[k] and #real_rivals[k] > 0
                    local has_soft = soft_alts and soft_alts[k] and #soft_alts[k] > 0
                    if words[k].uncertain and (has_rivals or has_soft) then
                        local w = words[k]
                        local seen = { [w.text] = true }
                        local alts = {}
                        if has_soft then
                            for _, item in ipairs(soft_alts[k]) do
                                if not seen[item.text] and #alts < COLUMN_ALTS then
                                    seen[item.text] = true
                                    alts[#alts + 1] = item
                                end
                            end
                        end
                        if has_rivals then
                            for _, sub in ipairs(real_rivals[k]) do
                                if not seen[sub] and #alts < COLUMN_ALTS then
                                    seen[sub] = true
                                    alts[#alts + 1] = { text = sub, from = w.from, to = w.to }
                                end
                            end
                        end
                        if #alts < COLUMN_ALTS then
                            for _, sub in ipairs(decode.word_alts(layout, p.blocks, w.first, w.last, seen, COLUMN_ALTS - #alts)) do
                                alts[#alts + 1] = { text = sub, from = w.from, to = w.to }
                            end
                        end
                        if #alts > 0 then overview_idx, overview_alts = k, alts; break end
                    end
                end
            end
        end
    end

    local lines = {}
    for k, w in ipairs(words) do
        local selected = k == focus
        local is_aux_show = focus == 0 and aux_idx == k and overview_idx == k
        local overview = focus == 0 and overview_idx == k
        local flag = (w.pinned and "1" or "0")
            .. (selected and "f" or overview and "o" or "")
            .. (is_aux_show and "x" or "")
            .. ((w.uncertain and not selected and not is_aux_show) and "u" or "")
            .. "a0"
        -- 第 4 列用空格标出块内真实音节边界（供 nova-ui 正确切分变长小写辅码/全拼字母行，避免 wopheni 错切为 wo ph en i）。
        local code_parts = {}
        for j = w.first, w.last do
            local e = p.blocks[j].edge
            code_parts[#code_parts + 1] = raw:sub(e.from + 1, e.to)
        end
        local code_col = #code_parts > 1 and table.concat(code_parts, " ")
            or (#code_parts[1] ~= 2 and (code_parts[1] .. " ") or code_parts[1])
        local row = { flag, w.from, w.to, code_col, w.text .. SEP }
        if selected then
            -- 焦点词块：先列弱软错键纠错词与竞争词，再用词典同音词补齐（最多 8 条）。
            local seen = { [w.text] = true }
            local alt_items = {}
            if soft_alts and soft_alts[k] then
                for _, item in ipairs(soft_alts[k]) do
                    if not seen[item.text] and #alt_items < 8 then
                        seen[item.text] = true
                        alt_items[#alt_items + 1] = item
                    end
                end
            end
            for _, sub in ipairs(real_rivals[k] or {}) do
                if not seen[sub] and #alt_items < 8 then
                    seen[sub] = true
                    alt_items[#alt_items + 1] = { text = sub, from = w.from, to = w.to }
                end
            end
            for _, sub in ipairs(rivals[k] or {}) do
                if not seen[sub] and #alt_items < 8 then
                    seen[sub] = true
                    alt_items[#alt_items + 1] = { text = sub, from = w.from, to = w.to }
                end
            end
            if #alt_items < 8 then
                for _, sub in ipairs(decode.word_alts(layout, p.blocks, w.first, w.last, seen, 8 - #alt_items)) do
                    alt_items[#alt_items + 1] = { text = sub, from = w.from, to = w.to }
                end
            end
            for _, item in ipairs(alt_items) do
                row[#row + 1] = table.concat({ item.text, "", item.to, item.from }, SEP)
            end
        elseif overview and overview_alts then
            for _, item in ipairs(overview_alts) do
                row[#row + 1] = table.concat({ item.text, "", item.to, item.from }, SEP)
            end
        end
        lines[#lines + 1] = table.concat(row, "\t")
    end
    if p.tail ~= "" and (#words == 0 or #p.tail > 1) then
        local flags = #p.tail == 1 and "0a0" or "0ta0"
        lines[#lines + 1] = table.concat({ flags, #raw - #p.tail, #raw, p.tail, p.tail .. SEP }, "\t")
    end
    return table.concat(lines, "\n")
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

local QP_INITIAL_KEY = {
    b="b", p="p", m="m", f="f", d="d", t="t", n="n", l="l",
    g="g", k="k", h="h", j="j", q="q", x="x", r="r", z="z",
    c="c", s="s", y="y", w="w", zh="v", ch="i", sh="u",
}

local QP_SYLL_ALIAS = { nue = "nve", lue = "lve" }
for _, initial in ipairs({ "j", "q", "x", "y" }) do
    for _, final in ipairs({ "", "e", "an", "n" }) do
        QP_SYLL_ALIAS[initial .. "v" .. final] = initial .. "u" .. final
    end
end
local QP_SHORTHAND_UO = decode.QP_SHORTHAND_UO or {}

-- 全拼简拼确定性切分（精确全拼音节优先，含 13 组省介音简化，不让纠错表吞并后继声母；单独尾声母留给半截音节）。
local function qp_jianpin_units(qp_code_map, raw)
    local n = #raw
    local dp = { [0] = { cost = 0, abbr = 0, count = 0 } }
    for i = 0, n - 1 do
        local cur = dp[i]
        if cur then
            if raw:sub(i + 1, i + 1) == "'" then
                local nxt = dp[i + 1]
                if not nxt or cur.cost < nxt.cost then
                    dp[i + 1] = { cost = cur.cost, abbr = cur.abbr, count = cur.count, prev = i, skip = true }
                end
            else
                local max_l = math.min(6, n - i)
                for len = 1, max_l do
                    local chunk = raw:sub(i + 1, i + len)
                    if chunk:find("'", 1, true) then break end
                    local canon = QP_SYLL_ALIAS[chunk] or chunk
                    local z = qp_code_map[canon]
                    local sh = not z and QP_SHORTHAND_UO[chunk] or nil
                    local sz = sh and qp_code_map[sh] or nil
                    local cand_cost, cand_abbr, cand_code
                    if z then
                        cand_cost, cand_abbr, cand_code = cur.cost - 0.01 * len, cur.abbr, z
                    elseif sz then
                        cand_cost, cand_abbr, cand_code = cur.cost + 0.05 - 0.01 * len, cur.abbr, sz
                    elseif len <= 2 and QP_INITIAL_KEY[chunk] then
                        cand_cost, cand_abbr, cand_code = cur.cost + 1.0 - 0.01 * len, cur.abbr + 1, QP_INITIAL_KEY[chunk] .. "V"
                    end
                    if cand_code then
                        local j = i + len
                        local nxt = dp[j]
                        if not nxt or cand_cost < nxt.cost - 1e-9 then
                            dp[j] = {
                                cost = cand_cost, abbr = cand_abbr, count = cur.count + 1,
                                prev = i, from = i, to = j, z = cand_code, is_abbr = (z == nil and sz == nil),
                            }
                        end
                    end
                end
            end
        end
    end
    local tail = dp[n]
    if not tail or tail.abbr == 0 or tail.count < 2 then return nil end
    -- 仅末尾有一个未打完声母且前面全是完整音节（如 nihaosh / zhongg）时不当简拼，留给半截音节保前缀。
    if tail.abbr == 1 and tail.is_abbr then return nil end
    local rev = {}
    local idx = n
    local pending_to = nil
    while idx > 0 do
        local node = dp[idx]
        if not node then return nil end
        if node.skip then
            pending_to = pending_to or idx
        else
            rev[#rev + 1] = { from = node.from, to = pending_to or node.to, z = node.z, is_abbr = node.is_abbr }
            pending_to = nil
        end
        idx = node.prev
    end
    local out = {}
    for i = #rev, 1, -1 do out[#out + 1] = rev[i] end
    return out
end

-- 双拼 explicit 含隔音符 ' 的简拼切分（如 wo'm -> wo + mV，ye'ui 全完整对返回 nil 零打扰）。
local function sp_sep_units(layout, raw)
    if not raw:find("'", 1, true) then return nil end
    local imap = layout.initial_map
    if not imap or not layout.sp then return nil end
    local units, abbr_count = {}, 0
    local pos, n = 0, #raw
    while pos < n do
        local sep = raw:find("'", pos + 1, true)
        local seg_end = sep and (sep - 1) or n
        local seg_str = raw:sub(pos + 1, seg_end)
        if #seg_str == 0 then
            if #units > 0 and sep then units[#units].to = sep end
            pos = sep or n
        elseif #seg_str == 1 then
            local zi = imap[seg_str]
            if not zi then return nil end
            units[#units + 1] = { from = pos, to = sep or seg_end, z = zi .. "V", is_abbr = true }
            abbr_count = abbr_count + 1
            pos = sep or n
        else
            local all_full = (#seg_str % 2 == 0)
            local full_list
            if all_full then
                full_list = {}
                for j = 0, #seg_str - 2, 2 do
                    local pair = seg_str:sub(j + 1, j + 2)
                    local py = layout.sp[pair]
                    local z = py and layout.codes[py]
                    if not z then all_full = false; break end
                    full_list[#full_list + 1] = { from = pos + j, to = pos + j + 2, z = z, is_abbr = false }
                end
            end
            if all_full then
                for _, u in ipairs(full_list) do units[#units + 1] = u end
                if sep and #units > 0 then units[#units].to = sep end
            else
                for j = 0, #seg_str - 1 do
                    local ch = seg_str:sub(j + 1, j + 1)
                    local zi = imap[ch]
                    if not zi then return nil end
                    units[#units + 1] = { from = pos + j, to = pos + j + 1, z = zi .. "V", is_abbr = true }
                    abbr_count = abbr_count + 1
                end
                if sep and #units > 0 then units[#units].to = sep end
            end
            pos = sep or n
        end
    end
    if abbr_count == 0 or #units < 2 then return nil end
    return units
end

local function jp_query(tr, jp_code, want_len, max_hits, no_sentence)
    if not tr or not Segment or not Set or not jp_code or jp_code == "" then return {} end
    local jp_seg = Segment(0, #jp_code)
    jp_seg.tags = Set { "abc" }
    local ok_q, xlation = pcall(function() return tr:query(jp_code, jp_seg) end)
    if not ok_q or not xlation then return {} end
    local out, seen, checked = {}, {}, 0
    for cand in xlation:iter() do
        checked = checked + 1
        if checked > 32 then break end
        if cand._end == #jp_code and utf8.len(cand.text) == want_len
            and (not no_sentence or cand.type ~= "sentence")
            and not seen[cand.text] then
            seen[cand.text] = true
            out[#out + 1] = { text = cand.text, is_word = cand.type ~= "sentence" }
            if #out >= max_hits then break end
        end
    end
    return out
end

local function assign_jp_groups(tr, run_units, text, gid_state)
    local m = #run_units
    local gids = {}
    if m <= 4 then
        gid_state.next = gid_state.next + 1
        for i = 1, m do gids[i] = gid_state.next end
        return gids
    end
    local chars = {}
    for _, cp in utf8.codes(text) do chars[#chars + 1] = utf8.char(cp) end
    local i = 1
    while i <= m do
        local matched = 1
        for len = math.min(4, m - i + 1), 2, -1 do
            local sub_parts, sub_txt = {}, {}
            for k = i, i + len - 1 do
                sub_parts[#sub_parts + 1] = run_units[k].z
                sub_txt[#sub_txt + 1] = chars[k]
            end
            local want = table.concat(sub_txt)
            local hits = jp_query(tr, table.concat(sub_parts), len, 6, true)
            local found = false
            for _, h in ipairs(hits) do
                if h.text == want then found = true; break end
            end
            if found then matched = len; break end
        end
        gid_state.next = gid_state.next + 1
        for k = i, i + matched - 1 do gids[k] = gid_state.next end
        i = i + matched
    end
    return gids
end

local function make_jp_blocks(run_units, text, gids, pinned)
    local blocks, idx = {}, 0
    for _, cp in utf8.codes(text) do
        idx = idx + 1
        local r = run_units[idx]
        local ch = utf8.char(cp)
        blocks[idx] = {
            edge = {
                from = r.from, to = r.to, py_len = r.to - r.from, z = r.z,
                aux = "", force = false, slash = false,
                jp = true, jp_group = gids and gids[idx] or nil,
                pin = pinned and ch or nil,
                chars = { { ch, 1 } },
            },
            text = ch,
        }
    end
    return blocks
end

-- 将简拼切分拆为完整音节段与简拼段，分段解码（支持 pins 与邻字整词吸收）后确定性合成为完整路径。
local function compose_jp_segments(tr, layout, raw, unit_ranges, cur_pins, preference)
    local runs = {}
    for _, u in ipairs(unit_ranges) do
        local last = runs[#runs]
        if last and last.is_abbr == u.is_abbr then
            last.units[#last.units + 1] = u
        else
            runs[#runs + 1] = { is_abbr = u.is_abbr, units = { u } }
        end
    end
    -- 简拼段向左右吸收相邻完整音节以组成词典整词：
    -- 1) 优先三向整词（如 wei + sh + me -> 为什么）；
    -- 2) 其次右向整词（如 zai + sh + me -> 在 + 什么，优于 在世/再说 + 么）；
    -- 3) 最后左向整词（如 zhong + gr -> 中国人）。
    local i = 1
    while i <= #runs do
        local r = runs[i]
        if r.is_abbr and #r.units <= 6 then
            local prev = i > 1 and (not runs[i - 1].is_abbr) and runs[i - 1] or nil
            local nxt = i < #runs and (not runs[i + 1].is_abbr) and runs[i + 1] or nil
            local left_u = prev and prev.units[#prev.units] or nil
            local right_u = nxt and nxt.units[1] or nil
            local can_left = left_u and raw:sub(left_u.to, left_u.to) ~= "'" and not (cur_pins and cur_pins[left_u.from])
            local can_right = right_u and raw:sub(r.units[#r.units].to, r.units[#r.units].to) ~= "'" and not (cur_pins and cur_pins[right_u.from])
            local r_parts = {}
            for _, u in ipairs(r.units) do r_parts[#r_parts + 1] = u.z end
            local r_code = table.concat(r_parts)
            local absorbed_left, absorbed_right = false, false
            if can_left and can_right and #r.units <= 4 then
                local hits = jp_query(tr, left_u.z .. r_code .. right_u.z, #r.units + 2, 1, true)
                if #hits > 0 then absorbed_left, absorbed_right = true, true end
            end
            if not absorbed_left and not absorbed_right and can_right and #r.units <= 5 then
                local hits = jp_query(tr, r_code .. right_u.z, #r.units + 1, 1, true)
                if #hits > 0 then absorbed_right = true end
            end
            if not absorbed_left and not absorbed_right and can_left then
                local hits = jp_query(tr, left_u.z .. r_code, #r.units + 1, 1, true)
                if #hits > 0 then absorbed_left = true end
            end
            if absorbed_right then
                r.units[#r.units + 1] = right_u
                table.remove(nxt.units, 1)
                if #nxt.units == 0 then table.remove(runs, i + 1) end
            end
            if absorbed_left then
                table.insert(r.units, 1, left_u)
                prev.units[#prev.units] = nil
                if #prev.units == 0 then
                    table.remove(runs, i - 1)
                    i = i - 1
                end
            end
        end
        i = i + 1
    end

    -- 简拼段若内部有用户 pin，先按 pin 拆成固定子段与未固定子段。
    local expanded_runs = {}
    local function split_abbr_by_pins(run_units)
        local seg_from = run_units[1].from
        local seg_to = run_units[#run_units].to
        local pin_list = {}
        for a, v in pairs(cur_pins or {}) do
            if a >= seg_from and v.to <= seg_to then
                pin_list[#pin_list + 1] = { from = a, to = v.to, text = v.text }
            end
        end
        if #pin_list == 0 then
            expanded_runs[#expanded_runs + 1] = { is_abbr = true, units = run_units }
            return
        end
        table.sort(pin_list, function(x, y) return x.from < y.from end)
        local cur_slice = {}
        local u_idx = 1
        while u_idx <= #run_units do
            local matched_pin, end_idx
            for _, pn in ipairs(pin_list) do
                if pn.from == run_units[u_idx].from then
                    for k = u_idx, #run_units do
                        if run_units[k].to == pn.to then matched_pin, end_idx = pn, k; break end
                    end
                    if matched_pin then break end
                end
            end
            if matched_pin then
                if #cur_slice > 0 then
                    expanded_runs[#expanded_runs + 1] = { is_abbr = true, units = cur_slice }
                    cur_slice = {}
                end
                local sub = {}
                for k = u_idx, end_idx do sub[#sub + 1] = run_units[k] end
                expanded_runs[#expanded_runs + 1] = { is_pin = true, pin = matched_pin, units = sub }
                u_idx = end_idx + 1
            else
                cur_slice[#cur_slice + 1] = run_units[u_idx]
                u_idx = u_idx + 1
            end
        end
        if #cur_slice > 0 then
            expanded_runs[#expanded_runs + 1] = { is_abbr = true, units = cur_slice }
        end
    end
    for _, r in ipairs(runs) do
        if r.is_abbr then split_abbr_by_pins(r.units)
        else expanded_runs[#expanded_runs + 1] = r end
    end

    local gid_state = { next = 0 }
    local seg_opts = {}
    for _, r in ipairs(expanded_runs) do
        local seg_from = r.units[1].from
        local seg_to = r.units[#r.units].to
        if r.is_pin then
            local pn = r.pin
            local ulen = utf8.len(pn.text) or 0
            local blocks
            if ulen == #r.units then
                gid_state.next = gid_state.next + 1
                local gids = {}
                for k = 1, #r.units do gids[k] = gid_state.next end
                blocks = make_jp_blocks(r.units, pn.text, gids, true)
            else
                blocks = { {
                    edge = {
                        from = pn.from, to = pn.to, py_len = pn.to - pn.from, z = "--",
                        aux = "", force = true, slash = false, typo = false,
                        pin = pn.text, span_pin = true, chars = { { pn.text, 1000000 } },
                    },
                    text = pn.text,
                } }
            end
            seg_opts[#seg_opts + 1] = { { text = pn.text, blocks = blocks, score = 0 } }
        elseif not r.is_abbr then
            local sub_raw = raw:sub(seg_from + 1, seg_to)
            local sub_pins = {}
            for a, v in pairs(cur_pins or {}) do
                if a >= seg_from and v.to <= seg_to then
                    sub_pins[a - seg_from] = { to = v.to - seg_from, text = v.text }
                end
            end
            local sub_paths, sub_cov = decode.decode(layout, sub_raw, sub_pins, preference, {})
            if sub_cov ~= #sub_raw or not sub_paths or #sub_paths == 0 then return nil end
            local opts = {}
            for idx = 1, math.min(4, #sub_paths) do
                local sp = sub_paths[idx]
                local shifted = {}
                for j, b in ipairs(sp.blocks) do
                    local oe = b.edge
                    local ne = {}
                    for ek, ev in pairs(oe) do ne[ek] = ev end
                    ne.from = oe.from + seg_from
                    ne.to = oe.to + seg_from
                    shifted[j] = { edge = ne, text = b.text }
                end
                opts[#opts + 1] = {
                    text = sp.text, blocks = shifted,
                    score = sp.score - sub_paths[1].score,
                }
            end
            seg_opts[#seg_opts + 1] = opts
        else
            local parts = {}
            for _, u in ipairs(r.units) do parts[#parts + 1] = u.z end
            local hits = jp_query(tr, table.concat(parts), #r.units, 8, false)
            if #hits == 0 then return nil end
            local opts = {}
            for idx, h in ipairs(hits) do
                local gids = assign_jp_groups(tr, r.units, h.text, gid_state)
                opts[#opts + 1] = {
                    text = h.text,
                    blocks = make_jp_blocks(r.units, h.text, gids, false),
                    score = -0.3 * (idx - 1),
                }
            end
            seg_opts[#seg_opts + 1] = opts
        end
    end

    local beam = { { text = "", blocks = {}, score = 0 } }
    for _, opts in ipairs(seg_opts) do
        local nxt = {}
        for _, base in ipairs(beam) do
            for _, opt in ipairs(opts) do
                local blks = {}
                for _, b in ipairs(base.blocks) do blks[#blks + 1] = b end
                for _, b in ipairs(opt.blocks) do blks[#blks + 1] = b end
                nxt[#nxt + 1] = {
                    text = base.text .. opt.text,
                    blocks = blks,
                    score = base.score + opt.score,
                }
            end
        end
        table.sort(nxt, function(a, b)
            if a.score ~= b.score then return a.score > b.score end
            return a.text < b.text
        end)
        local pruned, seen = {}, {}
        for _, item in ipairs(nxt) do
            if not seen[item.text] then
                seen[item.text] = true
                pruned[#pruned + 1] = item
                if #pruned >= 8 then break end
            end
        end
        beam = pruned
        if #beam == 0 then return nil end
    end

    local out = {}
    for _, item in ipairs(beam) do
        out[#out + 1] = {
            text = item.text, blocks = item.blocks, tail = "",
            score = item.score, prev = {},
            token = { text = item.text, z = "", raw = raw },
            no_proof = true, is_jp = true,
        }
    end
    return out
end

-- 只读查 script_translator 的简拼词表（nova_wx_jp）：
-- 1) 全拼长句混打简拼（如 woxiangqubj / zhonggr / wmjtzmq），分段合成完整路径并送 GPT-2 重排；
-- 2) 双拼「大写或其它」模式、非完整双拼或显式隔音符旁单声母（如 zgr / wo'm）的只读简拼（完整双拼零打扰，lower 零简拼）。
local function query_jianpin(env, ctx, layout, raw, paths, covered, cur_pins, preference)
    if layout.mode ~= "explicit" or raw:find("[^a-z']") then
        return paths, covered, false
    end
    if not env.jp_translator and Component and Component.Translator then
        local ok_tr, tr = pcall(Component.Translator, env.engine, "", "script_translator@translator")
        if ok_tr then env.jp_translator = tr end
    end
    local tr = env.jp_translator
    if not tr or not Segment or not Set then return paths, covered, false end

    if layout.is_quanpin then
        if not layout.qp or not layout.qp.code then return paths, covered, false end
        local top_has_typo = false
        if covered == #raw and paths and paths[1] then
            for _, b in ipairs(paths[1].blocks or {}) do
                if b.edge and b.edge.typo then top_has_typo = true; break end
            end
            if not top_has_typo then return paths, covered, false end
        end
        local unit_ranges = qp_jianpin_units(layout.qp.code, raw)
        if not unit_ranges or #unit_ranges == 0 then return paths, covered, false end
        local combined = compose_jp_segments(tr, layout, raw, unit_ranges, cur_pins, preference)
        if not combined or #combined == 0 then return paths, covered, false end
        if covered < #raw then
            return combined, #raw, true
        end
        -- decode 靠 typo 边覆盖全串时，把简拼合成路径并入候选列，与 typo 路径一起交由 GPT-2 整句竞争。
        local out, seen = {}, {}
        for _, p in ipairs(paths) do
            if not seen[p.text] then
                seen[p.text] = true
                out[#out + 1] = p
            end
        end
        local anchor_score = paths[1] and paths[1].score or 0
        local added = 0
        for idx, cp in ipairs(combined) do
            if not seen[cp.text] and added < 3 then
                seen[cp.text] = true
                cp.score = anchor_score - 0.5 - 0.3 * (idx - 1)
                if #out < 8 then
                    out[#out + 1] = cp
                else
                    out[8 - added] = cp
                end
                added = added + 1
            end
        end
        return out, covered, false
    end

    -- 双拼 explicit：完整双拼零打扰。
    local has_sep = raw:find("'", 1, true) ~= nil
    if not has_sep then
        if #raw < 2 or #raw > 8 or decode.sp_pair_to_zrm(ctx, raw) ~= nil then
            return paths, covered, false
        end
        if next(cur_pins or {}) ~= nil then return paths, covered, false end
        local imap = layout.initial_map
        if not imap then return paths, covered, false end
        local parts, unit_ranges = {}, {}
        for i = 1, #raw do
            local zi = imap[raw:sub(i, i)]
            if not zi then return paths, covered, false end
            local code = zi .. "V"
            parts[#parts + 1] = code
            unit_ranges[#unit_ranges + 1] = { from = i - 1, to = i, z = code, is_abbr = true }
        end
        local jp_code = table.concat(parts)
        local only_words = covered < #raw and layout.sp and layout.sp[raw:sub(1, 2)] ~= nil
        local raw_hits = jp_query(tr, jp_code, #unit_ranges, covered < #raw and 6 or 3, only_words)
        local seen = {}
        for _, p in ipairs(paths) do if p.tail == "" then seen[p.text] = true end end
        local gid_state = { next = 0 }
        local hits = {}
        for _, h in ipairs(raw_hits) do
            if not seen[h.text] then
                seen[h.text] = true
                local gids = assign_jp_groups(tr, unit_ranges, h.text, gid_state)
                hits[#hits + 1] = {
                    text = h.text, blocks = make_jp_blocks(unit_ranges, h.text, gids, false), tail = "",
                    score = (paths[1] and paths[1].score or 0) - 0.3 * (#hits),
                    prev = {}, token = { text = h.text, z = "", raw = raw },
                    no_proof = true, is_jp = true,
                }
            end
        end
        if #hits == 0 then return paths, covered, false end
        if covered < #raw then return hits, #raw, true end
        local out = {}
        for _, p in ipairs(paths) do out[#out + 1] = p end
        for _, h in ipairs(hits) do
            if #out >= 8 then break end
            h.score = (out[#out] and out[#out].score or 0) - 1.5
            out[#out + 1] = h
        end
        return out, covered, false
    end

    -- 双拼 explicit 含隔音符 '（如 wo'm -> 我们）；若本身已是完整双拼（如 ye'ui）则零打扰。
    if covered == #raw then return paths, covered, false end
    local unit_ranges = sp_sep_units(layout, raw)
    if not unit_ranges then return paths, covered, false end
    -- 短词（<= 4 字且无 pin，如 wo'm）直接整串查简拼词表以保词频排序；长句走分段合成。
    if #unit_ranges <= 4 and next(cur_pins or {}) == nil then
        local parts = {}
        for _, u in ipairs(unit_ranges) do parts[#parts + 1] = u.z end
        local raw_hits = jp_query(tr, table.concat(parts), #unit_ranges, 6, false)
        if #raw_hits > 0 then
            local gid_state = { next = 0 }
            local hits = {}
            for idx, h in ipairs(raw_hits) do
                local gids = assign_jp_groups(tr, unit_ranges, h.text, gid_state)
                hits[#hits + 1] = {
                    text = h.text, blocks = make_jp_blocks(unit_ranges, h.text, gids, false), tail = "",
                    score = -0.3 * (idx - 1),
                    prev = {}, token = { text = h.text, z = "", raw = raw },
                    no_proof = true, is_jp = true,
                }
            end
            return hits, #raw, true
        end
    end
    local combined = compose_jp_segments(tr, layout, raw, unit_ranges, cur_pins, preference)
    if not combined or #combined == 0 then return paths, covered, false end
    return combined, #raw, true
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
        ctx:get_property("nova_fuzzy") or "",
        ctx:get_property("nova_algebra_dirs") or "",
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
        paths, covered, jp_only = query_jianpin(env, ctx, layout, raw, paths, covered, cur_pins, preference)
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
    local saved_focus=focus
    if focus>0 then
        local current=ctx:get_property("nova_ps_focus_text")
        for j,p in ipairs(paths) do
            if p.text==current then paths[1],paths[j]=p,paths[1];break end
        end
        local w_cnt=#decode.segment_words(paths[1], raw)
        if focus>w_cnt then focus=0 end
    end
    local keep_focus=focus>0 and focus
        or (saved_focus>0 and layout.mode=="explicit" and ctx:get_option("english") and saved_focus or 0)
    -- 简拼合成路径允许进入 GPT-2 整句重排（rank=true），但不写回常规纯音历史帧（env.ps_last.ranked=false）。
    local rank=held~=true and focus==0 and covered==#raw
    env.ps_last.ranked=rank and not jp_only and mask=="" and not cross_hit and ctx:get_property("nova_ps_pins")==""
    if env.ps_last.ranked then continuation(ctx,raw,paths,frame) end
    ctx:set_property("nova_tree_input",raw)
    ctx:set_property("nova_ps_pick","1")
    ctx:set_property("nova_ps_mode",layout.name)
    ctx:set_property("nova_ps_count",tostring(#paths))
    ctx:set_property("nova_ps_focus",keep_focus>0 and tostring(keep_focus) or "")
    ctx:set_property("nova_alt_label_start",require("nova_hotkeys").number_one_commits(ctx) and "2" or "")
    local texts={}
    for i,p in ipairs(paths) do
        texts[i]=p.text
        local snapshot=tree(ctx,layout,raw,p,paths,focus)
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
        if flag and not flag:find("t") and (#code>=2 or flag:find("e")) then
            local choices={}
            for entry in body:gmatch("\t([^\t]+)") do
                local text,_,cto,cfrom=entry:match("^([^\31]+)\31([^\31]*)\31(%d+)\31(%d+)$")
                if text then
                    choices[#choices+1]={text=text,from=tonumber(cfrom),to=tonumber(cto)}
                else
                    local t=entry:match("^([^\31]+)\31")
                    if t then choices[#choices+1]={text=t,from=tonumber(a),to=tonumber(b)} end
                end
            end
            list[#list+1]={flag=flag,from=tonumber(a),to=tonumber(b),choices=choices}
        end
    end
    return list
end

-- 将选中的词块文本拆成逐字 pin 写入 nova_ps_pins；若跨错键或简拼无法按原读音逐字匹配，直接写入整段 span pin。
local function apply_word_pin(ctx,layout,raw,from,to,word_text)
    local p=pins(ctx)
    -- 清掉与当前词块重叠的旧 pin。
    for a,v in pairs(p) do
        if a<to and v.to>from then p[a]=nil end
    end
    local chars={}
    for _,cp in utf8.codes(word_text) do chars[#chars+1]=utf8.char(cp) end
    if #chars==1 then
        p[from]={to=to,text=chars[1]}
    elseif layout then
        local span_raw=raw:sub(from+1,to)
        local sub_locks={}
        for pos,start in pairs(locks(ctx)) do
            if pos>from and pos<=to and start>=from then sub_locks[pos-from]=start-from end
        end
        local span_paths,cov=decode.decode(layout,span_raw,{},function() return 0 end,{},sub_locks)
        local best=cov==#span_raw and span_paths[1]
        local can_split=best and #best.blocks==#chars
        if can_split then
            for i,b in ipairs(best.blocks) do
                if not b.edge or b.edge.span_pin or decode.word_freq(b.edge.z,chars[i])<=0 then
                    can_split=false
                    break
                end
            end
        end
        if can_split then
            for i,b in ipairs(best.blocks) do
                p[from+b.edge.from]={to=from+b.edge.to,text=chars[i]}
            end
        else
            -- 跨错键软纠错多字词或简拼多字词：整段写入 span pin，由 edges() 直接覆盖该字节区间。
            p[from]={to=to,text=word_text}
        end
    else
        p[from]={to=to,text=word_text}
    end
    save(ctx,p)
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
        local blocks=displayed(ctx)
        if focus>0 then
            local b=blocks[focus]
            local ch=b and b.choices[n]
            if ch then
                if b.flag:find("e") and ch.from==0 and ch.to==#raw then
                    ctx:set_property("nova_ps_focus","")
                    ctx:set_property("nova_ps_pick","")
                    local picked=false
                    if seg and seg.menu then
                        local avail=seg.menu:prepare(10)
                        for idx=0,avail-1 do
                            local c=seg.menu:get_candidate_at(idx)
                            if c and c.text==ch.text then ctx:select(idx);picked=true;break end
                        end
                    end
                    if not picked then pick(ctx,n) end
                else
                    apply_word_pin(ctx,decode.layout(ctx),raw,ch.from,ch.to,ch.text)
                    ctx:set_property("nova_ps_focus","")
                    ctx:refresh_non_confirmed_composition()
                end
            end
        else
            -- 优先检查总览列（o）：局部词块备选或不在候选列表中的软纠错多字词走 pin 锁定，其余整句选词上屏。
            local ov
            for _,b in ipairs(blocks) do
                if b.flag:find("o") then ov=b;break end
            end
            local ch=ov and ov.choices[n]
            local in_menu=false
            if ch and ch.from==0 and ch.to==#raw then
                local total=tonumber(ctx:get_property("nova_ps_count")) or 0
                for i=1,total do
                    if ctx:get_property("nova_ps_text_"..i)==ch.text then in_menu=true;break end
                end
                if not in_menu and seg and seg.menu then
                    local avail=seg.menu:prepare(10)
                    for idx=0,avail-1 do
                        local c=seg.menu:get_candidate_at(idx)
                        if c and c.text==ch.text then in_menu=true;break end
                    end
                end
            end
            if ch and ((ch.from>0 or ch.to<#raw) or not in_menu) then
                apply_word_pin(ctx,decode.layout(ctx),raw,ch.from,ch.to,ch.text)
                ctx:refresh_non_confirmed_composition()
            else
                pick(ctx,n)
            end
        end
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
            -- 后置 / 锁区间使用单音节真实边界（而非合并后的多字词块边界），避免把多字词误当单字双辅。
            local pre_paths,pre_cov=decode.decode(layout,raw:sub(1,cursor),pins(ctx),function() return 0 end,{},current)
            local char_blocks=pre_cov==cursor and pre_paths[1] and pre_paths[1].blocks or {}
            for _,b in ipairs(char_blocks) do
                local e=b.edge
                if e.to==cursor and e.to-e.from>=3 then current[cursor+1]=e.from end
                if e.to<=cursor then starts[e.to]=true end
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
M._qp_jianpin_units=qp_jianpin_units
M._sp_sep_units=sp_sep_units
return M
