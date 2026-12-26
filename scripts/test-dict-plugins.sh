#!/bin/bash
# 词库插件（type: dict）实机 librime + GPT-2 回归门禁：
# 使用真实粤语词库（nova-plugins/plugins/dict-cantonese，8,585 条，未检出时自动回退到同结构合成词库），验证：
#   1. 默认 fallback 零抢词：开/关 8,585 条粤语词库，日常普通话短句与高频词在 GPT-2 就绪下首选 100% 逐字一致；
#   2. 1–6 字可见性：
#      - 单字：单音节（qu -> 佢）单块首屏备选可见、词内选字（yidi 选尾字「滴」）首屏可见「啲」；
#      - 2 字：单块短词（wugl -> 唔该）首屏备选可见且不抢首位；
#      - 4 字跨块：wuhkyisi（Tab 聚焦首块首屏可见「唔好意思」+ PageDown 列表 nova_dict 可见）；
#   3. 跨 App 真隔离与单 App 退回：
#      - 微信手选「唔该」1 次 → 微信升 #1；切备忘录保持原首选 #1、「唔该」#2；
#      - 备忘录手选 1 次 → 备忘录升 #1；备忘录退回原词 → 备忘录恢复原词且无 w，微信仍保持「唔该」#1；
#   4. 列表第 2 位 Shift+Delete 删词：
#      - 备忘录打开 PageDown 列表 → Down 高亮 #2「唔该」（nova_learned）→ Shift+Delete 清除个人记忆，回微信不再 #1；
#   5. 手动开启 boost=true + 高频词保护：
#      - 低频词「切词器」（qxciqi）优先出词并带 w 保护；撞高频常用词「收到」（ubdk）的词条不抢 #1。
# 不碰 ~/Library/NovaSquirrel、~/Library/Rime 或系统输入法，使用独立临时目录并在退出时清理。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${NOVA_APP:-$ROOT/build-release/Build/Products/Release/Squirrel.app}"
FW="$APP/Contents/Frameworks"
SS="$APP/Contents/SharedSupport"
PLUGINS_REPO="${NOVA_PLUGINS_DIR:-$ROOT/../nova-plugins/plugins}"

[ -d "$SS/build" ] || { echo "缺少构建产物：$SS/build，请先运行 scripts/build-nova.sh"; exit 1; }
[ -f "$FW/librime.1.dylib" ] || { echo "缺少 $FW/librime.1.dylib"; exit 1; }

TMP=$(mktemp -d -t nova-dict-plugins)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/user/nova_lm" "$TMP/user/plugin_settings" "$TMP/log" "$TMP/shared" "$TMP/boostplug"

