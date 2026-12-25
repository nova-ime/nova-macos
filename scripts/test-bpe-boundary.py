#!/usr/bin/env python3
"""Compare BPE continuation accuracy with the first Han character already committed.

Usage: python3 scripts/test-bpe-boundary.py OLD.app NEW.app MODEL.gguf [...]
Both app paths must refer to isolated build products. The evaluator assigns
a temporary user directory per model and never commits the predictions.
"""
import argparse
import os
from pathlib import Path
import random
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def cases(path):
    pool = {}
    for line in path.read_text(encoding="utf-8").splitlines()[1:]:
        fields = line.split("\t")
        text, keys = fields[3:5]
        if (4 <= len(text) <= 9 and len(keys) == 2 * len(text)
                and keys.isascii() and keys.isalpha()
                and all("\u4e00" <= c <= "\u9fff" for c in text)):
            pool[text] = (fields[0], "qa", fields[2], text[1:], keys[2:], "-", text[0])
    return random.Random(52).sample(list(pool.values()), 64)


def compare(rows, before, after):
    expected = {r[0]: r[3] for r in rows}
    if before.keys() != expected.keys() or after.keys() != expected.keys():
        raise ValueError("missing or unexpected prediction IDs")
    fixed = [k for k, v in expected.items() if before[k] != v == after[k]]
    lost = [k for k, v in expected.items() if before[k] == v != after[k]]
    print(f"fixed={len(fixed)} regressions={len(lost)}")
    for k in lost:
        print(f"FAIL [{k}] expected {expected[k]}, got {after[k]}")
    return not lost


def predictions(path):
    lines = path.read_text(encoding="utf-8").splitlines()
    result = dict(line.split("\t", 1) for line in lines)
    if len(lines) != len(result):
        raise ValueError("duplicate predictions")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("models", nargs="+", type=Path)
    args = parser.parse_args()
    eval_dir = Path(os.environ.get("NOVA_EVAL_DIR", ROOT.parent / "nova-eval")).resolve()
    rows = cases(eval_dir / "data/external-dev1258.tsv")
    ok = True
    with tempfile.TemporaryDirectory(prefix="nova-boundary-") as tmp:
        data = Path(tmp) / "cases.tsv"
        data.write_text("id\tsplit\tdomain\tsentence\tzrm\tpinyin\tcontext\n"
                        + "".join("\t".join(r) + "\n" for r in rows), encoding="utf-8")
        for model in args.models:
            print(model.parent.name, flush=True)
            results = []
            for index, app in enumerate((args.baseline, args.candidate)):
                output = Path(tmp) / f"out-{index}.tsv"
                env = dict(os.environ, NOVA_EVAL_DATA=str(data), NOVA_APP=str(app.resolve()),
                           NOVA_EVAL_DIR=str(eval_dir), NOVA_EVAL_MAX=str(len(rows)))
                subprocess.run(["bash", str(ROOT / "scripts/eval-accuracy.sh"),
                                str(model.resolve()), "qa", str(output)], env=env, check=True)
                results.append(predictions(output))
            ok &= compare(rows, *results)
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
