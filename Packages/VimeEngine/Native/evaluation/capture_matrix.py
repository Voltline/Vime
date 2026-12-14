"""Run the native matrix on macOS or on an explicit Android test target."""
import argparse
from pathlib import Path
import re
import subprocess
import json
from matrix import prepare, HERE


def capture(binary, pack, resources, out, serial, cases=HERE / "cases.json"):
    out.mkdir(parents=True, exist_ok=True)
    source = out / "matrix.tsv"
    source.write_text(prepare(json.loads(cases.read_text())), encoding="utf-8")
    files = {"replay": binary, "pack": pack, "cases": source}
    for language, model, tokenizer in (("zh", "ChineseV2", "ChineseTokenizerV1"), ("ja", "JapaneseV6", "JapaneseTokenizerV6")):
        files[language] = resources / f"Tiny{model}KVBatchV4FP32KVINT8.mlmodelc" / "model.vimeml"
        files[language + ".model"] = resources / f"Vime{tokenizer}.model"
    for path in files.values():
        if not path.is_file():
            raise FileNotFoundError(path)
    label = "droid" if serial else "host"
    adb = ["adb", "-s", serial] if serial else []
    base = None
    try:
        if serial:
            temp = subprocess.check_output(adb + ["shell", "mktemp", "-d", "/data/local/tmp/vime.XXXXXXXX"],
                                           text=True).strip()
            if not re.fullmatch(r"/data/local/tmp/vime\.[a-zA-Z0-9]{8}", temp):
                raise ValueError("Unexpected temporary directory")
            base = temp
            for name, path in files.items():
                subprocess.run(adb + ["push", path, f"{base}/{name}"], check=True)
            subprocess.run(adb + ["shell", "chmod", "700", f"{base}/replay"], check=True)
        def location(name):
            return f"{base}/{name}" if base else files[name].resolve()
        command = (adb + ["shell", "-T"] if serial else []) + [
            location("replay"), location("pack"), "--batch", location("cases")]
        for mode in ("base", "zh", "ja"):
            args = [] if mode == "base" else [mode, location(mode), location(mode + ".model")]
            with (out / f"{label}-{mode}.txt").open("wb") as stream:
                subprocess.run(command + args, stdout=stream, check=True, timeout=180)
    finally:
        if base:
            subprocess.run(adb + ["shell", "rm", "-f"] + [f"{base}/{name}" for name in files], check=True)
            subprocess.run(adb + ["shell", "rmdir", base], check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("binary", "pack", "resources", "out"):
        parser.add_argument(arg, type=Path)
    parser.add_argument("--android", metavar="SERIAL")
    parser.add_argument("--cases", type=Path, default=HERE / "cases.json")
    args = parser.parse_args()
    capture(args.binary, args.pack, args.resources, args.out, args.android, args.cases)
