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
  NovaFxTarget target = NOVA_FX_TARGET_DEFAULT;
  int columns = 0, width = 0, tile_w = 0, tile_h = 0;
  int plays = 0, idle_from = 0, idle_ms = 0, cover = -1, travel_ms = 0;
  int band_height = 84, viewport = 0;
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
  constexpr View keys[] = {"anchor", "columns", "durations", "width", "plays", "idle_from", "idle_ms", "cover", "travel_ms",
                           "band_height", "viewport", "target"};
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
        else if (value == "stamp") fx.anchor = NOVA_FX_STAMP;
        else if (value == "glide") fx.anchor = NOVA_FX_GLIDE;
        else if (value == "flight") fx.anchor = NOVA_FX_FLIGHT;
        else return false;
        break;
      case 1: if (!Number(value, 1, NOVA_FX_MAX_FRAMES, fx.columns)) return false; break;
      case 2: if (!Durations(value, fx.ends)) return false; break;
      case 3: if (!Number(value, 1, 256, fx.width)) return false; break;
      case 4: if (!Number(value, 0, 65536, fx.plays)) return false; break;
      case 5: if (!Number(value, 1, NOVA_FX_MAX_FRAMES, fx.idle_from)) return false; break;
      case 6: if (!Number(value, 100, 60000, fx.idle_ms)) return false; break;
      case 7: if (!Number(value, 0, 100, fx.cover)) return false; break;
      case 8: if (!Number(value, 80, 1200, fx.travel_ms)) return false; break;
      case 9: if (!Number(value, 1, 512, fx.band_height)) return false; break;
      case 10: if (!Number(value, 1, 1, fx.viewport)) return false; break;
      case 11:
        if (value == "main_row") fx.target = NOVA_FX_TARGET_MAIN_ROW;
        else if (value == "candidate_list") fx.target = NOVA_FX_TARGET_CANDIDATE_LIST;
        else if (value == "current") fx.target = NOVA_FX_TARGET_CURRENT;
        else return false;
        break;
    }
  }
  if ((seen & 7u) != 7u || fx.columns > int(fx.ends.size())) return false;
  if (fx.target == NOVA_FX_TARGET_CURRENT) {
    if (fx.anchor < NOVA_FX_STAMP) return false;
  } else if (fx.target != NOVA_FX_TARGET_DEFAULT && fx.anchor != NOVA_FX_BACKGROUND) return false;
  if (fx.cover >= 0 && fx.anchor != NOVA_FX_BACKGROUND) return false;
  if (fx.viewport && (fx.anchor != NOVA_FX_BACKGROUND || fx.cover >= 0)) return false;
  if ((seen & (1u << 9)) && fx.anchor >= NOVA_FX_STAMP) return false;
  const bool sized = fx.anchor == NOVA_FX_RIGHT || fx.anchor == NOVA_FX_LEFT || fx.anchor == NOVA_FX_FLIGHT;
  if (sized != (fx.width > 0)) return false;
  if (fx.anchor >= NOVA_FX_STAMP && fx.idle_from) return false;
  if (fx.anchor == NOVA_FX_GLIDE || fx.anchor == NOVA_FX_FLIGHT) {
    if (!fx.travel_ms) fx.travel_ms = fx.anchor == NOVA_FX_GLIDE ? 300 : 440;
  } else if (fx.travel_ms) return false;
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
bool Valid(const NovaUIRect& r) {
  return std::abs(r.x) <= 65536 && std::abs(r.y) <= 65536 && r.width > 0 && r.width <= 65536 &&
         r.height > 0 && r.height <= 65536;
}

NovaUIRect Source(const NovaFx& fx, const NovaFxScene& scene, uint32_t& next) {
  const int tile = Tile(fx, scene, next);
  return {double(tile % fx.columns * fx.tile_w), double(tile / fx.columns * fx.tile_h),
          double(fx.tile_w), double(fx.tile_h)};
}

bool Same(const NovaUIRect& a, const NovaUIRect& b) {
  return a.x == b.x && a.y == b.y && a.width == b.width && a.height == b.height;
}

NovaUIRect Fit(const NovaUIRect& p, NovaUIRect r) {
  r.width = std::min(r.width, p.width);
  r.height = std::min(r.height, p.height);
  r.x = std::clamp(r.x, p.x, p.x + (p.width - r.width));
  r.y = std::clamp(r.y, p.y, p.y + (p.height - r.height));
  return r;
}

NovaUIRect Destination(const NovaFx& fx, const NovaUIRect& p, const NovaUIRect& box) {
  if (fx.anchor != NOVA_FX_FLIGHT) return Fit(p, box);
  const double scale = std::min({double(fx.width) / fx.tile_w, 0.92 * box.height / fx.tile_h,
                                 p.width / fx.tile_w, p.height / fx.tile_h});
  const double w = fx.tile_w * scale, h = fx.tile_h * scale;
  return Fit(p, {box.x + box.width - w * .52, box.y - h * .50, w, h});
}

