#include "../include/nova_fx.h"

#include <algorithm>
#include <charconv>
#include <cmath>
#include <cstring>
#include <iterator>
#include <memory>
#include <string_view>
#include <vector>

struct NovaFx {
  NovaFxAnchor anchor = NOVA_FX_BACKGROUND;
  int columns = 0, width = 0, tile_w = 0, tile_h = 0;
  int plays = 0, idle_from = 0, idle_ms = 0, cover = -1;
  std::vector<uint32_t> ends;
};

namespace {
using View = std::string_view;

bool Number(View s, int low, int high, int& result) {
  if (s.empty() || s.front() < '0' || s.front() > '9') return false;
  auto end = s.data() + s.size();
  const auto parsed = std::from_chars(s.data(), end, result);
  return parsed.ec == std::errc{} && parsed.ptr == end && result >= low && result <= high;
}

bool Durations(View s, std::vector<uint32_t>& ends) {
  uint32_t total = 0;
  for (;;) {
    int ms;
    const auto pos = s.find(',');
    if (ends.size() >= NOVA_FX_MAX_FRAMES || !Number(s.substr(0, pos), 1, 3600000, ms)) return false;
    total += ms;
    if (total > 3600000) return false;
    ends.push_back(total);
    if (pos == View::npos) return true;
    s.remove_prefix(pos + 1);
  }
}

bool Parse(View header, NovaFx& fx) {
  constexpr View magic = "NOVAFX 1\n";
  if (header.substr(0, magic.size()) != magic) return false;
  header.remove_prefix(magic.size());
  constexpr View keys[] = {"anchor", "columns", "durations", "width", "plays", "idle_from", "idle_ms", "cover"};
  unsigned seen = 0;
  while (!header.empty()) {
    const auto end = header.find('\n');
    if (end == View::npos) return false;
    const View line = header.substr(0, end);
    header.remove_prefix(end + 1);
    const auto eq = line.find('=');
    if (eq == View::npos) return false;
    const View value = line.substr(eq + 1);
    const auto k = std::find(std::begin(keys), std::end(keys), line.substr(0, eq));
    if (k == std::end(keys)) return false;
    const auto key = k - keys;
    if (seen & (1u << key)) return false;
    seen |= 1u << key;
    switch (key) {
      case 0:
        if (value == "background") fx.anchor = NOVA_FX_BACKGROUND;
        else if (value == "left") fx.anchor = NOVA_FX_LEFT;
        else if (value == "right") fx.anchor = NOVA_FX_RIGHT;
        else return false;
        break;
      case 1: if (!Number(value, 1, NOVA_FX_MAX_FRAMES, fx.columns)) return false; break;
      case 2: if (!Durations(value, fx.ends)) return false; break;
      case 3: if (!Number(value, 1, 256, fx.width)) return false; break;
      case 4: if (!Number(value, 0, 65536, fx.plays)) return false; break;
      case 5: if (!Number(value, 1, NOVA_FX_MAX_FRAMES, fx.idle_from)) return false; break;
      case 6: if (!Number(value, 100, 60000, fx.idle_ms)) return false; break;
      case 7: if (!Number(value, 0, 100, fx.cover)) return false; break;
    }
  }
  if ((seen & 7u) != 7u || fx.columns > int(fx.ends.size())) return false;
  if (fx.cover >= 0 && fx.anchor != NOVA_FX_BACKGROUND) return false;
  if ((fx.anchor == NOVA_FX_BACKGROUND) != (fx.width == 0)) return false;
  return (fx.idle_from == 0) == (fx.idle_ms == 0) && fx.idle_from < int(fx.ends.size()) &&
         !(fx.idle_from && fx.plays);
}

uint32_t BigEndian(const uint8_t* p) {
  return (uint32_t(p[0]) << 24) | (uint32_t(p[1]) << 16) | (uint32_t(p[2]) << 8) | p[3];
}

// Only a single, non-interlaced RGB/RGBA8 PNG. Disallow APNG, embedded
// profiles and compressed metadata. A decoder cannot expand arbitrary extras.
bool Atlas(const uint8_t* png, size_t size, NovaFx& fx, NovaFxInfo& info) {
  if (size < 45 || std::memcmp(png, "\x89PNG\r\n\x1a\n", 8) != 0 ||
      BigEndian(png + 8) != 13 || std::memcmp(png + 12, "IHDR", 4) != 0) return false;
  const auto w = BigEndian(png + 16), h = BigEndian(png + 20);
  if (!w || !h || w > NOVA_FX_MAX_EDGE || h > NOVA_FX_MAX_EDGE || w * h > NOVA_FX_MAX_PIXELS ||
      png[24] != 8 || (png[25] != 2 && png[25] != 6) || png[26] || png[27] || png[28]) return false;
  const int rows = (int(fx.ends.size()) + fx.columns - 1) / fx.columns;
  if (w % fx.columns || h % rows) return false;
  fx.tile_w = int(w) / fx.columns;
  fx.tile_h = int(h) / rows;
  info.png_width = int(w);
  info.png_height = int(h);
  bool pixels = false;
  for (size_t i = 33; i <= size - 12;) {
    const auto n = BigEndian(png + i);
    if (n > size - i - 12) return false;
    const View type(reinterpret_cast<const char*>(png + i + 4), 4);
    i += n + 12;
    if (type == "IEND") return pixels && !n && i == size;
    if (type == "IDAT") pixels |= n != 0;
    else if (n > 32 || (type != "sRGB" && type != "gAMA" && type != "cHRM" && type != "pHYs"))
      return false;
  }
  return false;
}

// Query the clock, never advance by counting paints. Late paints skip frames.
int Tile(const NovaFx& fx, const NovaFxScene& scene, uint32_t& next) {
  int first = 0, last = int(fx.ends.size());
  uint64_t time = scene.elapsed_ms;
  if (fx.idle_from) {
    time = std::min(scene.quiet_ms, scene.elapsed_ms);
    if (time >= uint64_t(fx.idle_ms)) {
      first = fx.idle_from;
      time -= fx.idle_ms;
    } else {
      last = fx.idle_from;
      next = uint32_t(fx.idle_ms - time);
    }
  }
  const uint32_t start = first ? fx.ends[first - 1] : 0;
  const uint32_t duration = fx.ends[last - 1] - start;
  if (last == first + 1 || (fx.plays && time / duration >= uint64_t(fx.plays))) return last - 1;
  const auto local = start + uint32_t(time % duration);
  const auto tile = int(std::upper_bound(fx.ends.begin() + first, fx.ends.begin() + last, local) - fx.ends.begin());
  if (!fx.plays || tile != last - 1 || time / duration + 1 < uint64_t(fx.plays)) {
    const auto delay = fx.ends[tile] - local;
    next = next ? std::min(next, delay) : delay;
  }
  return tile;
}
}  // namespace

