"""Build the local Wubi scorer's counts from Nova's bundled lexicon."""
from collections import Counter
from pathlib import Path

root = Path(__file__).resolve().parent
words = {}
pairs = Counter()
source = root.parents[1] / "nova-schema" / "nova_lexicon.txt"
with source.open(encoding="utf-8") as rows:
    for row in rows:
        if row.startswith("#"):
            continue
        word, count = row.rstrip("\n").split("\t")[:2]
        count = int(count)
        if len(word) == 1 or count >= 2:
            words[word] = count
        for i in range(len(word) - 1):
            pairs[word[i:i+2]] += count

with (root / "jidian_context.tsv").open("w", encoding="utf-8") as output:
    for kind, counts in (("w", words), ("b", pairs)):
        for word, count in counts.items():
            output.write(f"{kind}\t{word}\t{count}\n")
