// c++ -std=c++17 tests/test_stage.cc -o build/test_stage
#include "../include/nova_stage.h"

#include <cassert>
#include <iostream>

int main() {
  using nova_stage::Parse;
  nova_stage::Spec spec;
  const std::string intro = "NOVASTAGE 1\nheight 107\n";
  const std::string pulse = "pulse 8 -1 30 650";
  assert(Parse(intro +
      "image 1 3 -512 512 1 512\n"
      "blink 16 2 0 0 1 1 60000 60000\n"
      "gather 8 1 0 4 300 42 128 50 1024\n"
      "pulse -512 512 128 50\n"
      "wave 512 0 0 1 256\n"
      "emit 0 512 50 20 1 32 1\n"
      "sparkle 0 0 -2 512 1023\n"
      "ripple 0 0 0 1 1\n"
      "meter -2 0 512 1 1 0", spec));
  assert(spec.height == 107 && spec.ops.size() == 9);
  assert(nova_stage::UsesLayer(spec.ops[1]) && !nova_stage::UsesLayer(spec.ops[3]));
  assert(nova_stage::LayerName(spec.ops[1].args[0]) == "layer-16.png");
  assert(spec.ops.back().args[0] == -2 && spec.ops[0].args[2] == -512);
  assert(Parse("NOVASTAGE 1\r\nheight 512\r\nmeter 0 0 1 1 128 1\r\n", spec));
  assert(spec.ops[0].args.size() == 6);
  assert(Parse(intro + "meter -512 512 1 512 128 1 0\nmeter 512 -512 512 1 1 0 1\nmeter 0 0 68 7 16 1 1", spec));
  assert(spec.ops[0].args[6] == 0 && spec.ops[1].args[6] == 1 && spec.ops[2].args[6] == 1);
  assert(Parse(intro + "wave 84 86 51 7 32\nwave 84 86 51 7 32 8 11 2\r\n"
      "wave 0 0 -512 1 1 1 4 1\nwave 512 512 512 128 256 128 32 128", spec));
  assert(spec.ops[0].args.size() == 5 && spec.ops[1].args.size() == 8 &&
         spec.ops[1].args[5] == 8 && spec.ops[1].args[6] == 11 && spec.ops[1].args[7] == 2);
  assert(Parse(intro + "sparkle 0 0 0 1 1024\nripple 0 0 0 1 1024\npulse 61 45 25 510\n"
      "halo -512 512 1 50 1 2\nhalo 512 -512 128 60000 99 100\nhalo 61 45 25 1400 32 92", spec));
  assert(spec.ops.size() == 6 && spec.ops[2].args.size() == 4 && !nova_stage::UsesLayer(spec.ops[5]));
  assert(spec.ops[5].args.size() == 6 && spec.ops[5].args[4] == 32 && spec.ops[5].args[5] == 92);
  assert(Parse("NOVASTAGE 1\nheight 1\nemit 0 0 0 0 0 1 1\n", spec));
  const std::string wake = "wake -512 512 10 1 100 1 0 16777215";
  assert(Parse(intro + wake, spec));
  assert(!nova_stage::UsesLayer(spec.ops[0]) && spec.ops[0].args[7] == 0xffffff);
  assert(Parse(intro + "sparkle 0 0 0 1 1024\nripple 0 0 0 1 928\n"
      "wake 512 -512 300 64 3000 96 16777215 0\r\n", spec));
  assert(!Parse(intro + wake + "\n" + wake, spec));
  assert(!Parse(intro + wake + "\nripple 0 0 0 1 1024\nsparkle 0 0 0 1 1024", spec));
  assert(!Parse(intro + "sparkle 0 0 0 1 1024\nripple 0 0 0 1 1024\n" + wake, spec));
  assert(spec.height == 0 && spec.ops.empty());
  assert(!Parse(intro + pulse + "\nunknown 1", spec));
  assert(spec.height == 0 && spec.ops.empty());
  assert(!Parse("", spec));
  assert(!Parse("\xef\xbb\xbf" + intro + pulse, spec));
  assert(!Parse("NOVASTAGE 2\nheight 2\n" + pulse, spec));
  assert(!Parse("NOVASTAGE 1\nheight 513\n" + pulse, spec));
  assert(!Parse("NOVASTAGE 1\nheight 0\n" + pulse, spec));
  assert(!Parse("NOVASTAGE 1\n" + pulse, spec));
  assert(!Parse(intro + pulse + '\0', spec));
  assert(!Parse(intro + pulse + "\r", spec));
  assert(!Parse(intro + pulse + "\n\n", spec));
  for (const char* invalid : {
      "", "\npulse 0 0 1 50", "pulse 0 0 1 50 #", "pulse\t0 0 1 50",
      "pulse 0 0 1.0 50", "pulse 0 0 1 2147483648", "pulse -2147483649 0 1 50",
      "pulse 513 0 1 50", "pulse 0 0 0 50", "pulse 0 0 1 49", "pulse 0 0 1 50 1",
      "halo 61 45 25 1400 32", "halo 61 45 25 1400 32 92 0",
      "halo -513 45 25 1400 32 92", "halo 61 513 25 1400 32 92",
      "halo 61 45 0 1400 32 92", "halo 61 45 129 1400 32 92",
      "halo 61 45 25 49 32 92", "halo 61 45 25 60001 32 92",
      "halo 61 45 25 1400 0 92", "halo 61 45 25 1400 32 101",
      "halo 61 45 25 1400 32 32", "halo 61 45 25 1400 92 32",
      "image 0 0 0 0 1 1", "image 17 0 0 0 1 1", "image 1 4 0 0 1 1",
      "image 1 0 0 0 0 1", "image 1 0 0 0 1", "image 1 0 0 0 1 513",
      "blink 1 3 0 0 1 1 100 50", "blink 1 1 0 0 1 1 100 101",
      "gather 1 1 0 0 1 1 0 50 2", "gather 1 1 0 0 1 1 1 50 1025",
      "gather 1 1 0 0 1 1 1 60001 1", "gather 1 3 0 0 1 1 1 50 1",
      "wave 0 -1 0 1 1", "wave 0 0 0 129 1", "wave 0 0 0 1 257",
      "wave 84 86 51 7 32 8", "wave 84 86 51 7 32 8 11", "wave 84 86 51 7 32 8 11 2 1",
      "wave 84 86 51 7 32 0 11 2", "wave 84 86 51 7 32 129 11 2",
      "wave 84 86 51 7 32 8 3 2", "wave 84 86 51 7 32 8 33 2",
      "wave 84 86 51 7 32 8 11 0", "wave 84 86 51 7 32 8 11 129",
      "wave -1 86 51 7 32 8 11 2", "wave 84 86 51 0 32 8 11 2", "wave 84 86 51 7 257 8 11 2",
      "wake -513 0 100 8 500 6 0 0", "wake 0 513 100 8 500 6 0 0",
      "wake 0 0 9 8 500 6 0 0", "wake 0 0 301 8 500 6 0 0",
      "wake 0 0 100 0 500 6 0 0", "wake 0 0 100 65 500 6 0 0",
      "wake 0 0 100 8 99 6 0 0", "wake 0 0 100 8 3001 6 0 0",
      "wake 0 0 100 8 500 0 0 0", "wake 0 0 100 8 500 97 0 0",
      "wake 0 0 100 8 500 6 -1 0", "wake 0 0 100 8 500 6 16777216 0",
      "wake 0 0 100 8 500 6 0 -1", "wake 0 0 100 8 500 6 0 16777216",
      "wake 0 0 100 8 500 6 0", "wake 0 0 100 8 500 6 0 0 0", "wake 0 0 100 8 500 6 0 #abcdef",
      "emit 0 0 0 3 1 2 50", "emit 0 0 0 0 2 1 1", "emit 0 0 0 0 1 33 1",
      "emit 0 0 0 21 0 32 1", "emit 0 0 0 1 1 4 1\nemit 0 0 0 1 1 4 1",
      "sparkle 0 0 0 1 0", "ripple 0 0 0 1 1025", "meter 0 0 1 1 129 1",
      "meter 0 0 68 7 16", "meter 0 0 68 7 16 1 -1", "meter 0 0 68 7 16 1 2",
      "meter 0 0 68 7 16 1 0 1", "meter 0 0 68 7 16 2 1", "meter 0 513 68 7 16 1 1",
      "meter 0 0 1 1 10 2", "ripple 0 0 1 4 1024\nsparkle 1 1 1 4 1024\ngather 1 0 1 1 1 1 1 50 1"}) {
    assert(!Parse(intro + invalid, spec));
  }
  std::string full = intro;
  for (int i = 0; i < 32; ++i) full += pulse + "\n";
  assert(Parse(full, spec) && !Parse(full + pulse, spec));
  std::string padded = intro + pulse;
  padded.insert(intro.size() + 6, nova_stage::kMaxBytes - padded.size(), ' ');
  assert(Parse(padded, spec) && !Parse(padded + "\n", spec));
  std::cout << "PASS NOVASTAGE syntax, bounds and budgets\n";
}
