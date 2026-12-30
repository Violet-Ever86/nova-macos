#!/bin/bash
# 中英混输的实机回归（librime + GPT-2）：
#   1. 双拼句子里夹英文词：按两键切不通时才认；三个字母的英文词后面，中文按错开一位的键重新配对；
#   2. 拿不准时首选不变，带英文的写法排第 2，按 1（第一个备选）上屏的就是它；
#   3. 选过一个中文词后英文词不丢（全拼、双拼）；错开一位的中文不学进个人词库；
#   4. 纯中文逐键打，每一步的首选和关掉中英混输时一样（避开本身就是英文词的双拼，如小鹤 women）；打错键撞上生僻三字母词时不当英文。
# 不碰 ~/Library/NovaSquirrel，独立临时目录，退出即清理。用法：bash scripts/test-english-mix.sh（NOVA_APP 可换一份构建）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${NOVA_APP:-$ROOT/build-release/Build/Products/Release/Squirrel.app}"
FW="$APP/Contents/Frameworks"; SS="$APP/Contents/SharedSupport"
[ -d "$SS/build" ] || { echo "缺少构建产物，请先运行 scripts/build-nova.sh"; exit 1; }
T=$(mktemp -d -t nova-enmix); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/user" "$T/log" "$T/shared"
for item in "$SS"/*; do
  base="$(basename "$item")"
  if [ "$base" = lua ]; then ln -s "$ROOT/nova-schema/lua" "$T/shared/lua"; else ln -s "$item" "$T/shared/$base"; fi
done
cat > "$T/t.cc" <<'EOF'
#include <chrono>
#include <cstdio>
#include <fstream>
#include <map>
#include <set>
#include <string>
#include <thread>
#include <vector>
#include "librime/src/rime_api.h"
using std::string;
static RimeApi* api; static RimeSessionId sid; static int failures = 0; static string committed;
static void key(int k) {
  api->process_key(sid, k, 0);
  RIME_STRUCT(RimeCommit, cm);
  if (api->get_commit(sid, &cm)) { committed += cm.text ? cm.text : ""; api->free_commit(&cm); }
}
static void use(const char* layout) {
  api->clear_composition(sid);
  const string l = layout;
  api->set_option(sid, "zrm", l == "zrm"); api->set_option(sid, "quanpin", l == "quanpin"); api->set_option(sid, "english", True);
  api->set_option(sid, "jianpin", True); api->set_option(sid, "typo_correct", True);
  api->set_property(sid, "nova_layout", layout); api->set_property(sid, "nova_plugins_gen", "1");
  api->set_property(sid, "nova_lm_reset", "1"); committed.clear();
}
static void type(const string& s) { for (unsigned char c : s) key(c); }
static string prop(const char* n) { static char b[16384]; b[0] = 0; api->get_property(sid, n, b, sizeof b); return b; }
static string top() {
  RIME_STRUCT(RimeContext, c); string t;
  if (api->get_context(sid, &c)) { if (c.menu.num_candidates) t = c.menu.candidates[0].text; api->free_context(&c); }
  return t;
}
static void check(bool ok, const string& name, const string& detail) {
  if (!ok) failures++;
  if (!ok || name[0] != '.') std::printf("%s [%s] %s\n", ok ? "PASS" : "FAIL", name.c_str(), detail.c_str());
}
// 打错键那一行（标记头含 t）；没有时为空。
static string typo_line() {
  const string t = prop("nova_tree"); size_t p = 0;
  while (p < t.size()) {
    size_t e = t.find('\n', p); if (e == string::npos) e = t.size();
    const string l = t.substr(p, e - p); p = e + 1;
    if (l.substr(0, l.find('a')).find('t') != string::npos) return l;
  }
  return "";
}
int main(int, char** v) {
  api = rime_get_api(); RIME_STRUCT(RimeTraits, t);
  t.shared_data_dir = v[1]; t.user_data_dir = v[2]; t.log_dir = v[3]; t.app_name = "rime.nova-enmix"; t.min_log_level = 2;
  api->setup(&t); api->initialize(&t);
  if (api->start_maintenance(True)) api->join_maintenance_thread();
  sid = api->create_session(); if (!api->select_schema(sid, "nova")) return 1;
  for (int i = 0; i < 600 && prop("nova_lm_ready") != "1"; i++) { use("zrm"); type("ni"); std::this_thread::sleep_for(std::chrono::milliseconds(50)); }
  if (prop("nova_lm_ready") != "1") { std::puts("FAIL 模型没加载"); return 1; }

  auto second = [] { RIME_STRUCT(RimeContext, c); string r;
    if (api->get_context(sid, &c)) { if (c.menu.num_candidates > 1) r = c.menu.candidates[1].text; api->free_context(&c); } return r; };
  struct Case { const char *layout, *in, *want; };
  for (auto& c : {Case{"quanpin", "ba'nova", "把nova"}, Case{"quanpin", "ba'novafangdaozhongjian", "把nova放到中间"},
         Case{"quanpin", "zhege'novahaoyong", "这个nova好用"}, Case{"quanpin", "xi'an", "西安"},
         Case{"flypy", "woysgithub", "我用github"}, Case{"flypy", "woyspython", "我用python"}, Case{"zrm", "woysgithub", "我用github"},
         Case{"flypy", "vegeapihfhc", "这个api很好"}, Case{"flypy", "fageemailgwwo", "发个email给我"}, Case{"zrm", "githubhfhk", "github很好"},
         Case{"flypy", "github", "github"}, Case{"quanpin", "fageemailgeiwo", "发个email给我"}}) {
    use(c.layout); type(c.in); check(top() == c.want, string(c.layout) + " " + c.in, top());
    committed.clear(); key(' '); check(committed == c.want, string(c.in) + " 空格上屏", committed);
  }
  struct Two { const char *layout, *in, *first, *second; };
  for (auto& c : {Two{"quanpin", "jintiandemeetingquxiaole", "今天的么额听取消了", "今天的meeting取消了"},
         Two{"flypy", "vegenature", "这个拿土热", "这个nature"}, Two{"flypy", "womfdebug", "我们的不", "我们的bug"}}) {
    use(c.layout); type(c.in); check(top() == c.first && second() == c.second, string(c.layout) + " " + c.in + " 第 2 位", top() + "，" + second());
    committed.clear(); key('1'); check(committed == c.second, string(c.in) + " 按 1 换成英文写法", committed);
  }
  // 选过一个中文词，英文词还在。
  use("quanpin"); type("woyongpythonxiedaima"); for (int i = 0; i < 3; i++) key(0xff09); key('2');
  check(top().find("我用python") == 0 && top() != "我用python写代码", "全拼选字后英文还在", top());
  use("flypy"); type("vegeapihfhc"); for (int i = 0; i < 3; i++) key(0xff09);
  const string before = top(); key('2');
  check(top().find("这个api") == 0 && top() != before, "小鹤选字后英文还在", before + " -> " + top());
  key('1');  // 焦点已到后一个字，连着再选一个：连选两个单字才会造词
  const string picked = top();
  auto learned = [&] { std::ifstream f(string(v[2]) + "/nova_learned.txt"); return string(std::istreambuf_iterator<char>(f), {}); };
  const string was = learned();
  committed.clear(); key(' '); if (committed.empty()) key(' ');
  check(committed.find("这个api") == 0 && committed == picked, "选字后上屏", committed);
  check(learned() == was, "错开一位的编码不进个人词库", learned());
  // 错开一位的中文上选完字接着打、退格：新字母接在后面，英文词和选过的字都在。
  use("flypy"); type("vegeapihfhc"); for (int i = 0; i < 3; i++) key(0xff09); key('1');
  const string chose = top(); type("ma");
  check(top().find(chose) == 0 && top() != chose, "选字后接着打", chose + " -> " + top());
  key(0xff08); key(0xff08); check(top() == chose, "再退格两次", top());
  for (auto& c : {Case{"flypy", "vegeapihfhcwomf", "好吗我们"}, Case{"zrm", "vegeapihfhkwomf", "好吗我们"}}) {
    use(c.layout); type(c.in); for (int i = 0; i < 3; i++) key(0xff09); key('1'); type("ma");
    const string t = top(), w = c.want;
    check(t.find("这个api") == 0 && t.size() > w.size() && t.substr(t.size() - w.size()) == w, string(c.layout) + " 句中选字后往中间插字", t);
  }
  // 末尾只打了一半的英文词：满 5 个字母成英文块，空格上屏打的字母，改错键的备选还能选；4 个字母照旧让给改错键。
  for (auto& c : {Case{"flypy", "woyspytho", "我用pytho"}, Case{"flypy", "woysjavasc", "我用javasc"}, Case{"flypy", "becau", "becau"},
         Case{"zrm", "woysgithu", "我用githu"}, Case{"mspy", "woysgithu", "我用githu"}, Case{"sogou", "woysgithu", "我用githu"}}) {
    use(c.layout); type(c.in); check(top() == c.want && typo_line().empty(), string(c.layout) + " " + c.in + " 词头", top());
    committed.clear(); key(' '); check(committed == c.want, string(c.in) + " 词头空格上屏", committed);
  }
  use("flypy"); type("woyspyth"); check(!typo_line().empty(), "4 个字母的词头仍是打错键", top());
  type("o"); const string half = top(); type("n"); check(half == "我用pytho" && top() == "我用python", "接着打完整个词", half + " -> " + top());
  key(0xff08); check(top() == half, "退格回到词头", top()); key(0xff08); check(!typo_line().empty(), "再退格回到打错键", top());
  use("zrm"); type("yihousi"); check(top() == "疑惑" && !typo_line().empty(), "词头不从中文词中间切开", top());
  // 半截英文词只给那一步看，接着打下去和关掉中英混输一样（错键碰巧撞上词头 equin、hoode 时中文不跟着变）。
  for (auto& c : {Case{"flypy", "vjequinixlycde", ""}, Case{"flypy", "tkieiggsjqhvhoodejlli", ""}}) {
    string seen[2];
    for (int on = 0; on < 2; on++) { use(c.layout); api->set_option(sid, "english", on ? True : False); type(c.in); seen[on] = top() + prop("nova_tree"); }
    check(seen[0] == seen[1], string(c.in) + " 过了词头不留痕迹", seen[0] + " / " + seen[1]);
  }
  // 装着市场插件「英文词头补全」：双拼的词头也有补全，首选不变，数字键选中直接上屏。
  if (v[4] && *v[4]) {
    for (auto& c : {Case{"flypy", "woyspytho", "我用python"}, Case{"flypy", "woysjavasc", "我用javascript"}, Case{"flypy", "becau", "because"},
                    Case{"zrm", "woysgithu", "我用github"}, Case{"mspy", "woysgithu", "我用github"}, Case{"sogou", "woysgithu", "我用github"}}) {
      use(c.layout); type(c.in); const string plain = top();
      bool same = true, got = false;
      for (char d = '1'; d <= '9' && !got; d++) {
        use(c.layout); api->set_property(sid, "nova_hooks", v[4]); api->set_property(sid, "nova_plugins_gen", "2"); type(c.in);
        same = same && top() == plain; key(d); got = committed == c.want;
      }
      check(same && got, string(c.layout) + " " + c.in + " 插件补全", committed);
      api->set_property(sid, "nova_hooks", "");
    }
  } else std::puts("SKIP 没找到 english-complete 插件，补全没测");
  // 停在词头时给前面的词选字，再接着打：选过的字还在，词块树和关掉中英混输一样。
  for (const char* in : {"woysexpen", "nihcexpen"}) {
    string seen[2];
    for (int on = 0; on < 2; on++) {
      use("flypy"); api->set_option(sid, "english", on ? True : False); type(in); key(0xff09); key('1');
      if (on) check(top().find("expen") != string::npos, string(in) + " 选字后词头还在", top());
      key(0xff09); if (string(in) == "nihcexpen") key(0xff09); key('n'); seen[on] = top() + prop("nova_tree");
    }
    check(seen[0] == seen[1], string(in) + " 选字后接着打", seen[0] + " / " + seen[1]);
  }
  use("flypy"); type("woyspytho1"); check(top() == "我用葡糖", "词头上选改错键的备选", top());
  // 纯中文每一步的首选和关掉中英混输一样；撞上生僻三字母词的错键不当英文。
  for (auto& c : {Case{"flypy", "jbtmtmqivfbucoo", ""}, Case{"flypy", "kjleyixxwfdhhlhuibudsle", ""}, Case{"zrm", "womfmytmyiqiquigdijx", ""},
         Case{"flypy", "duddgelwbcbc", ""}, Case{"flypy", "wodeguojwhf", ""}}) {
    std::vector<string> seen[2];
    for (int on = 0; on < 2; on++) { use(c.layout); api->set_option(sid, "english", on ? True : False);
      for (const char* p = c.in; *p; p++) { key((unsigned char)*p); seen[on].push_back(top()); } }
    size_t k = 0; while (k < seen[0].size() && seen[0][k] == seen[1][k]) k++;
    check(k == seen[0].size(), string(c.layout) + " " + c.in + " 逐键首选不变", k < seen[0].size() ? seen[0][k] + " / " + seen[1][k] : seen[1].back());
  }
  api->clear_composition(sid);
  std::printf("%d 处失败\n", failures);
  api->destroy_session(sid); api->finalize(); return failures ? 1 : 0;
}
EOF
HOOK="${NOVA_PLUGINS_DIR:-$ROOT/../nova-plugins/plugins}/english-complete"; [ -f "$HOOK/hook.lua" ] || HOOK=""
clang++ -std=c++17 -O2 "$T/t.cc" -I"$ROOT" -L"$FW" -lrime.1 -Wl,-rpath,"$FW" -o "$T/t"
(cd "$APP/Contents/MacOS" && "$T/t" "$T/shared" "$T/user" "$T/log" "$HOOK")
