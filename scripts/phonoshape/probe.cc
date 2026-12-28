// Isolated Rime replay. TSV: id, context, layout, aux, keys. "-" = stock
// layout.
// "+" continues the previous composition (e.g. the BackSpace following a
// commit).
#ifdef _WIN32
#include <rime_api.h>
#else
#include "librime/src/rime_api.h"
#endif
#include <chrono>
#include <cstdlib>
#include <ctime>
#include <fstream>
#include <iostream>
#include <map>
#include <string>
#include <thread>
#include <vector>
#ifdef __APPLE__
#include <mach/mach.h>
#endif
using namespace std;
int main(int argc, char** argv) {
  if (argc != 4) return 2;
  auto a = rime_get_api();
  RIME_STRUCT(RimeTraits, t);
  t.shared_data_dir = argv[1];
  t.user_data_dir = argv[2];
  t.log_dir = argv[3];
  t.app_name = "rime.nova-phonoshape";
  t.min_log_level = 2;
  a->setup(&t);
  a->deployer_initialize(&t);
  a->initialize(&t);
  a->deploy_config_file("nova.schema.yaml", "schema/version");
  a->join_maintenance_thread();
  auto s = a->create_session();
  if (!s || !a->select_schema(s, "nova")) return 3;
  auto get = [&](const char* k) {
    char b[65536] = {};
    a->get_property(s, k, b, sizeof b);
    return string(b);
  };
  auto put = [&](const char* k, string v) { a->set_property(s, k, v.c_str()); };
  a->set_option(s, "zrm", True);
  // A model override is local to the isolated replay session. Give the async
  // loader time to swap weights even when the built-in model is ready first.
  if (const char* model = getenv("NOVA_PS_REPLAY_MODEL")) {
    put("nova_lm_model", model);
    for (int i = 0; i < 60; ++i) {
      a->process_key(s, 'a', 0);
      a->clear_composition(s);
      this_thread::sleep_for(chrono::milliseconds(100));
    }
  }
  for (int i = 0; i < 100 && get("nova_lm_ready") != "1"; ++i) {
    a->process_key(s, 'a', 0);
    a->clear_composition(s);
    this_thread::sleep_for(chrono::milliseconds(50));
  }
  if (get("nova_lm_ready") != "1") return 4;
  map<string, int> special = {
      {"bs", 0xff08},    {"tab", 0xff09}, {"esc", 0xff1b}, {"left", 0xff51},
      {"right", 0xff53}, {"del", 0xffff}, {"space", 32},   {"end", 0xff57}};
  // Optional diagnostics for benchmark datasets only. Never trace live typing.
  const bool measure = getenv("NOVA_PS_PERF") != nullptr;
  const bool metrics = getenv("NOVA_PS_METRICS") != nullptr;
  const char* pause = metrics ? getenv("NOVA_PS_PAUSE_MS") : nullptr;
  const int pause_ms = pause ? atoi(pause) : 0;
  if (pause_ms < 0 || pause_ms > 1000) return 5;
  const bool matrix = getenv("NOVA_PS_MATRIX") != nullptr;
  ofstream trace;
  if (auto path = getenv("NOVA_PS_TRACE")) {
    trace.open(path);
    if (!trace) return 6;
  }
  if (trace.is_open() || measure || metrics || (matrix && getenv("NOVA_PS_REPLAY_MODEL")))
    put("nova_ps_measure", "1");
  string line;
  while (getline(cin, line)) {
    vector<string> f;
    size_t p = 0;
    for (int i = 0; i < 4; ++i) {
      auto j = line.find('\t', p);
      if (j == string::npos) return 5;
      f.push_back(line.substr(p, j - p));
      p = j + 1;
    }
    if (f[1] != "+") {
      a->clear_composition(s);
      bool ps = f[3] != "-";
      a->set_option(s, "zrm", !ps && f[2] == "zrm");
      a->set_option(s, "quanpin", !ps && f[2] == "quanpin");
      put("nova_layout", ps ? "smart-phonoshape" : f[2]);
      put("nova_layout_type", ps ? "phonoshape" : "");
      put("nova_ps_sp", f[2]);
      put("nova_ps_aux", f[3]);
      put("nova_lm_surrounding", f[1].empty() ? "-" : f[1]);
      put("nova_learn_off", f[0].find("private") == 0 ? "1" : "");
    }
    string committed, us;
    int ordinal = 0;
    const bool numeric = !f[0].empty() && f[0].find_first_not_of("0123456789") == string::npos;
    const bool sample = numeric && (measure || metrics);
    while (p < line.size()) {
      int key = (unsigned char)line[p++];
      if (key == '{') {
        auto j = line.find('}', p);
        key = special.at(line.substr(p, j - p));
        p = j + 1;
      }
      ++ordinal;
      if (metrics && numeric) put("nova_ps_review", "");
      auto cpu = sample ? std::clock() : 0;
      auto before = chrono::steady_clock::now();
      a->process_key(s, key, 0);
      auto dt = chrono::duration_cast<chrono::microseconds>(
                    chrono::steady_clock::now() - before)
                    .count();
      if (sample && (metrics || dt > 50000) && cpu != -1) {
        // Process CPU time includes worker threads; it can exceed elapsed time.
        auto cpu_us = (std::clock() - cpu) * 1000000.0 / CLOCKS_PER_SEC;
        cerr << (metrics ? "key\t" : "slow_key\t") << f[0] << '\t' << ordinal << '\t' << dt << '\t'
             << static_cast<long long>(cpu_us);
        if (metrics) cerr << '\t' << get("nova_ps_review");
        cerr << '\n';
      }
      us += to_string(dt) + ",";
      RIME_STRUCT(RimeCommit, c);
      if (a->get_commit(s, &c)) {
        committed += c.text;
        a->free_commit(&c);
      }
      // Let background work proceed without charging the pause to process_key.
      if (numeric && pause_ms && p < line.size())
        this_thread::sleep_for(chrono::milliseconds(pause_ms));
    }
    string top;
    RIME_STRUCT(RimeContext, cx);
    if (a->get_context(s, &cx)) {
      if (cx.menu.num_candidates) top = cx.menu.candidates[0].text;
      a->free_context(&cx);
    }
    auto tree = get("nova_tree");
#ifdef __APPLE__
    if (metrics && numeric) {
      task_vm_info_data_t vm{};
      mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
      if (task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&vm), &count) == KERN_SUCCESS)
        cerr << "footprint\t" << f[0] << '\t' << vm.phys_footprint << '\n';
    }
