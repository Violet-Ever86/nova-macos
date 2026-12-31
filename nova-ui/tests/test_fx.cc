#include "../include/nova_fx.h"

#include <cassert>
#include <cstdio>
#include <memory>
#include <string>

namespace {
using Handle = std::unique_ptr<NovaFx, decltype(&nova_fx_free)>;

// Structural fixture only. The platform tests exercise actual PNG decoders.
std::string Atlas(int w = 60, int h = 40) {
  unsigned char data[] = {137,80,78,71,13,10,26,10,0,0,0,13,'I','H','D','R',
                          0,0,0,0,0,0,0,0,8,6,0,0,0,0,0,0,0,
                          0,0,0,1,'I','D','A','T',1,0,0,0,0,
                          0,0,0,0,'I','E','N','D',0,0,0,0};
  data[18] = static_cast<unsigned char>(w >> 8);
  data[19] = static_cast<unsigned char>(w);
  data[22] = static_cast<unsigned char>(h >> 8);
  data[23] = static_cast<unsigned char>(h);
  return std::string(reinterpret_cast<const char*>(data), sizeof(data));
}
Handle Open(const std::string& s) {
  NovaFxInfo info{};
  auto fx = nova_fx_open(reinterpret_cast<const uint8_t*>(s.data()), s.size(), &info);
  if (fx) assert(info.png_offset > 0 && info.frame_count > 0 && info.png_width > 0);
  else assert(!info.png_offset && !info.frame_count);
  return Handle(fx, nova_fx_free);
}

const std::string base = "NOVAFX 1\nanchor=right\nwidth=48\ncolumns=2\ndurations=40,60,90,110\n";
void Playback() {
  auto once = Open(base + "plays=1\n\n" + Atlas());
  assert(once);
  NovaFxScene s{};
  s.panel = {4, 5, 100, 24};
  NovaFxFrame f{};
  assert(nova_fx_sample(once.get(), &s, &f) && f.next_ms == 40);
  assert(f.dst.x == 104 && f.dst.y == 5 && f.dst.width == 36 && f.dst.height == 24);
  s.elapsed_ms = 40;
  assert(nova_fx_sample(once.get(), &s, &f) && f.next_ms == 60 && f.src.x == 30);
  s.elapsed_ms = 174;
  assert(nova_fx_sample(once.get(), &s, &f) && f.next_ms == 16 && f.src.y == 20);
  s.elapsed_ms = 190;
  assert(nova_fx_sample(once.get(), &s, &f) && !f.next_ms && f.src.x == 30 && f.src.y == 20);
  s.elapsed_ms = UINT64_MAX;
  assert(nova_fx_sample(once.get(), &s, &f) && !f.next_ms && f.src.x == 30 && f.src.y == 20);
  auto loop = Open(base + "\n" + Atlas());
  s.elapsed_ms = 300000000000ull + 39;
  assert(nova_fx_sample(loop.get(), &s, &f) && f.next_ms == 1 && !f.src.x && !f.src.y);
  s.panel.width = 0;
  assert(!nova_fx_sample(loop.get(), &s, &f) && !f.next_ms);
  auto idle = Open(base + "idle_ms=245\nidle_from=2\n\n" + Atlas());
  s.panel = {0, 0, 80, 90};
  s.elapsed_ms = 1000;
  s.quiet_ms = 240;
  assert(nova_fx_sample(idle.get(), &s, &f) && f.next_ms == 5 && f.src.x == 30 && !f.src.y);
  s.quiet_ms = 245;
  assert(nova_fx_sample(idle.get(), &s, &f) && f.next_ms == 90 && !f.src.x && f.src.y == 20);
  s.quiet_ms = 0;
  assert(nova_fx_sample(idle.get(), &s, &f) && f.next_ms == 40 && !f.src.x && !f.src.y);
  auto cropped = Open("NOVAFX 1\nanchor=background\ncover=100\ncolumns=2\ndurations=30,30\n\n" + Atlas());
  s.panel = {0, 0, 80, 160};
  s.elapsed_ms = 30;
  assert(nova_fx_sample(cropped.get(), &s, &f) && f.src.x == 40 && f.src.width == 20);
  s.panel.height = 40;
  assert(nova_fx_sample(cropped.get(), &s, &f) && f.src.y == 13 && f.src.height == 15);
  auto still = Open("NOVAFX 1\nanchor=background\ncolumns=1\ndurations=100\n\n" + Atlas());
  assert(nova_fx_sample(still.get(), &s, &f) && !f.next_ms && f.dst.width == 80);
}
void Focus() {
  auto glide = Open("NOVAFX 1\nanchor=glide\ncolumns=1\ndurations=80\ntravel_ms=300\n\n" + Atlas());
  auto stamp = Open("NOVAFX 1\nanchor=stamp\ncolumns=2\ndurations=55,60\nplays=1\n\n" + Atlas());
  auto fly = Open("NOVAFX 1\nanchor=flight\nwidth=30\ncolumns=1\ndurations=40\n\n" + Atlas());
  assert(glide && fly && stamp);
  NovaFxScene scene{{0, 0, 320, 110}, 10, 0};
  NovaFxFrame f{};
  NovaFxFocus state{};
  NovaUIRect a{5, 54, 45, 32}, b{102, 54, 64, 32};
  auto draw = [&](const Handle& fx, const NovaUIRect* box, uint64_t t, int reduced = 0) {
    scene.elapsed_ms = t;
    return nova_fx_focus_sample(fx.get(), &state, &scene, box, reduced, &f);
  };
  assert(!nova_fx_sample(glide.get(), &scene, &f));
  assert(draw(glide, &a, 10) && f.dst.x == 5 && !f.next_ms);
  assert(draw(glide, &b, 30) && f.dst.x == 5 && f.next_ms);
  assert(draw(glide, &b, 150) && f.dst.x > 5 && f.dst.x < 102 && f.dst.width > 64);
  const auto mid = f.dst;
  assert(draw(glide, &a, 150) && f.dst.x == mid.x && f.dst.width == mid.width);
  assert(draw(glide, &a, 450) && f.dst.x == 5 && !f.next_ms);
  assert(draw(glide, &b, 520, 1) && f.dst.x == b.x && !f.next_ms);
  assert(!draw(glide, nullptr, 532) && !state.active && !f.next_ms);
  // A new destination can arrive while the previous tail is still long.
  // Reversing direction must retain continuity without accumulating stretch.
  NovaUIRect far{244, 54, 64, 32};
  for (int i = 0; i < 60; ++i) {
    const uint64_t t = 600 + 34 * i;
    const auto* box = i % 2 ? &far : &a;
    assert(draw(glide, box, t));
    assert(f.dst.width <= 64 + 1.5 * box->height);
  }
  assert(draw(glide, &far, 3000) && !f.next_ms && f.dst.width == far.width);
  state = {};
  assert(draw(stamp, &a, 1200) && f.src.x == 0 && f.next_ms == 55);
  assert(draw(stamp, &a, 1255) && f.src.x == 30 && !f.next_ms);
  assert(draw(stamp, &b, 1290) && f.src.x == 0 && f.dst.x == b.x);
  assert(draw(stamp, &a, 1300, 1) && f.src.x == 30 && !f.next_ms);
  state = {};
  assert(draw(fly, &a, 1100));
  const double top = f.dst.y;
  assert(draw(fly, &b, 1150) && f.next_ms);
  assert(draw(fly, &b, 1370) && f.dst.y < top && f.dst.y >= 0);
  assert(draw(fly, &b, 1590) && f.dst.y == top && !f.next_ms);
  for (int i = 0; i < 60; ++i) {
    assert(draw(fly, i % 2 ? &far : &a, 1600 + 34 * i));
    assert(f.dst.y >= top - .42 * f.dst.height);
  }
  assert(draw(fly, &b, 3650) && draw(fly, &b, 4100) && f.dst.y == top && !f.next_ms);
  NovaUIRect wrapped{0, 1, 19, 25};
  assert(draw(fly, &wrapped, 4110) && f.dst.y == 0 && !f.next_ms);
  scene.panel.width = 4;
  scene.panel.height = 6;
  assert(draw(fly, &wrapped, 0) && f.dst.width <= 4 && f.dst.height <= 6);
  assert(!Open("NOVAFX 1\nanchor=flight\ncolumns=1\ndurations=50\n\n" + Atlas()));
  assert(!Open("NOVAFX 1\nanchor=stamp\ncolumns=1\ndurations=50\ntravel_ms=110\n\n" + Atlas()));
  assert(!Open("NOVAFX 1\nanchor=glide\ncolumns=2\ndurations=50,50\nidle_ms=500\nidle_from=1\n\n" + Atlas()));
}
void Malformed() {
  for (auto extra : {"width=22", "cover=10", "code=x", "plays=-1", "idle_ms=500", "idle_from=1",
                     "idle_from=4\nidle_ms=100", "idle_from=2\nidle_ms=100\nplays=2"}) {
    assert(!Open(base + extra + "\n\n" + Atlas()));
  }
  for (auto timing : {"", "0", "1,000", "42,", "12,,1", "1000000,3000000", "12x", "-1"}) {
    assert(!Open(std::string("NOVAFX 1\nanchor=left\nwidth=6\ncolumns=1\ndurations=") +
                 timing + "\n\n" + Atlas()));
  }
  assert(!Open(base + "\n" + Atlas(61, 40)));
  assert(!Open(base + "\n" + Atlas(4096, 4096)));
  assert(!Open(base + "\n" + Atlas(5000, 40)));
  assert(!Open(base + "\n" + Atlas() + "extra"));
  assert(!Open(base + "\n" + Atlas().replace(37, 4, "acTL")));
  auto data = base + "\n" + Atlas();
  for (size_t i = 0; i < data.size(); ++i) assert(!Open(data.substr(0, i)));
}
}  // namespace

int main() {
  Playback();
  Focus();
  Malformed();
  std::puts("nova-ui effects passed");
}
