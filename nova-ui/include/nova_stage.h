// C++17, platform independent. The caller authenticates the package and
// resolves image references. A stage contains no file paths or executable code.
#pragma once

#include <charconv>
#include <cstddef>
#include <string>
#include <string_view>
#include <system_error>
#include <utility>
#include <vector>

#define NOVA_STAGE_VERSION 1

namespace nova_stage {
inline constexpr std::size_t kMaxBytes = 16 * 1024;
inline constexpr std::size_t kMaxOps = 32;
inline constexpr int kMaxParticles = 2048;

struct Op {
  std::string name;
  std::vector<int> args;
};

struct Spec {
  int height = 0;
  std::vector<Op> ops;
};

inline bool UsesLayer(const Op& op) {
  return op.name == "image" || op.name == "blink" || op.name == "gather";
}

inline std::string LayerName(int layer) {
  return "layer-" + std::to_string(layer) + ".png";
}

namespace detail {
inline bool In(int n, int low, int high) { return n >= low && n <= high; }
inline bool Position(int n) { return In(n, -512, 512); }
inline bool Size(int n) { return In(n, 1, 512); }
inline bool Time(int n) { return In(n, 50, 60000); }

struct Budget {
  int particles = 0;
  bool emitter = false;
  bool wake = false;
  bool Add(int count) {
    if (!In(count, 1, 1024)) return false;
    particles += count;
    return particles <= kMaxParticles;
  }
};

inline bool Valid(const Op& op, Budget& budget) {
  const auto& a = op.args;
  if (UsesLayer(op)) {
    if (a.size() < 6 || !In(a[0], 1, 16) || !In(a[1], 0, op.name == "image" ? 3 : 2) ||
        !Position(a[2]) || !Position(a[3]) || !Size(a[4]) || !Size(a[5]))
      return false;
    if (op.name == "image") return a.size() == 6;
    if (op.name == "blink")
      return a.size() == 8 && Time(a[6]) && Time(a[7]) && a[7] <= a[6];
    return a.size() == 9 && In(a[6], 1, 128) && Time(a[7]) && budget.Add(a[8]);
  }
  if (op.name == "pulse")
    return a.size() == 4 && Position(a[0]) && Position(a[1]) && In(a[2], 1, 128) && Time(a[3]);
  if (op.name == "halo")
    return a.size() == 6 && Position(a[0]) && Position(a[1]) && In(a[2], 1, 128) &&
           Time(a[3]) && 1 <= a[4] && a[4] < a[5] && a[5] <= 100;
  if (op.name == "meter")
    return (a.size() == 6 || (a.size() == 7 && In(a[6], 0, 1))) &&
           Position(a[0]) && Position(a[1]) && Size(a[2]) && Size(a[3]) &&
           In(a[4], 1, 128) && In(a[5], 0, 1);
  if (op.name == "wake") {
    if (budget.wake) return false;
    budget.wake = true;
    return a.size() == 8 && Position(a[0]) && Position(a[1]) && In(a[2], 10, 300) &&
           In(a[3], 1, 64) && In(a[4], 100, 3000) && In(a[5], 1, 96) &&
           In(a[6], 0, 0xffffff) && In(a[7], 0, 0xffffff) && budget.Add(a[5]);
  }

  // The remaining commands start with left and right insets and a y coordinate.
  if (a.size() < 5 || !In(a[0], 0, 512) || !In(a[1], 0, 512) || !Position(a[2]))
    return false;
  if (op.name == "wave")
    return In(a[3], 1, 128) && In(a[4], 1, 256) &&
           (a.size() == 5 || (a.size() == 8 && In(a[5], 1, 128) &&
                              In(a[6], 4, 32) && In(a[7], 1, 128)));
  if (op.name == "emit") {
    if (budget.emitter) return false;
    budget.emitter = true;
    return a.size() == 7 && In(a[3], 0, 20) && In(a[4], 0, 1) && In(a[5], 1, 32) &&
           a[5] >= a[3] && In(a[6], 1, 256);
  }
  return (op.name == "sparkle" || op.name == "ripple") && a.size() == 5 &&
         Size(a[3]) && budget.Add(a[4]);
}

inline bool ReadLine(std::string_view& input, std::string_view& line) {
  const auto end = input.find('\n');
  line = input.substr(0, end);
  if (end == std::string_view::npos) {
    input = {};
  } else {
    input.remove_prefix(end + 1);
    if (!line.empty() && line.back() == '\r') line.remove_suffix(1);
  }
  return !line.empty();
}

// from_chars is independent of the process locale and detects int overflow.
inline bool ReadOp(std::string_view line, Op& op) {
  const auto first = line.find(' ');
  if (first == 0 || first == std::string_view::npos) return false;
  op.name.assign(line.data(), first);
  const char* pos = line.data() + first;
  const char* end = line.data() + line.size();
  while (pos < end) {
    if (*pos != ' ' || op.args.size() >= 9) return false;
    do { ++pos; } while (pos < end && *pos == ' ');
    if (pos == end) return false;
    int n = 0;
    const auto parsed = std::from_chars(pos, end, n);
    if (parsed.ec != std::errc{}) return false;
    op.args.push_back(n);
    pos = parsed.ptr;
  }
  return true;
}
}  // namespace detail

// ASCII commands, LF or CRLF. The last command may omit its line ending.
// Never publish a partial stage on malformed input.
inline bool Parse(const std::string& bytes, Spec& out) {
  out = {};
  if (bytes.size() > kMaxBytes) return false;
  std::string_view input(bytes), line;
  if (!detail::ReadLine(input, line) || line != "NOVASTAGE 1") return false;
  Op height;
  if (!detail::ReadLine(input, line) || !detail::ReadOp(line, height) ||
      height.name != "height" || height.args.size() != 1 || !detail::Size(height.args[0]))
    return false;
  Spec result;
  result.height = height.args[0];
  detail::Budget budget;
  while (!input.empty()) {
    if (result.ops.size() >= kMaxOps || !detail::ReadLine(input, line)) return false;
    Op op;
    if (!detail::ReadOp(line, op) || !detail::Valid(op, budget)) return false;
    result.ops.push_back(std::move(op));
  }
  if (result.ops.empty()) return false;
  out = std::move(result);
  return true;
}
}  // namespace nova_stage
