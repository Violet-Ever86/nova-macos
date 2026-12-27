"""Exercise ordinary-memory isolation and prefix-tree exhaustion on synthetic input."""

import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent
parser = argparse.ArgumentParser()
parser.add_argument("--stress", action="store_true", help="also force repeated same-context cache growth")
args = parser.parse_args()


def replay(keys, root, seed=None):
    batch = "".join(f"{i}\t\tzrm\tzrm\t{key}\n" for i, key in enumerate(keys))
    trace = root / "trace.tsv"
    env = dict(os.environ, NOVA_PERSONAL_MEMORY="1", NOVA_PS_TRACE=str(trace))
    env.pop("NOVA_PS_SEED_MEMORY", None)
    if seed is not None:
        env["NOVA_PS_SEED_MEMORY"] = str(seed)
    r = subprocess.run(["bash", str(HERE / "replay.sh")], input=batch, text=True,
                       capture_output=True, env=env, check=True)
    out = []
    for index, line in enumerate(r.stdout.splitlines()):
        uid, top, commit, _, tree = line.split("\t")
        assert uid == str(index) and not commit and top
        out.append((top, tree))
    assert len(out) == len(keys)
    return out, trace.read_text().splitlines(), r.stderr


with tempfile.TemporaryDirectory() as t:
    root = Path(t)
    codes = "aaba aabo aabu aagv aahk aahs aaig aajx aake aalh aali aalz aama".split()
    before, traces, _ = replay(codes, root)
    # Bias every two-character alternative against the original winner.
    alts = {word for (top, _), trace in zip(before, traces, strict=True)
            for word in trace.split("\t")[5:] if word != top and len(word) == 2}
    assert len(alts) >= len(codes)
    seed = root / "seed.tsv"
    seed.write_text("".join(f"{word}\t1000\t{int(time.time() // 86400)}\n" for word in sorted(alts)))
    after, _, _ = replay(codes, root, seed)
    changed = [key for key, a, b in zip(codes, before, after, strict=True) if a != b]
    print("ordinary-memory: changed", len(changed), "of", len(codes), "seed entries", len(alts))
    assert not changed, changed

    if args.stress:
        # Distinct initial syllables and identical empty history keep growing the same tree.
        heads = "ba bo bi da di fa fo ga ge ha he ji ka ke la li ma mi na ni pa pi qi ru re sa si ta ti wa xi yi za zi".split()
        raw = [head + "nihkwojntmykquuhhl" for head in heads * 3]
        _, traces, log = replay(raw, root)
        match = re.search(r"ps_tree_retries=(\d+)", log)
        assert match and int(match[1]) > 0, "tree retry path not exercised"
        for key, row in zip(raw, traces, strict=True):
            _, codes, beam, pick, tail, *paths = row.split("\t")
            assert len(codes) == len(key) and beam and beam.split()[0] in paths, key
        print("prefix-tree: retries", match[1], "proposals preserved", len(raw))
