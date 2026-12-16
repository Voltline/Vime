"""Crash boundaries, interrupted retry, deletions and compatible legacy exports."""
from pathlib import Path
import json
import os
import subprocess
import sys
import tempfile
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from transition import prepare, rollback, load, verify_source, digest
from migrate import migrate


def interrupted(action, after):
    pid = os.fork()
    if pid == 0:
        rename = os.rename

        def stop(source, destination):
            if after:
                rename(source, destination)
            os._exit(44)

        with mock.patch("transition.os.rename", stop):
            action()
        os._exit(45)
    assert os.waitpid(pid, 0)[1] == 44 << 8


def reject(action):
    try:
        action()
    except (OSError, ValueError, subprocess.CalledProcessError):
        return
    raise AssertionError("Invalid transition accepted")


binary = Path(sys.argv[1])
with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    published = root / "new"
    exported = root / "export"
    identifier = "b8882d7e-93da-48d0-b58d-0e79f73b8122"
    inputs = []
    for kind, data in [
        ("zh", dict(version=1, entries=[dict(id=identifier, text="微脉", pinyin="wei mai")])),
        ("ja", dict(version=1, entries=[dict(id=identifier, reading="カナ", surface="仮名", kind="shortcut")])),
        ("ko", dict(version=1, resetID=identifier,
                    words=[dict(surface="한글", jamo="ㅎㅏㄴㄱㅡㄹ", count=2, updatedAt=50)],
                    bigrams=[dict(prevHash=2, next="한글", count=2, updatedAt=50)])),
        ("learned", "行\txing\t8\n行\thang\t4\n旧\tjiu\t8\n"),
        ("learned", "旧\tjiu\t-1\n")
    ]:
        source = root / str(len(inputs))
        source.write_text(data if isinstance(data, str) else json.dumps(data), encoding="utf-8")
        inputs.append((kind, source))
    before = [file.read_bytes() for _, file in inputs]
    upgrade = lambda: prepare(inputs, binary, published)
    interrupted(upgrade, False)
    assert not published.exists()
    interrupted(upgrade, True)
    assert verify_source(published)["report"]["events"] == 8
    assert upgrade() == {"already_published": 1}
    store = published / "native.vusr"
    initial = store.read_bytes()
    unchanged = root / "unchanged"
    report = rollback(published, binary, unchanged)
    assert report["learned"] == 2 and report["collapsed_aliases"] == 1
    assert load(unchanged / "ko.json") == load(inputs[2][1])
    assert load(unchanged / "ja.json") == load(inputs[1][1])
    assert load(unchanged / "zh.json") == load(inputs[0][1])
    assert store.read_bytes() == initial

    updates = ("VIME-EVENTS\t1\n"
               "1\t1\t2048\t-1\thang\thang\t行\n"
               "2\t1\t2048\t-1\txing\txing\t行\n"
               "3\t1\t2048\t1\txing\txing\t行\n"
               "4\t1\t2048\t2\txin\txin\t新\n"
               "5\t21\t2048\t-1\t한글\tㅎㅏㄴㄱㅡㄹ\t한글\n"
               "6\t24\t2048\t1\thel\thello\thello\n")
    subprocess.run([binary, store], input=updates, encoding="utf-8", check=True, stdout=subprocess.PIPE)
    latest = store.read_bytes()
    assert upgrade() == {"already_published": 1} and latest == store.read_bytes()
    interrupted(lambda: rollback(published, binary, exported), False)
    assert not exported.exists()
    report = rollback(published, binary, exported)
    assert report["deleted"] == 3 and report["updated"] == 2 and report["native_only"] == 1
    assert report["unmapped_context_hashes"] == 1
    assert load(exported / "ko.json")["bigrams"] == []
    assert load(exported / "ko.json")["words"] == []
    assert load(exported / "ko.json")["resetID"] == identifier
    for file, checksum in load(exported / "ready.json")["files"].items():
        assert digest((exported / file).read_bytes()) == checksum
    entries = (exported / "learned.tsv").read_text().splitlines()
    assert sorted(entries) == sorted(["行\txing\t1", "新\txin\t2"])
    replayed = root / "replayed.vusr"
    source = [(kind, path) for kind, path in inputs if kind == "learned"]
    source += [("learned", path) for path in sorted(exported.glob("pending-*.tsv"))]
    migrate(source, binary, replayed)
    assert "\thang\t" not in replayed.read_text() and "旧" not in replayed.read_text()
    assert "1\t2048\t1\t" in replayed.read_text() and "新" in replayed.read_text()
    assert latest == store.read_bytes() and before == [file.read_bytes() for _, file in inputs]
    reject(lambda: rollback(published, binary, exported))
    store.write_bytes(latest[:20])
    reject(lambda: rollback(published, binary, root / "bad"))
    assert not (root / "bad").exists()
    store.write_bytes(latest)
    (published / "original" / "1").write_text("{}")
    reject(upgrade)
    reject(lambda: rollback(published, binary, root / "bad"))

    # A1-10: Japanese learned entries export cleanly to ja_learned.json on rollback.
    ja_root = root / "ja_pub"
    ja_exp = root / "ja_exp"
    ja_learned_src = root / "ja_src.json"
    ja_learned_src.write_text(json.dumps(dict(
        version=2,
        entries=dict(a=dict(scope="conversion", reading="ニホン", surface="日本", confirmations=3)),
    )))
    ja_report = prepare([("ja_learned", ja_learned_src)], binary, ja_root)
    assert ja_report["events"] == 1
    subprocess.run(
        [binary, ja_root / "native.vusr"],
        input="VIME-EVENTS\t1\n9\t2\t2048\t2\tとうきょう\tとうきょう\t東京\n",
        encoding="utf-8",
        check=True,
        stdout=subprocess.PIPE,
    )
    rb_report = rollback(ja_root, binary, ja_exp)
    assert rb_report["learned_ja"] == 2 and rb_report.get("native_only", 0) == 0
    ja_back = load(ja_exp / "ja_learned.json")
    assert ja_back["version"] == 2 and len(ja_back["entries"]) == 2