NovaUIRect Pose(const NovaFx& fx, const NovaFxFocus& state, const NovaFxScene& scene) {
  const auto& a = state.from;
  const auto& b = state.to;
  const auto age = scene.elapsed_ms - state.changed_ms;
  if (age >= uint64_t(fx.travel_ms) || Same(a, b)) return b;
  const double t = double(age) / fx.travel_ms;
  const double smooth = t * t * (3 - 2 * t);
  const auto blend = [](double u, double v, double f) { return u + (v - u) * f; };
  NovaUIRect r{blend(a.x, b.x, smooth), blend(a.y, b.y, smooth),
               blend(a.width, b.width, smooth), blend(a.height, b.height, smooth)};
  if (fx.anchor == NOVA_FX_FLIGHT) {
    const double lift = std::min(.42 * r.height, .18 * std::hypot(b.x - a.x, b.y - a.y));
    // A retarget may start near the top of the previous arc. Reuse the
    // remaining headroom so rapid reversals cannot climb up the panel.
    r.y = std::max(std::min(a.y, b.y - .42 * r.height), r.y - lift * 4 * t * (1 - t));
  } else if (std::abs(a.y - b.y) < .45 * b.height) {
    // Let the leading edge arrive first. Bound the tail on long jumps.
    const double fast = 1 - (1 - t) * (1 - t) * (1 - t);
    // The starting pose may itself be stretched by a previous transition.
    const double room = std::max(0., b.width + 1.5 * b.height - r.width);
    const double lead = std::min({std::abs(b.x - a.x) * (fast - smooth), b.height * 1.5, room});
    if (b.x < a.x) r.x -= lead;
    r.width += lead;
  }
  return Fit(scene.panel, r);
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

NovaFxTarget nova_fx_target(const NovaFx* fx) { return fx ? fx->target : NOVA_FX_TARGET_DEFAULT; }

int nova_fx_sample_layout(const NovaFx* fx, const NovaFxScene* scene, int upward, NovaFxFrame* out) {
  if (!out) return 0;
  *out = {};
  if (!fx || fx->anchor >= NOVA_FX_STAMP || !scene || !Valid(scene->panel)) return 0;
  const auto& p = scene->panel;
  auto& src = out->src;
  auto& dst = out->dst;
  src = Source(*fx, *scene, out->next_ms);
  const double band = fx->band_height;
  dst = p;
  if (fx->viewport) {
    // The same central band meets the caret from either side. Reveal water
    // below it or sky above it, without mirroring or rescaling the scene.
    const double edge = std::max(0., std::floor((src.height - band) / 2.));
    src.width = dst.width = std::min(p.width, src.width);
    const double visible = std::min(p.height, src.height - edge);
    src.y += upward ? src.height - edge - visible : edge;
    dst.y += upward ? p.height - visible : 0.;
    src.height = dst.height = visible;
    return 1;
  }
  if (fx->anchor == NOVA_FX_BACKGROUND) {
    // The backing card, not the animation, covers the expanded area.
    // Only horizontal extension is allowed. With cover, lock scale to the
    // design height and stop at the image edge rather than zooming in.
    dst.height = std::min(band, p.height);
    dst.y += upward ? p.height - dst.height : 0.;
    const double scale = band / src.height;
    if (fx->cover >= 0) {
      const double w = std::min(src.width, p.width / scale);
      src.x += (src.width - w) * fx->cover / 100.;
      src.width = w;
      dst.width = std::min(p.width, w * scale);
    }
    const double h = std::min(src.height, dst.height / scale);
    src.y += upward ? src.height - h : 0.;
    src.height = h;
    return 1;
  }
  const double scale = std::min(double(fx->width) / src.width, band / src.height);
  const double w = src.width * scale;
  const double full_h = src.height * scale;
  const double h = std::min(full_h, p.height);
  const double gap = std::min(p.height - h, (band - full_h) / 2.);
  dst = {fx->anchor == NOVA_FX_RIGHT ? p.x + p.width : p.x - w,
         p.y + (upward ? p.height - h - gap : gap), w, h};
  if (full_h > h) {
    src.y += upward ? (full_h - h) / scale : 0.;
    src.height = h / scale;
  }
  return 1;
}

int nova_fx_sample(const NovaFx* fx, const NovaFxScene* scene, NovaFxFrame* out) {
  if (fx && fx->viewport) return nova_fx_sample_layout(fx, scene, 0, out);
  if (!out) return 0;
  *out = {};
  if (!fx || fx->anchor >= NOVA_FX_STAMP || !scene || !Valid(scene->panel)) return 0;
  const auto& p = scene->panel;
  out->src = Source(*fx, *scene, out->next_ms);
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

int nova_fx_focus_sample(const NovaFx* fx, NovaFxFocus* state, const NovaFxScene* scene,
                         const NovaUIRect* focus, int reduced_motion, NovaFxFrame* out) {
  if (!state || !out) return 0;
  *out = {};
  if (!fx || fx->anchor < NOVA_FX_STAMP || !scene || !Valid(scene->panel) || !focus || !Valid(*focus)) {
    *state = {};
    return 0;
  }
  const auto now = scene->elapsed_ms;
  const auto target = Destination(*fx, scene->panel, *focus);
  if (!state->active || reduced_motion || now < state->last_ms) {
    *state = {target, target, now, now, 1};
  } else if (!Same(state->to, target)) {
    // Re-target from the current pose, not the last destination. A wrap
    // across columns and rows snaps instead of obscuring unrelated words.
    auto from = Fit(scene->panel, Pose(*fx, *state, *scene));
    if (!fx->travel_ms || (std::abs(target.y - from.y) > .65 * target.height &&
                            std::abs(target.x - from.x) > target.width))
      from = target;
    *state = {from, target, now, now, 1};
  }
  state->last_ms = now;
  auto local = *scene;
  local.elapsed_ms = reduced_motion ? (fx->plays ? UINT64_MAX : 0) : now - state->changed_ms;
  out->src = Source(*fx, local, out->next_ms);
  out->dst = Pose(*fx, *state, *scene);
  if (reduced_motion) out->next_ms = 0;
  else if (!Same(state->from, target) && local.elapsed_ms < uint64_t(fx->travel_ms))
    out->next_ms = out->next_ms ? std::min(out->next_ms, 34u) : 34;
  return 1;
}
