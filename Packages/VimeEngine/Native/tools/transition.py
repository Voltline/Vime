"""Publish an isolated migration and prepare a rollback without touching the live legacy store."""
import argparse
from collections import Counter
from contextlib import contextmanager
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import uuid

from migrate import ZH, JA, KO, LEARNED, REGISTERED, SHORTCUT, migrate, pinyin_keys, records


def digest(data):
    return hashlib.sha256(data).hexdigest()


def write_json(path, value):
    path.write_text(json.dumps(value, sort_keys=True, ensure_ascii=False) + "\n", encoding="utf-8")


def load(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def verify(tool, store):
    subprocess.run([tool.resolve(), "--verify", store], check=True)


def manifest(root):
    return {f.name: digest(f.read_bytes()) for f in sorted(root.iterdir()) if f.is_file()}


@contextmanager
def staging(destination):
    # All files, including the completion marker, become visible in one rename.
    # Never merge a rollback into a live directory or reuse a partial export.
    if destination.exists() or destination.is_symlink():
        raise FileExistsError("Destination exists")
    temp = Path(tempfile.mkdtemp(dir=destination.parent, prefix=".vime-transition-"))
    try:
        yield temp
        os.rename(temp, destination)
    except BaseException:
        if temp.exists():
            shutil.rmtree(temp)
        raise


def sources(root, kinds):
    for index, kind in enumerate(kinds):
        yield kind, root / "original" / str(index)


def verify_source(root):
    ready = load(root / "ready.json")
    if ready["version"] != 1 or ready["sources"] != manifest(root / "original"):
        raise ValueError("Snapshot modified")
    return ready


def prepare(inputs, tool, root):
    kinds = [kind for kind, _ in inputs]
    if any(kinds.count(kind) > 1 for kind in ("zh", "ja", "ko")):
        raise ValueError("Use one registered archive per language")
    if root.exists():
        ready = verify_source(root)
        if kinds != ready["kinds"] or any(
            digest(path.read_bytes()) != ready["sources"][str(i)] for i, (_, path) in enumerate(inputs)
        ):
            raise ValueError("Different migration already published")
        store = root / "native.vusr"
        if ready["report"]["events"] or store.exists():
            verify(tool, store)
        return {"already_published": 1}

    with staging(root) as temp:
        original = temp / "original"
        original.mkdir()
        for i, (_, path) in enumerate(inputs):
            shutil.copyfile(path, original / str(i))
        store = temp / "native.vusr"
        report = migrate(sources(temp, kinds), tool, store)
        if report["events"]:
            verify(tool, store)
        write_json(temp / "ready.json", dict(version=1, kinds=kinds, sources=manifest(original), report=report))
    return report


def current(store, tool, required):
    if not store.exists() and not required:
        return []
    # The caller holds the writer lock while validating and reading this version.
    verify(tool, store)
    lines = store.read_text(encoding="utf-8").split("\n")
    rows = []
    for line in lines[1:]:
        if line and not line.startswith("E\t"):
            lang, kind, count, _, keys, reading, text, *identifier = line.split("\t")
            rows.append((int(lang), int(kind), int(count), keys, reading, text,
                         str(uuid.UUID(identifier[0])) if identifier else None))
    return rows


def identity(item, *fields):
    if item and "id" in item:
        return str(uuid.UUID(item["id"]))
    return str(uuid.uuid5(uuid.NAMESPACE_OID, "\0".join(fields)))


def export_files(inputs, rows, out):
    ids, old_words, frequencies = {}, {}, {}
    old_ko = {}
    for kind, path in inputs:
        if kind == "learned":
            for _, _, n, _, reading, word in records(kind, path.read_text(encoding="utf-8-sig"), Counter()):
                key = word, reading
                frequencies[key] = max(n, frequencies.get(key, 0)) if n > 0 else 0
        elif kind == "ko":
            old_ko = load(path)
            old_words.update((item["surface"], item) for item in old_ko["words"])
        elif kind == "ja_learned":
            continue
        else:
            for entry in load(path)["entries"]:
                normalized = next(records(kind, json.dumps(dict(version=1, entries=[entry])), Counter()))
                ids[normalized[0], normalized[1], normalized[4], normalized[5]] = entry

    report = Counter()
    phrases, japanese, words, learned, ja_learned = {}, [], [], {}, {}
    for lang, kind, n, keys, reading, text, identifier in rows:
        prior = ids.get((lang, kind, reading, text))
        if lang == ZH and kind == REGISTERED:
            key = text, pinyin_keys(reading)
            if key in phrases:
                report["collapsed_aliases"] += 1
            phrases[key] = dict(id=identifier or identity(prior, "zh", *key), text=text, pinyin=key[1])
        elif lang == JA and kind in (REGISTERED, SHORTCUT):
            mode = "word" if kind == REGISTERED else "shortcut"
            original = prior["reading"] if prior else reading
            japanese.append(dict(id=identifier or identity(prior, "ja", mode, reading, text),
                                 reading=original, surface=text, kind=mode))
        elif lang == JA and kind == LEARNED and n > 0:
            jkey = reading, text
            ja_learned[jkey] = max(ja_learned.get(jkey, 0), min(1000, n))
        elif lang == ZH and kind == LEARNED and re.fullmatch("[a-z]+( [a-z]+)*", reading):
            key = text, reading
            learned[key] = max(learned.get(key, 0), n)
        elif lang == KO and kind == LEARNED and keys == text and re.fullmatch("[가-힣]+", text):
            words.append(dict(surface=text, jamo=reading, count=n,
                              updatedAt=old_words.get(text, {}).get("updatedAt", 0)))
        else:
            report["native_only"] += 1

    # A decreased frequency needs deletion first: the legacy importer merges by max.
    removed = {key for key, n in frequencies.items() if n > learned.get(key, 0) or not n}
    changed = {key for key, n in learned.items() if frequencies.get(key) != n}
    if max(len(words), len(japanese), len(phrases)) > 1024:
        raise ValueError("Legacy archive count exceeded")
    if set(old_words) - {item["surface"] for item in words}:
        # A removed word can be the hashed predecessor of any old bigram.
        report["unmapped_context_hashes"] += len(old_ko.get("bigrams", []))
        old_ko["bigrams"] = []
    old_ko.update(version=1, words=words)
    old_ko.setdefault("bigrams", [])
    write_json(out / "ko.json", old_ko)
    write_json(out / "ja.json", dict(version=1, entries=japanese))
    write_json(out / "zh.json", dict(version=1, entries=list(phrases.values())))
    if ja_learned:
        ja_entries = {
            f"conversion|{reading}|{surface}": dict(
                scope="conversion", reading=reading, surface=surface, confirmations=count
            )
            for (reading, surface), count in sorted(ja_learned.items())
        }
        write_json(out / "ja_learned.json", dict(version=2, entries=ja_entries))
        report["learned_ja"] = len(ja_learned)

    size_checked = ["zh.json", "ja.json"] + (["ja_learned.json"] if ja_learned else [])
    if any((out / name).stat().st_size > 1024 * 1024 for name in size_checked):
        raise ValueError("Legacy archive size exceeded")

    def tsv(name, keys, counts):
        with (out / name).open("w", encoding="utf-8") as stream:
            for word, reading in sorted(keys):
                stream.write(f"{word}\t{reading}\t{counts.get((word, reading), -1)}\n")

    tsv("learned.tsv", learned, learned)
    tsv("pending-00000.tsv", removed, {})
    tsv("pending-00001.tsv", changed, learned)
    report.update(registered_zh=len(phrases), registered_ja=len(japanese), korean=len(words),
                  learned=len(learned), deleted=len(removed), updated=len(changed))
    return dict(report)


def rollback(root, tool, output):
    ready = verify_source(root)
    store = root / "native.vusr"
    with (root / "native.vusr.lock").open("a+b") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        rows = current(store, tool, ready["report"]["events"])
        with staging(output) as temp:
            report = export_files(sources(root, ready["kinds"]), rows, temp)
            # Read the generated files back through the same importer before publishing.
            inputs = [(kind, temp / f"{kind}.json") for kind in ("zh", "ja", "ko")]
            if (temp / "ja_learned.json").exists():
                inputs.append(("ja_learned", temp / "ja_learned.json"))
            inputs.append(("learned", temp / "learned.tsv"))
            migrate(inputs, tool, temp / "preview.vusr", dry_run=True)
            write_json(temp / "ready.json", dict(version=1, files=manifest(temp), report=report))
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tool", required=True, type=Path)
    parser.add_argument("root", type=Path)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--input", action="append", nargs=2, metavar=("KIND", "FILE"))
    mode.add_argument("--rollback", type=Path)
    args = parser.parse_args()
    try:
        if args.rollback:
            result = rollback(args.root, args.tool, args.rollback)
        else:
            result = prepare([(kind, Path(path)) for kind, path in args.input], args.tool, args.root)
    except (OSError, KeyError, ValueError, TypeError, subprocess.CalledProcessError):
        parser.error("Transition failed. Check snapshot, personal store and destination.")
    print(json.dumps(result, sort_keys=True))


if __name__ == "__main__":
    main()