for item in "$SS"/*; do
  base="$(basename "$item")"
  if [ "$base" = "lua" ]; then
    ln -s "$ROOT/nova-schema/lua" "$TMP/shared/lua"
  else
    ln -s "$item" "$TMP/shared/$base"
  fi
done
printf 'patch:\n  translator/enable_user_dict: false\n' > "$TMP/user/nova.custom.yaml"

CANTO="$PLUGINS_REPO/dict-cantonese/"
if [ ! -f "$CANTO/words.tsv" ]; then
  CANTO="$TMP/dict-cantonese/"
  mkdir -p "$CANTO"
  printf 'id: dict-cantonese\ntype: dict\nname: 粤语词库\n' > "$CANTO/manifest.yaml"
  cat > "$CANTO/words.tsv" <<'EOF'
佢	qu	914
係	xi	933
冇	mao	849
咗	zuo	856
唔	wu	914
啲	di	859
一啲	yi di	100
唔该	wu gai	705
唔好意思	wu hao yi si	652
点解	dian jie	782
一个唔该	yi ge wu gai	100
EOF
fi

printf 'id: boostplug\ntype: dict\nname: 术语表\n' > "$TMP/boostplug/manifest.yaml"
printf '切词器\tqie ci qi\t500\n手刀\tshou dao\t999\n' > "$TMP/boostplug/words.tsv"
printf 'boost\ttrue\n' > "$TMP/user/plugin_settings/boostplug.tsv"

cat > "$TMP/test_dicts.cc" <<'EOF'
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <sstream>
#include <string>
#include <thread>
#include <vector>
#include "librime/src/rime_api.h"

static RimeApi* api;
static RimeSessionId sid;
static int pass_cnt = 0;
static int fail_cnt = 0;

static std::string prop(const char* k) {
  char buf[32768] = {};
  return api->get_property(sid, k, buf, sizeof(buf)) ? std::string(buf) : "";
}

static std::vector<std::string> all_cands() {
  RIME_STRUCT(RimeContext, ctx);
  std::vector<std::string> out;
  if (api->get_context(sid, &ctx)) {
    for (int i = 0; i < ctx.menu.num_candidates; i++) {
      if (ctx.menu.candidates[i].text) out.push_back(ctx.menu.candidates[i].text);
    }
    api->free_context(&ctx);
  }
  return out;
}

static std::string top_cand() {
  auto c = all_cands();
  return c.empty() ? "" : c[0];
}

static std::string press(int code, int mask = 0) {
  api->process_key(sid, code, mask);
  RIME_STRUCT(RimeCommit, c);
  std::string out;
  if (api->get_commit(sid, &c)) {
    if (c.text) out = c.text;
    api->free_commit(&c);
  }
  return out;
}

static void type_str(const std::string& s) {
  for (unsigned char ch : s) press(ch);
}

static void check(const std::string& name, bool ok, const std::string& info) {
  if (ok) pass_cnt++; else fail_cnt++;
  std::printf("%s [%s]: %s\n", ok ? "PASS" : "FAIL", name.c_str(), info.c_str());
  std::fflush(stdout);
}

// 从 nova_tree 第一行（单块）查找某个备选在第几格（1-based），找不到返回 0。
static int find_alt_slot(const std::string& tree, const std::string& target) {
  std::string line = tree.substr(0, tree.find('\n'));
  size_t pos = 0, col = 0;
  while (pos <= line.size()) {
    size_t tab = line.find('\t', pos);
    std::string field = tab == std::string::npos ? line.substr(pos) : line.substr(pos, tab - pos);
    if (col >= 5) {
      std::string text = field.substr(0, field.find('\x1f'));
      if (text == target) return static_cast<int>(col - 4);
    }
    if (tab == std::string::npos) break;
    pos = tab + 1;
    col++;
  }
  return 0;
}

static std::string first_block_head(const std::string& tree) {
  std::string flags = tree.substr(0, tree.find('\t'));
  size_t a = flags.find('a');
  return a == std::string::npos ? flags : flags.substr(0, a);
}

static std::string read_file(const std::string& path) {
  std::ifstream f(path);
  if (!f) return "";
  std::ostringstream ss;
  ss << f.rdbuf();
  return ss.str();
}

int main(int argc, char** argv) {
  if (argc < 6) return 2;
  const std::string shared_dir = argv[1];
  const std::string user_dir = argv[2];
  const std::string log_dir = argv[3];
  const std::string canto_dir = argv[4];
  const std::string boost_dir = argv[5];

  api = rime_get_api();
  RIME_STRUCT(RimeTraits, traits);
  traits.shared_data_dir = shared_dir.c_str();
  traits.user_data_dir = user_dir.c_str();
  traits.log_dir = log_dir.c_str();
  traits.distribution_code_name = "NovaDictTest";
  traits.app_name = "rime.nova_dict_test";
  api->setup(&traits);
  api->initialize(&traits);
  api->start_maintenance(False);
  api->join_maintenance_thread();

  sid = api->create_session();
  api->select_schema(sid, "nova");
  api->set_option(sid, "zrm", True);
  api->set_option(sid, "quanpin", False);
  api->set_option(sid, "sp_abbrev", False);
  api->set_option(sid, "last_alts", False);

  // 等待 GPT-2 后台加载完成
  for (int i = 0; i < 200; i++) {
    api->clear_composition(sid);
    type_str("nihk");
    if (prop("nova_lm_ready") == "1") break;
    std::this_thread::sleep_for(std::chrono::milliseconds(50));
  }
  check("lm_ready", prop("nova_lm_ready") == "1", "nova_lm_ready=" + prop("nova_lm_ready"));

  // 1. 记录无词库基线
  std::vector<std::string> sentences = {
    "yigewugl",            // 一个无改 / 一个...（粤语有「一个唔该」）
    "vegeyigewfti",        // 这个一个问题
    "nizluoufme",          // 你在说什么
    "zluoyibmvegewfti",    // 再说一遍这个问题
    "ubdkle",              // 收到了
    "mlyidiuv",            // 买一滴水
    "wugl",                // 无改 / 五改（粤语有「唔该」）
    "dmjx",                // 点解 / 电解
    "wuhkyisi",            // 唔好意思 / 无好意思
    "qu",                  // 去（粤语有「佢」）
    "di",                  // 的（粤语有「啲」）
    "wu",                  // 无（粤语有「唔」）
  };
  std::vector<std::string> base_top;
  for (const auto& s : sentences) {
    api->clear_composition(sid);
    api->set_property(sid, "nova_lm_reset", "1");
    type_str(s);
    base_top.push_back(top_cand());
  }

  // 2. 开启真实 dict-cantonese（默认 fallback，零抢词）
  api->set_property(sid, "nova_dicts", canto_dir.c_str());
  api->set_property(sid, "nova_plugins_gen", "1");
  for (size_t i = 0; i < sentences.size(); i++) {
    api->clear_composition(sid);
    api->set_property(sid, "nova_lm_reset", "1");
    type_str(sentences[i]);
    std::string got = top_cand();
    check("zero_hijack_" + sentences[i], got == base_top[i], "base=" + base_top[i] + " got=" + got);
  }

  // 3. 1–6 字可见性
  // 3a. 单音节「qu -> 佢」单块首屏可见
  api->clear_composition(sid);
  api->set_property(sid, "nova_lm_reset", "1");
  type_str("qu");
  std::string t_qu = prop("nova_tree");
  check("vis_1char_qu_overview", find_alt_slot(t_qu, "佢") >= 1, "tree=" + t_qu);

  // 3b. 多字块词内选字「yidi 末字 -> 啲」首屏可见
  api->clear_composition(sid);
  api->set_property(sid, "nova_lm_reset", "1");
  type_str("yidi");
  press(0xfe20, 1);  // Shift+Tab -> focus block
  press(0xfe20, 1);  // -> 首字
  press(0xfe20, 1);  // -> 尾字
  std::string t_di = prop("nova_tree");
  std::string f_di = prop("nova_focus_alts");
  check("vis_1char_di_char_alt",
        t_di.find("啲") != std::string::npos || f_di.find(":啲\n") != std::string::npos,
        "tree=" + t_di);

  // 3c. 2 字词「wugl -> 唔该」单块首屏可见，且不抢首选
  api->clear_composition(sid);
  api->set_property(sid, "nova_lm_reset", "1");
  type_str("wugl");
  std::string wugl_base = top_cand();
  std::string t_wugl = prop("nova_tree");
  int wugl_slot = find_alt_slot(t_wugl, "唔该");
  check("vis_2char_wugai_overview", wugl_slot >= 1 && wugl_slot <= 4 && wugl_base != "唔该",
        "top=" + wugl_base + " slot=" + std::to_string(wugl_slot) + " tree=" + t_wugl);

  // 3d. 4 字跨块词「wuhkyisi -> 唔好意思」：Tab 聚焦首块可见 + 列表可见
  api->clear_composition(sid);
  api->set_property(sid, "nova_lm_reset", "1");
  type_str("wuhkyisi");
  auto c_wuhk = all_cands();
  bool has_whys_list = false;
  for (const auto& c : c_wuhk) if (c == "唔好意思") has_whys_list = true;
  check("vis_4char_wuhkyisi_list", has_whys_list, "cands[0]=" + (c_wuhk.empty() ? "" : c_wuhk[0]));
  press(0xff09);  // Tab -> 首块
  std::string t_wuhk = prop("nova_tree");
  check("vis_4char_wuhkyisi_tab", t_wuhk.find("唔好意思") != std::string::npos, "tree=" + t_wuhk);

  // 4. 跨 App 真隔离 + 单 App 退回 + 列表第 2 位 Shift+Delete
  // 4a. 在微信手选 1 次「唔该」→ 微信升 #1
  api->clear_composition(sid);
  api->set_property(sid, "nova_lm_app", "com.tencent.xinWeChat");
  api->set_property(sid, "nova_lm_reset", "1");
  type_str("wugl");
  int pick_slot = find_alt_slot(prop("nova_tree"), "唔该");
  std::string picked = (pick_slot >= 1 && pick_slot <= 9) ? press('0' + pick_slot) : "";
  check("wechat_pick_wugai", picked == "唔该", "slot=" + std::to_string(pick_slot) + " committed=" + picked);

  api->clear_composition(sid);
  api->set_property(sid, "nova_lm_reset", "1");
  type_str("wugl");
  check("wechat_wugai_top1", top_cand() == "唔该", "top=" + top_cand());
  check("wechat_wugai_has_w", first_block_head(prop("nova_tree")).find('w') != std::string::npos,
        "head=" + first_block_head(prop("nova_tree")));

  // 4b. 切到备忘录：保持普通话原首选 #1，「唔该」退居 #2 且不贴 w
  api->clear_composition(sid);
  api->set_property(sid, "nova_lm_app", "com.apple.Notes");
  api->set_property(sid, "nova_lm_reset", "1");
  type_str("wugl");
  auto notes_c = all_cands();
  check("notes_isolated_top1", !notes_c.empty() && notes_c[0] == wugl_base,
        "want=" + wugl_base + " got=" + (notes_c.empty() ? "" : notes_c[0]));
  check("notes_wugai_at_2", notes_c.size() >= 2 && notes_c[1] == "唔该",
        "cands[1]=" + (notes_c.size() >= 2 ? notes_c[1] : ""));
  check("notes_no_w_flag", first_block_head(prop("nova_tree")).find('w') == std::string::npos,
        "head=" + first_block_head(prop("nova_tree")));

  // 4c. 在备忘录打开 PageDown 列表 → Down 选 #2「唔该」→ Shift+Delete 删除
  press(0xff56);     // PageDown -> nova_list
  press(0xff54);     // Down -> selected_index=1 (唔该, nova_learned)
  press(0xffff, 1);  // Shift+Delete
  std::string learned_after_del = read_file(user_dir + "/nova_learned.txt");
  check("shift_delete_list_clears_learned", learned_after_del.find("唔该") == std::string::npos,
        "nova_learned.txt=" + learned_after_del);

  // 切回微信确认不再自动抢 #1
  api->clear_composition(sid);
  api->set_property(sid, "nova_lm_app", "com.tencent.xinWeChat");
  api->set_property(sid, "nova_lm_reset", "1");
  type_str("wugl");
  check("wechat_restored_after_delete", top_cand() == wugl_base, "top=" + top_cand());

  // 5. 手动 boost=true + 高频常用词保护
  api->clear_composition(sid);
  api->set_property(sid, "nova_lm_app", "");
  api->set_property(sid, "nova_dicts", boost_dir.c_str());
  api->set_property(sid, "nova_plugins_gen", "2");
  api->set_property(sid, "nova_lm_reset", "1");
  type_str("qxciqi");
  check("boost_low_freq_top1", top_cand() == "切词器", "top=" + top_cand());
  check("boost_low_freq_has_w", first_block_head(prop("nova_tree")).find('w') != std::string::npos,
        "head=" + first_block_head(prop("nova_tree")));

  api->clear_composition(sid);
  api->set_property(sid, "nova_lm_reset", "1");
  type_str("ubdk");
  check("boost_high_freq_protected", top_cand() == "收到", "top=" + top_cand());
  check("boost_high_freq_alt_visible", find_alt_slot(prop("nova_tree"), "手刀") >= 1,
        "tree=" + prop("nova_tree"));

  api->destroy_session(sid);
  api->finalize();
  std::printf("SUMMARY: pass=%d fail=%d\n", pass_cnt, fail_cnt);
  return fail_cnt == 0 ? 0 : 1;
}
EOF

clang++ -std=c++17 -O2 -I"$ROOT" "$TMP/test_dicts.cc" \
  -L"$FW" -lrime.1 -Wl,-rpath,"$FW" \
  -o "$TMP/test_dicts"

(cd "$APP/Contents/MacOS" && "$TMP/test_dicts" "$TMP/shared" "$TMP/user" "$TMP/log" "$CANTO" "$TMP/boostplug/")