#endif
    if (f[0] == "private.live") {
      const char* raw = a->get_input(s);
      string choices;
      size_t pos = 0;
      while (pos < tree.size()) {
        size_t end = tree.find('\n', pos);
        auto block = tree.substr(pos, end - pos);
        auto tab = block.find('\t');
        if (tab != string::npos &&
            block.substr(0, tab).find_first_of("of") != string::npos) {
          for (int j = 0; j < 4 && tab != string::npos; ++j)
            tab = block.find('\t', tab + 1);
          int n = 1;
          while (tab != string::npos) {
            auto sep = block.find('\x1f', tab + 1);
            if (sep == string::npos) break;
            choices += " " + to_string(n++) + "." +
                       block.substr(tab + 1, sep - tab - 1);
            tab = block.find('\t', sep + 1);
          }
        }
        if (end == string::npos) break;
        pos = end + 1;
      }
      cout << (raw ? raw : "") << '\t' << top << '\t' << committed << '\t' << choices;
      if (matrix) {
        cout << '\t' << us << '\t';
        // Preserve the ordinary tree byte for byte, including control characters.
        if (f[3] == "-") {
          const char* digits = "0123456789abcdef";
          for (unsigned char c : tree) cout << digits[c >> 4] << digits[c & 15];
        }
      }
      cout << endl;
      continue;
    }
    if (trace.is_open() && f[3] != "-" && f[1] != "+" &&
        f[0].find_first_not_of("0123456789") == string::npos) {
      string proposals = get("nova_ps_proposals");
      for (auto& c : proposals)
        if (c == '\n') c = ' ';
      trace << f[0] << '\t' << get("nova_ps_query") << '\t' << proposals << '\t'
            << get("nova_ps_pick") << '\t' << get("nova_ps_tail_word");
      auto count = get("nova_ps_count");
      for (int i = 1; i <= (count.empty() ? 0 : stoi(count)); ++i)
        trace << '\t' << get(("nova_ps_text_" + to_string(i)).c_str());
      trace << '\n';
    }
    for (auto& c : tree)
      if ((unsigned char)c < ' ') c = '|';
    cout << f[0] << '\t' << top << '\t' << committed << '\t' << us << '\t'
         << tree << endl;
  }
  if (trace.is_open() || measure || metrics) {
    auto retries = get("nova_ps_retries");
    cerr << "ps_tree_retries=" << (retries.empty() ? "0" : retries) << endl;
    if (metrics) cerr << "ps_rank_batches=" << get("nova_ps_batches") << endl;
    if (metrics) cerr << "ps_parents=" << get("nova_ps_parents") << endl;
  }
  if (matrix && getenv("NOVA_PS_REPLAY_MODEL")) {
    cerr << "ps_bpe_queries=" << get("nova_ps_bpe_queries") << endl;
    cerr << "ps_bpe_hits=" << get("nova_ps_bpe_hits") << endl;
    cerr << "ps_rank_batches=" << get("nova_ps_batches") << endl;
  }
  a->destroy_session(s);
  a->finalize();
}
