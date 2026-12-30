-- 已暂存的子句是只读前文，当前子句沿用原有的选词、改词和光标操作。
local hotkeys = require("nova_hotkeys")
local quanpin = require("nova_quanpin")

local BACKSPACE, ESCAPE, RETURN, SPACE = 0xff08, 0xff1b, 0xff0d, 0x20
local PROPERTY = "nova_pending_prefix"
local MARKS = { [","] = true, ["."] = true, ["?"] = true, ["!"] = true,
                [":"] = true, [";"] = true, ["\\"] = true }
local PS_INTERNAL_KEYS = { [0x2f] = true, [0x3b] = true, [0x5b] = true, [0x60] = true, [0x27] = true }

local function pending_mark(key, env, ctx)
    if key.keycode < 0x21 or key.keycode > 0x7e then return end
    local char = string.char(key.keycode)
    if not MARKS[char] then return end
    -- A semicolon can be part of a double-pinyin syllable or a shape-code word.
    if char == ";" and (quanpin.uses_semicolon(ctx) or
                       ctx:get_property("nova_layout_type") == "table") then return end
    local raw = ctx:get_property("nova_qp_raw") or ""
    if raw == "" then raw = ctx.input end
    if char == "." and raw == "www" then return end
    if char == ":" and raw:lower():match("^%a+$") then
        local lower = raw:lower()
        if lower == "http" or lower == "https" or lower == "ftp" or
           lower == "mailto" or lower == "file" then return end
    end
    if raw:match("^%a[%w_+.-]*@") or raw:match("^www%.") or raw:match("^%a+:[/%.]") then return end
    if ctx.caret_pos ~= #ctx.input or ctx:get_property("nova_cursor") ~= "" then return end
    if hotkeys.action(key, ctx) then return end
    -- 英文散文/代码语境下交由 nova_raw_keys 直接输出半角 ASCII 标点，不暂存为中文标点。
    if ctx:get_property("nova_layout_type") == "phonoshape" then
        local cmode = ctx:get_property("nova_ctx_mode") or "zh"
        if cmode == "en_prose" or cmode == "code" then return end
    end
    -- 英文标点沿用实际按键；仍须先排除网址、双拼分号、快捷键和编辑状态。
    if ctx:get_option("ascii_punct") then return char end
    local shape = ctx:get_option("full_shape") and "full_shape" or "half_shape"
    local config = env.engine.schema.config
    local path = "punctuator/" .. shape .. "/" .. char
    return config:get_string(path .. "/commit") or config:get_string(path)
end

local function init(env)
    env.previous = {}
    env.update = env.engine.context.update_notifier:connect(function(ctx)
        if ctx.input == "" and ctx:get_property(PROPERTY) == "" then env.previous = {} end
    end)
    env.option = env.engine.context.option_update_notifier:connect(function(ctx, name)
        -- 切到英文：暂存的前文是已经确定的中文，先上屏（engine 的 commit_text 会带上暂存前文并清掉属性），不丢。
        if name == "ascii_mode" and ctx:get_option(name) and ctx:get_property(PROPERTY) ~= "" then
            env.engine:commit_text("")
        end
    end)
end

local function fini(env)
    env.update:disconnect()
    env.option:disconnect()
end

local function func(key, env)
    if key:release() or key:ctrl() or key:alt() or key:super() then return 2 end
    local ctx = env.engine.context
    local code = key.keycode
    -- 智能音形组字时绝不抢夺音形自用符号键（/ ; [ ` '），直接放行给 nova_phonoshape.keys。
    if ctx:get_property("nova_layout_type") == "phonoshape"
        and (ctx.input or "") ~= "" and PS_INTERNAL_KEYS[code] then
        return 2
    end
    local prefix = ctx:get_property(PROPERTY) or ""
    local enabled = hotkeys.pending_punctuation(ctx)
    if not enabled and prefix == "" then return 2 end
    if ctx:get_option("ascii_mode") then return 2 end
    if prefix ~= "" and code == ESCAPE then
        ctx:clear()
        return 1
    end
    if prefix ~= "" and ctx.input == "" then
        if code == BACKSPACE then
            local last = table.remove(env.previous)
            if last then
                ctx:set_property(PROPERTY, last.prefix)
                if last.raw ~= "" then
                    -- Replaying raw pinyin uses the ordinary processor and rebuilds its raw/code map.
                    for byte in last.raw:gmatch(".") do env.engine:process_key(KeyEvent(byte)) end
                end
            else
                ctx:clear()
            end
            return 1
        end
        if code == SPACE or code == RETURN then
            ctx:commit()
            return 1
        end
    end
    -- With no sentence in progress, let Rime handle standalone punctuation.
    if not enabled or (prefix == "" and ctx.input == "") then return 2 end
    local mark = pending_mark(key, env, ctx)
    if not mark or mark == "" or #prefix + #ctx.input >= 3072 then return 2 end
    local raw = ctx:get_property("nova_qp_raw") or ""
    if raw == "" then raw = ctx.input end
    local pending = ctx:get_commit_text() .. mark
    if #pending > 3072 then return 2 end
    local previous = env.previous
    previous[#previous + 1] = { prefix = prefix, raw = raw }
    ctx:clear()
    ctx:set_property(PROPERTY, pending)
    env.previous = previous
    return 1
end

return { init = init, fini = fini, func = func }
