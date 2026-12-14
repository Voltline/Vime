"""Compare runtime schemes with separately compiled two-key indexes."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from language_pack import FINALS, checked, double_pinyin, mandarin


def build(compiler, directory, entries, scheme):
    path = directory / (scheme + ".tsv")
    samples = set()
    with path.open("w", encoding="utf8") as output:
        for index, (text, reading, weight) in enumerate(entries):
            pairs = [double_pinyin(part, scheme) for part in reading]
            if not all(pairs):
                continue
            print("shuangpin", " ".join(reading), text, weight, " ".join(pairs), sep="\t", file=output)
            if len(reading) == 1 or index % 211 == 0 or len(reading) >= 7:
                samples.add("".join(pairs))
    packed = path.with_suffix(".vdict")
    subprocess.run([compiler, path, packed], check=True, stdout=subprocess.DEVNULL)
    return packed, sorted(samples)


def capture(replay, dictionary, directory, samples, scheme):
    path = directory / "queries.tsv"
    with path.open("w", encoding="utf8") as f:
        for keys in samples:
            print("shuangpin", ":scheme=" + scheme, ":options=1024", *keys, sep="\t", file=f)
    out = subprocess.check_output([replay, dictionary, "--batch", path], text=True, encoding="utf8")
    cases = out.split("@case ")[1:]
    if len(cases) != len(samples):
        raise ValueError("incomplete replay")
    return [case.split(":options=1024\t", 1)[1] for case in cases]


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("build", type=Path)
    p.add_argument("cache", type=Path)
    p.add_argument("dictionary", type=Path)
    args = p.parse_args()
    entries = list(mandarin(lambda name: checked(args.cache, name, False)))
    for scheme in sorted(FINALS):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            fixed, samples = build(args.build / "vime-dictc", root, entries, scheme)
            replay = args.build / "vime-replay"
            baseline = capture(replay, fixed, root, samples, "")
            runtime = capture(replay, args.dictionary, root, samples, scheme)
            for keys, before, after in zip(samples, baseline, runtime):
                if before != after:
                    raise ValueError(f"{scheme} {keys} diverged\n{before[-500:]}\n{after[-500:]}")
            print(scheme, len(samples), "queries,", sum(map(len, samples)), "matching steps", flush=True)


if __name__ == "__main__":
    main()
