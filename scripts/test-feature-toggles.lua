-- Run from nova-macos root: lua scripts/test-feature-toggles.lua (Lua 5.3+).
-- 独立三开关（english / jianpin / typo_correct，默认全关）全矩阵回归测试：
--   1. nova.schema.yaml 默认 reset: 0 校验；
--   2. 引擎 2.0（全拼 / 双拼 explicit / 双拼 lower）默认全关 + 单项独立 ON/OFF 互不连带；
--   3. 固定别名（nue/lue/xve）与内置模糊音（z-zh、in-ing）在 typo_correct=false 下不受影响；
--   4. 引擎 1.0 全拼实时按键（nova_quanpin.func/edit）遵循 jianpin / typo_correct 开关，别名与模糊音不受影响；
--   5. 引擎 1.0 双拼 sp_mixed 不受核心 jianpin / typo_correct 开关影响；
--   6. nova_english commit_notifier 在 english=false 时零副作用（不写入 code/en_prose 语境态）。
package.path = "nova-schema/lua/?.lua;" .. package.path

local shared_candidates = {}
local env_shared = os.getenv("NOVA_TEST_SHARED")
if env_shared and env_shared ~= "" then shared_candidates[#shared_candidates + 1] = env_shared end
shared_candidates[#shared_candidates + 1] = "build-release/Nova.app/Contents/SharedSupport"
shared_candidates[#shared_candidates + 1] = "/Users/chenyibin/Documents/prj/nova-ime/nova-macos/.scratch/phonoshape-v16/Build/Products/Release/Squirrel.app/Contents/SharedSupport"
local shared_dir = "nova-schema"
local has_ps_idx = false
for _, cand in ipairs(shared_candidates) do
    if cand and cand ~= "" then
        local f = io.open(cand .. "/nova_aux/phonoshape.idx", "rb")
        if f then
            f:close()
            shared_dir = cand
            has_ps_idx = true
            break
        end
    end
end

_G.rime_api = {
    get_shared_data_dir = function() return shared_dir end,
    get_user_data_dir = function() return "." end,
}
_G.log = { error = function(msg) error("lua log.error: " .. tostring(msg)) end }
_G.Set = function(list)
    local s = {}
    for _, v in ipairs(list) do s[v] = true end
    return s
end
_G.Segment = function(start_pos, end_pos)
    return { _start = start_pos, start = start_pos, _end = end_pos, tags = {} }
end
_G.Candidate = function(ctype, start_pos, end_pos, text, comment)
    return { type = ctype, _start = start_pos, _end = end_pos, text = text, comment = comment or "" }
end

local checks = 0
local function check(cond, msg)
    if not cond then error(msg, 2) end
    checks = checks + 1
end

-- =====================================================================
-- 1. nova.schema.yaml 校验：english / jianpin / typo_correct 均存在且 reset: 0
-- =====================================================================
do
    local f = assert(io.open("nova-schema/nova.schema.yaml", "r"))
    local body = f:read("a")
    f:close()
    for _, sw in ipairs({ "english", "jianpin", "typo_correct" }) do
        local block = body:match("%- name: " .. sw .. "\n%s+states: %[[^\n]+%]\n%s+reset: (%d+)")
        check(block == "0", "nova.schema.yaml switch " .. sw .. " must have reset: 0, got " .. tostring(block))
    end
end

-- =====================================================================
-- 2. 引擎 1.0 全拼 & 双拼 sp_mixed 隔离校验（含 live processor 按键回放）
-- =====================================================================
do
    local qp = require("nova_quanpin")
    local T = qp._load()

    local function make_qp_session(opts, props)
        local ctx = {
            input = "",
            caret_pos = 0,
            options = opts or {},
            properties = props or {},
            _update_cb = nil,
        }
        function ctx:get_option(k) return self.options[k] == true end
        function ctx:get_property(k) return self.properties[k] or "" end
        function ctx:set_property(k, v) self.properties[k] = v end
        function ctx:push_input(s)
            self.input = self.input .. s
            self.caret_pos = #self.input
            if self._update_cb then self._update_cb(self) end
        end
        function ctx:pop_input(n)
            self.input = self.input:sub(1, math.max(0, #self.input - n))
            self.caret_pos = #self.input
            if self._update_cb then self._update_cb(self) end
        end
        function ctx:clear()
            self.input = ""
            self.caret_pos = 0
            if self._update_cb then self._update_cb(self) end
        end
        function ctx:refresh_non_confirmed_composition() end
        ctx.composition = {
            empty = function() return ctx.input == "" end,
            back = function() return ctx.input ~= "" and { _start = 0, _end = #ctx.input } or nil end,
        }
        ctx.update_notifier = {
            connect = function(_, cb)
                ctx._update_cb = cb
                return { disconnect = function() ctx._update_cb = nil end }
            end,
        }
        local env = { engine = { context = ctx } }
        qp.init(env)
        local function type_str(str)
            for i = 1, #str do
                local b = str:byte(i)
                local key = {
                    keycode = b,
                    release = function() return false end,
                    super = function() return false end,
                    alt = function() return false end,
                    ctrl = function() return false end,
                    shift = function() return b >= 65 and b <= 90 end,
                }
                qp.func(key, env)
            end
        end
        return env, ctx, type_str
    end

    -- 2a. 默认全关（jianpin=false, typo_correct=false）：
    --     - 全拼单声母 / 简拼（w, wm, rmb）绝不产生 "j" 单元或 V 通配码；
    --     - 全拼错键（zhognguo）绝不走 T.fix 纠成 zhongguo；
    --     - SYLL_ALIAS（xvexi -> xue|xi、nue -> nve、lue -> lve）照常工作；
    --     - 内置模糊音（z-zh、in-ing）照常工作。
    do
        local env, ctx, type_str = make_qp_session({ quanpin = true, jianpin = false, typo_correct = false })
        type_str("w")
        check(not ctx.input:find("V", 1, true), "1.0 qp jianpin=false single 'w' must not emit V: " .. ctx.input)
        check(#env.units == 1 and env.units[1].kind == "p", "1.0 qp jianpin=false single 'w' must stay pending 'p'")

        ctx:clear()
        type_str("wm")
        check(not ctx.input:find("V", 1, true), "1.0 qp jianpin=false 'wm' must not emit V: " .. ctx.input)
        for _, u in ipairs(env.units) do
            check(u.kind ~= "j", "1.0 qp jianpin=false 'wm' must have no 'j' unit")
        end

        ctx:clear()
        type_str("rmb")
        check(not ctx.input:find("V", 1, true), "1.0 qp jianpin=false 'rmb' must not emit V: " .. ctx.input)

        ctx:clear()
        type_str("zhognguo")
        check(ctx.input ~= (T.code["zhong"] .. T.code["guo"]),
            "1.0 qp typo_correct=false 'zhognguo' must NOT fix to zhongguo: " .. ctx.input)
        for _, u in ipairs(env.units) do
            check(not u.typo, "1.0 qp typo_correct=false must have no typo unit")
        end

        -- 固定别名不受 typo_correct=false 影响
        ctx:clear()
        type_str("xvexi")
        check(ctx.input == (T.code["xue"] .. T.code["xi"]),
            "1.0 qp typo_correct=false SYLL_ALIAS xvexi must still map to xue+xi, got " .. ctx.input)
        ctx:clear()
        type_str("nue")
        check(ctx.input == T.code["nve"], "1.0 qp typo_correct=false SYLL_ALIAS nue -> nve")
        ctx:clear()
        type_str("lue")
        check(ctx.input == T.code["lve"], "1.0 qp typo_correct=false SYLL_ALIAS lue -> lve")

        -- 模糊音（in-ing: guidin -> gui|ding，z-zh: zongguo 备选含 vs）不受 typo_correct=false 影响
        ctx.properties.nova_fuzzy = "in-ing,z-zh"
        ctx:clear()
        type_str("guidin")
        check(ctx.input == (T.code["gui"] .. T.code["ding"]),
            "1.0 qp typo_correct=false fuzzy in-ing guidin must still map to gui+ding, got " .. ctx.input)
        ctx:clear()
        type_str("zongguo")
        check(ctx:get_property("nova_qp_alt"):find("vs", 1, true) ~= nil,
            "1.0 qp typo_correct=false fuzzy z-zh must still publish vs alt: " .. ctx:get_property("nova_qp_alt"))
        qp.fini(env)
    end

    -- 2b. 仅开 jianpin=true（typo_correct=false）：简拼生效，纠错仍关
    do
        local env, ctx, type_str = make_qp_session({ quanpin = true, jianpin = true, typo_correct = false })
        type_str("wm")
        check(ctx.input == "wVmV", "1.0 qp jianpin=true 'wm' -> wVmV, got " .. ctx.input)
        ctx:clear()
        type_str("zhognguo")
        check(ctx.input ~= (T.code["zhong"] .. T.code["guo"]),
            "1.0 qp jianpin=true typo_correct=false 'zhognguo' must NOT fix to zhongguo")
        qp.fini(env)
    end

    -- 2c. 仅开 typo_correct=true（jianpin=false）：纠错生效，简拼仍关
    do
        local env, ctx, type_str = make_qp_session({ quanpin = true, jianpin = false, typo_correct = true })
        type_str("zhognguo")
        check(ctx.input == (T.code["zhong"] .. T.code["guo"]),
            "1.0 qp typo_correct=true 'zhognguo' must fix to zhongguo, got " .. ctx.input)
        ctx:clear()
        type_str("wm")
        check(not ctx.input:find("V", 1, true),
            "1.0 qp typo_correct=true jianpin=false 'wm' must NOT emit V: " .. ctx.input)
        qp.fini(env)
    end

    -- 2d. 引擎 1.0 双拼 sp_mixed 不受核心 jianpin=false / typo_correct=false 影响
    do
        local env, ctx, type_str = make_qp_session(
            { zrm = true, jianpin = false, typo_correct = false },
            { nova_layout = "zrm", nova_layout_dir = "plugins/zrm/", nova_sp_mixed = "1" }
        )
        type_str("tadkl")
        check(ctx.input == "tadklV" and ctx:get_property("nova_qp_tail") == "tadklV",
            "1.0 shuangpin sp_mixed must remain unaffected when jianpin=false, got input=" .. ctx.input)
        qp.fini(env)
    end
end

-- =====================================================================
-- 3. 引擎 2.0（全拼 / 双拼 explicit / 双拼 lower）独立三开关矩阵
-- =====================================================================
if has_ps_idx then
    _G.rime_api.get_user_data_dir = function() return "/nonexistent-nova-toggles-user" end
    local decode = require("nova_ps_decode")
    local ps = require("nova_phonoshape")
    local en = require("nova_english")
    local none = function() return 0 end

    local function make_ps_env(props, opts, jp_dict)
        local c = { props = props or {}, opts = opts or {}, input = "", caret_pos = 0 }
        function c:get_property(k) return self.props[k] or "" end
        function c:set_property(k, v) self.props[k] = v end
        function c:get_option(k) return self.opts[k] == true end
        local mock_tr = {
            query = function(_, code)
                local list = (jp_dict or {})[code] or {}
                local i = 0
                return {
                    iter = function()
                        return function()
                            i = i + 1
                            local item = list[i]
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
        return { engine = { context = c }, jp_translator = mock_tr }, c
    end

    local function run_ps(env, ctx, raw)
        ctx.input = raw
        ctx.caret_pos = #raw
        local cands = {}
        local orig_yield = _G.yield
        _G.yield = function(cand) cands[#cands + 1] = cand end
        local ok, err = pcall(ps.translate, raw, Segment(0, #raw), env)
        _G.yield = orig_yield
        if not ok then error(err) end
        return cands
    end

    local ps_seg = { has_tag = function(_, name) return name == "nova_ps" end }
    local qp_jp_dict = {
        ["wVmV"] = { "我们" },
        ["rVmVbV"] = { { text = "人民币", type = "table" } },
        ["bVjV"] = { "北京" },
        ["womV"] = { "我们" },
        ["zVgVgVcVdV"] = { { text = "中国共产党", type = "table" } },
        ["bVjVsV"] = { { text = "北京市", type = "table" } },
    }

    -- 3a. 引擎 2.0 全拼：默认全关（english=false, jianpin=false, typo_correct=false）
    do
        local env, ctx = make_ps_env({
            nova_layout_type = "phonoshape",
            nova_ps_sp = "quanpin", nova_ps_aux = "aux-zrm",
            nova_ps_aux_mode = "explicit", nova_fuzzy = "z-zh",
            nova_plugins_gen = "t-20-qp-0",
        }, { english = false, jianpin = false, typo_correct = false }, qp_jp_dict)
        local lay = assert(decode.layout(ctx))
        check(lay.english_on == false and lay.jianpin_on == false and lay.typo_on == false, "layout flags default off")
        check(en.tags_match(ps_seg, env) == false, "2.0 qp english=false must skip nova_english")

        -- 简拼关闭：wm / rmb / woxiangqubj 不触发简拼且 nova_ps_is_jp 为空
        local c_wm = run_ps(env, ctx, "wm")
        check(c_wm[1].text ~= "我们" and ctx:get_property("nova_ps_is_jp") == "",
            "2.0 qp jianpin=false wm must not yield 我们, got " .. tostring(c_wm[1] and c_wm[1].text))
        local c_rmb = run_ps(env, ctx, "rmb")
        check(c_rmb[1].text ~= "人民币" and ctx:get_property("nova_ps_is_jp") == "",
            "2.0 qp jianpin=false rmb must not yield 人民币")
        local c_bj = run_ps(env, ctx, "woxiangqubj")
        check(c_bj[1].text ~= "我想去北京" and ctx:get_property("nova_ps_is_jp") == "",
            "2.0 qp jianpin=false woxiangqubj must not yield 我想去北京")

        -- 智能纠错关闭：QP_SHORTHAND_UO (so/sho)、T.fix (zhognguo)、cross_swap (nhiao)、QP_SOFT_TYPO (rugou) 全部停用
        local p_so, cov_so = decode.decode(lay, "so", {}, none, {})
        check(cov_so < 2 or p_so[1].text ~= "所", "2.0 qp typo=false shorthand 'so' must be disabled")
        local p_fix, cov_fix = decode.decode(lay, "zhognguo", {}, none, {})
        check(cov_fix < 8 or p_fix[1].text ~= "中国", "2.0 qp typo=false T.fix 'zhognguo' must be disabled")
        local p_sw, cov_sw = decode.decode(lay, "nhiao", {}, none, {})
        check(cov_sw < 5 or p_sw[1].text ~= "你好", "2.0 qp typo=false cross_swap 'nhiao' must be disabled")
        local p_rg, cov_rg = decode.decode(lay, "rugou", {}, none, {})
        check(cov_rg == 5 and p_rg[1].text ~= "如果", "2.0 qp typo=false soft_typo 'rugou' must stay exact reading, got " .. p_rg[1].text)

        -- SYLL_ALIAS（xvexi/nue/lue）与模糊音（z-zh: zongguo -> 中国）不受 typo_correct=false 影响
        local p_al, cov_al = decode.decode(lay, "xvexi", {}, none, {})
        check(cov_al == 5 and p_al[1].text == "学习", "2.0 qp typo=false SYLL_ALIAS xvexi -> 学习")
        local p_nue, cov_nue = decode.decode(lay, "nue", {}, none, {})
        check(cov_nue == 3, "2.0 qp typo=false SYLL_ALIAS nue must decode")
        local p_lue, cov_lue = decode.decode(lay, "lue", {}, none, {})
        check(cov_lue == 3, "2.0 qp typo=false SYLL_ALIAS lue must decode")
        local p_fz, cov_fz = decode.decode(lay, "zongguo", {}, none, {})
        check(cov_fz == 7 and p_fz[1].text == "中国", "2.0 qp typo=false fuzzy z-zh zongguo -> 中国")

        -- 独立打开 jianpin=true（仍保持 english=false, typo_correct=false），并在同一 env 内热切换验证缓存失效
        ctx.opts.jianpin = true
        local c_wm_on = run_ps(env, ctx, "wm")
        check(c_wm_on[1].text == "我们" and ctx:get_property("nova_ps_is_jp") == "1",
            "2.0 qp jianpin=true hot-toggle wm -> 我们")
        check(en.tags_match(ps_seg, env) == false, "2.0 qp jianpin=true must NOT enable english")
        local c_fix_still_off = run_ps(env, ctx, "zhognguo")
        check(c_fix_still_off[1].text ~= "中国", "2.0 qp jianpin=true must NOT enable typo_correct")
        -- qp_jianpin_units 也遵循 typo_on=false：关闭 typo_correct 时省介音 so 不当作完整音节参与简拼切分
        check(ps._qp_jianpin_units(lay.qp.code, "sobj", false) == nil
            or ps._qp_jianpin_units(lay.qp.code, "sobj", false)[1].z ~= "so",
            "2.0 qp jianpin=true typo=false must not use QP_SHORTHAND_UO in qp_jianpin_units")

        -- 关闭 jianpin、仅开 typo_correct=true：纠错生效，简拼和英文仍关
        ctx.opts.jianpin = false
        ctx.opts.typo_correct = true
        local c_wm_off2 = run_ps(env, ctx, "wm")
        check(c_wm_off2[1].text ~= "我们" and ctx:get_property("nova_ps_is_jp") == "",
            "2.0 qp typo=true jianpin=false wm must stay off")
        local c_fix_on = run_ps(env, ctx, "zhognguo")
        check(c_fix_on[1].text == "中国", "2.0 qp typo=true hot-toggle zhognguo -> 中国")
        local c_so_on = run_ps(env, ctx, "so")
        check(c_so_on[1].text == "所", "2.0 qp typo=true shorthand so -> 所")
        local c_sw_on = run_ps(env, ctx, "nhiao")
        check(c_sw_on[1].text == "你好", "2.0 qp typo=true cross_swap nhiao -> 你好")
        local c_rg_on = run_ps(env, ctx, "rugou")
        check(c_rg_on[1].text == "如果", "2.0 qp typo=true soft_typo rugou -> 如果")
        check(en.tags_match(ps_seg, env) == false, "2.0 qp typo=true must NOT enable english")

        -- 关闭 typo_correct、仅开 english=true：仅英文放行，简拼和纠错均关
        ctx.opts.typo_correct = false
        ctx.opts.english = true
        check(en.tags_match(ps_seg, env) == true, "2.0 qp english=true must allow nova_english")
        check(run_ps(env, ctx, "wm")[1].text ~= "我们", "2.0 qp english=true must NOT enable jianpin")
        check(run_ps(env, ctx, "zhognguo")[1].text ~= "中国", "2.0 qp english=true must NOT enable typo_correct")
    end

    -- 3b. 引擎 2.0 双拼 explicit：三开关正交 + in-ing 模糊音在 typo_correct=false 下仍生效
    do
        local env, ctx = make_ps_env({
            nova_layout_type = "phonoshape",
            nova_ps_sp = "flypy", nova_ps_aux = "aux-zrm",
            nova_ps_aux_mode = "explicit", nova_fuzzy = "",
            nova_plugins_gen = "t-20-sp-exp",
        }, { english = false, jianpin = false, typo_correct = false }, qp_jp_dict)
        local lay_off = assert(decode.layout(ctx))
        -- 硬错键关闭：小鹤非法对 db 不纠
        local _, cov_db_off = decode.decode(lay_off, "db", {}, none, {})
        check(cov_db_off == 0, "2.0 flypy explicit typo=false must NOT hard-fix db, got cov=" .. tostring(cov_db_off))
        -- 模糊音（in-ing）独立于 typo_correct：开启 in-ing 后小鹤 vidb 仍能解出「指定」
        ctx.props.nova_fuzzy = "in-ing"
        local lay_fz = assert(decode.layout(ctx))
        local p_vidb, cov_vidb = decode.decode(lay_fz, "vidb", {}, none, {})
        check(cov_vidb == 4 and p_vidb[1].text == "指定",
            "2.0 flypy explicit typo=false fuzzy in-ing vidb -> 指定, got " .. tostring(p_vidb[1] and p_vidb[1].text))
        ctx.props.nova_fuzzy = ""

        -- 开启 typo_correct=true：小鹤非法对 db 恢复硬错键，且 zrm explicit nihj 出现软错键备选「你好」
        ctx.opts.typo_correct = true
        local lay_on = assert(decode.layout(ctx))
        local _, cov_db_on = decode.decode(lay_on, "db", {}, none, {})
        check(cov_db_on == 2, "2.0 flypy explicit typo=true must hard-fix db")

        -- zrm explicit：软错键 & 简拼正交校验
        local env_z, ctx_z = make_ps_env({
            nova_layout_type = "phonoshape",
            nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
            nova_ps_aux_mode = "explicit", nova_fuzzy = "",
            nova_plugins_gen = "t-20-zrm-exp",
        }, { english = false, jianpin = false, typo_correct = false }, qp_jp_dict)
        run_ps(env_z, ctx_z, "nihj")
        check(not ctx_z:get_property("nova_tree"):find("你好", 1, true),
            "2.0 zrm explicit typo=false nihj must NOT emit soft-typo alt 你好")
        check(run_ps(env_z, ctx_z, "wo'm")[1].text ~= "我们" and ctx_z:get_property("nova_ps_is_jp") == "",
            "2.0 zrm explicit jianpin=false wo'm must NOT trigger jianpin")
        ctx_z.opts.typo_correct = true
        run_ps(env_z, ctx_z, "nihj")
        check(ctx_z:get_property("nova_tree"):find("你好", 1, true) ~= nil,
            "2.0 zrm explicit typo=true nihj must emit soft-typo alt 你好")
        check(run_ps(env_z, ctx_z, "wo'm")[1].text ~= "我们",
            "2.0 zrm explicit typo=true jianpin=false wo'm must stay off")
        ctx_z.opts.typo_correct = false
        ctx_z.opts.jianpin = true
        check(run_ps(env_z, ctx_z, "wo'm")[1].text == "我们" and ctx_z:get_property("nova_ps_is_jp") == "1",
            "2.0 zrm explicit jianpin=true wo'm -> 我们")
        run_ps(env_z, ctx_z, "nihj")
        check(not ctx_z:get_property("nova_tree"):find("你好", 1, true),
            "2.0 zrm explicit jianpin=true typo=false nihj must NOT emit soft-typo alt")
    end

    -- 3c. 引擎 2.0 双拼 lower：默认全关时 zggcd / bjs / wo'm 均不触发简拼，开启 jianpin 后正常触发
    do
        local env_lo, ctx_lo = make_ps_env({
            nova_layout_type = "phonoshape",
            nova_ps_sp = "zrm", nova_ps_aux = "aux-zrm",
            nova_ps_aux_mode = "lower", nova_fuzzy = "",
            nova_plugins_gen = "t-20-zrm-lo",
        }, { english = false, jianpin = false, typo_correct = false }, qp_jp_dict)
        check(run_ps(env_lo, ctx_lo, "wm")[1].text ~= "我们" and ctx_lo:get_property("nova_ps_is_jp") == "",
            "2.0 lower jianpin=false wm must stay off")
        check(run_ps(env_lo, ctx_lo, "wo'm")[1].text ~= "我们", "2.0 lower jianpin=false wo'm must stay off")
        check(run_ps(env_lo, ctx_lo, "zggcd")[1].text ~= "中国共产党", "2.0 lower jianpin=false zggcd must stay off")
        run_ps(env_lo, ctx_lo, "bjs")
        check(not ctx_lo:get_property("nova_tree"):find("北京市", 1, true),
            "2.0 lower jianpin=false bjs must NOT attach 北京市 alt")
        ctx_lo.opts.jianpin = true
        check(run_ps(env_lo, ctx_lo, "zggcd")[1].text == "中国共产党", "2.0 lower jianpin=true zggcd -> 中国共产党")
        run_ps(env_lo, ctx_lo, "bjs")
        check(ctx_lo:get_property("nova_tree"):find("北京市", 1, true) ~= nil,
            "2.0 lower jianpin=true bjs must attach 北京市 alt")
    end

    -- 3d. nova_english commit_notifier 在 english=false 时零副作用（不写入 code/en_prose 语境态）
    do
        local commit_cb
        local ctx_en = {
            options = { english = false },
            properties = { nova_ctx_mode = "zh" },
            _commit = "SELECT * FROM users;",
        }
        function ctx_en:get_option(k) return self.options[k] == true end
        function ctx_en:get_property(k) return self.properties[k] or "" end
        function ctx_en:set_property(k, v) self.properties[k] = v end
        function ctx_en:get_commit_text() return self._commit end
        ctx_en.commit_notifier = {
            connect = function(_, cb)
                commit_cb = cb
                return { disconnect = function() commit_cb = nil end }
            end,
        }
        local orig_comp = _G.Component
        _G.Component = { Translator = function() return nil end }
        local env_en = { engine = { context = ctx_en } }
        en.init(env_en)
        _G.Component = orig_comp
        check(commit_cb ~= nil, "en_commit_conn must connect")
        commit_cb(ctx_en)
        check(ctx_en:get_property("nova_ctx_mode") == "zh" and ctx_en:get_property("nova_after_en") == "",
            "english=false commit must NOT enter code/en_prose mode, got " .. ctx_en:get_property("nova_ctx_mode"))
        en.fini(env_en)
    end
end

print("PASS " .. checks .. " feature toggle matrix checks (english / jianpin / typo_correct)")