NovaFx* nova_fx_open(const uint8_t* bytes, size_t size, NovaFxInfo* info) {
  if (!info) return nullptr;
  *info = {};
  if (!bytes || !size || size > NOVA_FX_MAX_BYTES) return nullptr;
  try {
    const View header(reinterpret_cast<const char*>(bytes), std::min<size_t>(size, 16384));
    const auto pos = header.find("\n\n");
    if (pos == View::npos) return nullptr;
    auto fx = std::make_unique<NovaFx>();
    NovaFxInfo result{};
    if (!Parse(header.substr(0, pos + 1), *fx) ||
        !Atlas(bytes + pos + 2, size - pos - 2, *fx, result)) return nullptr;
    result.anchor = fx->anchor;
    result.png_offset = int(pos + 2);
    result.frame_count = int(fx->ends.size());
    *info = result;
    return fx.release();
  } catch (...) {
    return nullptr;
  }
}

void nova_fx_free(NovaFx* fx) { delete fx; }

int nova_fx_sample(const NovaFx* fx, const NovaFxScene* scene, NovaFxFrame* out) {
  if (!out) return 0;
  *out = {};
  if (!fx || !scene) return 0;
  const auto& p = scene->panel;
  if (!std::isfinite(p.x) || !std::isfinite(p.y) || !(p.width > 0 && p.width <= 65536) ||
      !(p.height > 0 && p.height <= 65536)) return 0;
  const int tile = Tile(*fx, *scene, out->next_ms);
  out->src = {double(tile % fx->columns * fx->tile_w), double(tile / fx->columns * fx->tile_h),
              double(fx->tile_w), double(fx->tile_h)};
  out->dst = p;
  if (fx->cover >= 0) {
    // Crop *within this tile* so a changing candidate count cannot distort
    // circles or characters. Both hosts use the same integer source pixels.
    auto& src = out->src;
    const double scale = std::max(p.width / src.width, p.height / src.height);
    const double w = std::max(1., std::round(p.width / scale));
    const double h = std::max(1., std::round(p.height / scale));
    src.x += std::round((src.width - w) * fx->cover / 100.);
    src.y += std::round((src.height - h) / 2);
    src.width = w;
    src.height = h;
  }
  if (fx->anchor == NOVA_FX_RIGHT || fx->anchor == NOVA_FX_LEFT) {
    const double scale = std::min(double(fx->width) / fx->tile_w, p.height / fx->tile_h);
    const double w = fx->tile_w * scale, h = fx->tile_h * scale;
    out->dst = {fx->anchor == NOVA_FX_RIGHT ? p.x + p.width : p.x - w,
                p.y + (p.height - h) / 2, w, h};
  }
  return 1;
}
