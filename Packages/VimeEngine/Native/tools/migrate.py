"""Translate legacy user exports into one ordered, idempotent Vime import."""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import subprocess
import unicodedata

ZH, JA, KO = 1, 2, 21
LEARNED, REGISTERED, SHORTCUT = 2048, 4096, 8192


def records(kind, text, report):
    if kind == "learned":
        for line in text.splitlines():
            if not line.strip() or line.startswith("#"):
                continue
            columns = line.split("\t")
            if len(columns) < 2:
                raise ValueError("Missing pinyin")
            col0, col1 = columns[0].strip(), columns[1].strip()
            count_field = columns[2].strip() if len(columns) > 2 else ""
            if count_field.startswith("c="):
                count_field = count_field[2:].strip()
            weight = int(count_field) if count_field else 1
            if not weight:
                continue
            try:
                reading = pinyin_keys(col1)
                surface = col0
            except ValueError:
                reading = pinyin_keys(col0)
                surface = col1
            if not surface:
                raise ValueError("Missing surface")
            report["deletions" if weight < 0 else "learned"] += 1
            yield ZH, LEARNED, weight, reading.replace(" ", ""), reading, surface
        return

    data = json.loads(text)
    if kind == "ja_learned":
        version = data.get("version")
        if version not in (1, 2) or not isinstance(data.get("entries"), dict):
            raise ValueError("Unknown Japanese learning archive")
        best = {}
        conversions = 0
        allowed_scopes = ("conversion", "choice", "wordChoice") if version == 2 else ("conversion",)
        for item in data["entries"].values():
            if item.get("scope") not in allowed_scopes:
                continue
            conversions += 1
            raw_reading = item.get("reading" if version == 2 else "context")
            surface = item.get("surface")
            count = item.get("confirmations" if version == 2 else "count")
            if (not isinstance(raw_reading, str) or not isinstance(surface, str)
                    or type(count) is not int or count <= 0 or count > 1000):
                raise ValueError("Invalid Japanese learned conversion")
            kana = unicodedata.normalize("NFKC", raw_reading)
            key = "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in kana)
            if not key or not surface:
                raise ValueError("Empty Japanese learned conversion")
            pair = (key, surface)
            if pair not in best or count > best[pair]:
                best[pair] = count
        report["merged"] += conversions - len(best)
        for (key, surface), count in sorted(best.items()):
            report["learned"] += 1
            yield JA, LEARNED, count, key, key, surface
        return

    if data["version"] != 1:
        raise ValueError("Unknown archive version")
    if kind == "ko":
        best = {}
        for item in data["words"]:
            word = unicodedata.normalize("NFC", item["surface"])
            if type(item["count"]) is not int or item["count"] <= 0 or not re.fullmatch("[가-힣]+", word):
                raise ValueError("Invalid Korean word")
            if word not in best or item["count"] > best[word]["count"]:
                best[word] = item
        report["merged"] += len(data["words"]) - len(best)
        report["unmapped_context_hashes"] += len(data.get("bigrams", []))
        for word, item in sorted(best.items()):
            report["learned"] += 1
            yield KO, LEARNED, item["count"], word, item["jamo"], word
        return
    for item in data["entries"]:
        if kind == "zh":
            reading = pinyin_keys(item["pinyin"])
            syllables = reading.split()
            report["registered"] += 1
            yield ZH, REGISTERED, 1, "".join(syllables), reading, item["text"]
            if len(syllables) >= 2:
                report["aliases"] += 1
                yield ZH, REGISTERED, 1, "".join(s[0] for s in syllables), reading, item["text"]
        elif kind == "ja":
            mode = {"word": REGISTERED, "shortcut": SHORTCUT}[item["kind"]]
            kana = unicodedata.normalize("NFKC", item["reading"])
            key = "".join(chr(ord(c)-0x60) if "ァ" <= c <= "ヶ" else c for c in kana)
            report["registered" if mode == REGISTERED else "shortcuts"] += 1
            yield JA, mode, 1, key, key, item["surface"]
        else:
            raise ValueError("Unknown source format")


def pinyin_keys(pinyin):
    value = pinyin.lower().replace("ü", "v").replace("u:", "v")
    value = " ".join(value.replace("'", " ").replace("’", " ").split())
    if not re.fullmatch("[a-z]+( [a-z]+)*", value):
        raise ValueError("Invalid spelling")
    return value


def encode_events(sources):
    """Build deterministic VIME-EVENTS lines from (kind, text) pairs."""
    report = Counter()
    seen = Counter()
    lines = ["VIME-EVENTS\t1"]
    for kind, text in sources:
        if kind not in ("learned", "zh", "ja", "ja_learned", "ko"):
            raise ValueError("Unknown export type")
        for row in records(kind, text, report):
            for item in row[3:]:
                if not item or len(item.encode()) > 1024 or any(ord(c) < 32 or ord(c) == 127 for c in item):
                    raise ValueError("Invalid user field")
            # keys is capped at 128 Unicode scalars (matching personal.cpp max_input; up to 1024 UTF-8 bytes above).
            if len(row[3]) > 128 or not -2147483648 <= row[2] <= 1000000:
                raise ValueError("Input exceeds store limits")
            payload = "\t".join(map(str, row))
            seen[payload] += 1
            # Reserve the upper half of the ID space for imports. No user
            # string, filename or sequence number is logged.
            identity = f"v1\t{payload}\t{seen[payload]}".encode()
            event = int.from_bytes(hashlib.sha256(identity).digest()[:8], "big") | (1 << 63)
            lines.append(f"{event}\t{payload}")
    report["events"] = len(lines) - 1
    if report["events"] > 100000:
        raise ValueError("Too many events for a single transaction")
    return lines, report


def migrate(inputs, binary, output, dry_run=False):
    sources = []
    for kind, path in inputs:
        if kind not in ("learned", "zh", "ja", "ja_learned", "ko"):
            raise ValueError("Unknown export type")
        if path.resolve() == output.resolve():
            raise ValueError("Destination must differ from all inputs")
        sources.append((kind, path.read_text(encoding="utf-8-sig")))
    lines, report = encode_events(sources)
    if report["events"]:
        mode = "--preview" if dry_run else "--snapshot"
        result = subprocess.run([binary.resolve(), mode, output], input="\n".join(lines) + "\n",
                                encoding="utf-8", stdout=subprocess.PIPE, check=True)
        count = int(result.stdout)
        report["would_apply" if dry_run else "applied"] = count
        report["replayed"] = report["events"] - count
    return dict(report)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tool", type=Path, required=True)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--input", action="append", nargs=2, required=True,
                        metavar=("learned|zh|ja|ja_learned|ko", "PATH"))
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    try:
        result = migrate([(k, Path(p)) for k,p in args.input], args.tool, args.output, args.dry_run)
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError):
        parser.error("Import failed. Check archive type, version, fields, and store integrity.")
    print(json.dumps(result, sort_keys=True))


if __name__ == "__main__":
    main()
