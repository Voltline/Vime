"""Standalone migration round trip, including abort before the transaction."""
from pathlib import Path
import json
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from migrate import migrate

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    store = root / "user.vusr"
    binary = Path(sys.argv[1])
    def source(name, value):
        path = root / name
        path.write_text(value if isinstance(value, str) else json.dumps(value))
        return path

    files = [
        ("zh", source("phrases.json", dict(version=1, entries=[
            dict(pinyin="wei mai", text="微脉")]))),
        ("learned", source("history.txt", "# pinyin\n行\thang\t3\n行\txing\t2\n")),
        ("learned", source("pending.txt", "行\thang\t-1\n")),
        ("ja", source("entries.json", dict(version=1, entries=[
            dict(reading="カナ", surface="仮名", kind="word"),
            dict(reading="かな", surface="カナです", kind="shortcut")]))),
        ("ko", source("personal.json", dict(version=1, words=[
            dict(surface="한글", jamo="ㅎㅏㄴㄱㅡㄹ", count=2),
            dict(surface="한글", jamo="ㅎㅏㄴㄱㅡㄹ", count=3)], bigrams=[dict(prevHash=20)])))
    ]
    report = migrate(files, binary, store, True)
    assert not store.exists() and report["events"] == 8 and report["would_apply"] == 8
    assert not Path(str(store) + ".lock").exists()
    assert report["unmapped_context_hashes"] == 1 and report["merged"] == 1
    assert report["registered"] == 2 and report["shortcuts"] == 1
    assert migrate(files, binary, store)["applied"] == 8
    prior = store.read_text()
    assert "\thang\t" not in prior and "\txing\txing\t行\n" in prior
    assert "\twm\twei mai\t微脉\n" in prior and "\tweimai\twei mai\t微脉\n" in prior
    assert "\tかな\tかな\t仮名\n" in prior and "\tかな\tかな\tカナです\n" in prior
    assert "21\t2048\t3\t" in prior and "한글" in prior
    assert migrate(files, binary, store)["replayed"] == 8 and store.read_text() == prior
    corrupt = source("corrupt.json", dict(version=5))
    try:
        migrate([("learned", source("new.txt", "新\txin\t5\n")), ("ja", corrupt)], binary, store)
    except ValueError:
        pass
    else:
        raise AssertionError("unknown archive accepted")
    assert store.read_text() == prior and not list(root.glob("*.tmp.*"))

    # The same entry in an export and several pending files is a series of
    # absolute counts, including a delete and later, lower re-registration.
    snapshot = [
        ("learned", source("base.tsv", "行\txing\t8\n绿茶\tlu: cha\t4\n")),
        ("learned", source("pending-1.tsv", "行\txing\t3\n绿茶\tlü’cha\t7\n")),
        ("learned", source("pending-2.tsv", "行\txing\t11\n绿茶\tlv cha\t7\n")),
    ]
    preview = migrate(snapshot, binary, store, True)
    assert preview["would_apply"] == 6 and store.read_text() == prior
    assert migrate(snapshot, binary, store)["applied"] == 6
    merged = store.read_text()
    assert "1\t2048\t11\t" in merged and "1\t2048\t7\t" in merged
    assert merged.count("\tlvcha\tlv cha\t绿茶\n") == 1
    assert migrate(snapshot, binary, store, True)["would_apply"] == 0
    pending = ("learned", source("pending-3.tsv", "行\txing\t-1\n行\txing\t1\n绿茶\tlv cha\t-1\n"))
    assert migrate(snapshot + [pending], binary, store)["applied"] == 3
    deleted = store.read_text()
    assert "1\t2048\t1\t" in deleted and "绿茶" not in deleted
    assert migrate(snapshot, binary, store)["replayed"] == 6
    assert store.read_text() == deleted
    # Long Japanese readings up to 64 kana (192 UTF-8 bytes) fit the 128-scalar cap.
    ja_long = [
        ("ja", source("long_ja.json", dict(version=1, entries=[
            dict(reading="あ" * 50, surface="長語50", kind="word"),
            dict(reading="か" * 64, surface="短縮64", kind="shortcut")])))
    ]
    long_store = root / "long_ja.vusr"
    assert migrate(ja_long, binary, long_store)["applied"] == 2
    long_text = long_store.read_text()
    assert ("あ" * 50) in long_text and "長語50" in long_text
    assert ("か" * 64) in long_text and "短縮64" in long_text

    # Japanese CandidatePreferenceMemory v2 (deduplicates contexts, skips non-conversion scopes)
    # and v1 legacy archives.
    ja_mem_v2 = source("ja_mem_v2.json", dict(
        version=2,
        entries=dict(
            e1=dict(scope="conversion", reading="ニホン", context="", surface="日本", evidence=2.0, confirmations=2, selectedAt=100.0),
            e2=dict(scope="conversion", reading="ニホン", context="ctx", surface="日本", evidence=5.0, confirmations=5, selectedAt=200.0),
            e3=dict(scope="choice", reading="トウキョウ", context="", surface="東京", evidence=3.0, confirmations=3, selectedAt=150.0),
            e3b=dict(scope="wordChoice", reading="オオサカ", context="", surface="大阪", evidence=2.0, confirmations=2, selectedAt=160.0),
            e4=dict(scope="nextWord", reading="", context="ctx", surface="行く", evidence=4.0, confirmations=4, selectedAt=150.0),
            e5=dict(scope="style", reading="カタカナ", context="", surface="カタカナ", evidence=1.0, confirmations=1, selectedAt=150.0),
        ),
    ))
    ja_mem_store = root / "ja_mem.vusr"
    ja_report = migrate([("ja_learned", ja_mem_v2)], binary, ja_mem_store)
    assert ja_report["events"] == 3 and ja_report["applied"] == 3 and ja_report["merged"] == 1
    ja_text = ja_mem_store.read_text()
    assert "2\t2048\t5\t" in ja_text and "\tにほん\tにほん\t日本\n" in ja_text
    assert "2\t2048\t3\t" in ja_text and "\tとうきょう\tとうきょう\t東京\n" in ja_text
    assert "2\t2048\t2\t" in ja_text and "\tおおさか\tおおさか\t大阪\n" in ja_text
    assert "行く" not in ja_text
    assert migrate([("ja_learned", ja_mem_v2)], binary, ja_mem_store)["replayed"] == 3

    compat_tsv = source("compat.tsv", "ni hao\t你好\tc=6\n旧\tjiu\tc=0\n")
    compat_store = root / "compat.vusr"
    compat_report = migrate([("learned", compat_tsv)], binary, compat_store)
    assert compat_report["events"] == 1 and compat_report["applied"] == 1
    compat_text = compat_store.read_text()
    assert "1\t2048\t6\t" in compat_text and "\tnihao\tni hao\t你好\n" in compat_text

    ja_mem_v1 = source("ja_mem_v1.json", dict(
        version=1,
        entries=dict(
            a=dict(scope="conversion", context="キョウト", surface="京都", count=4, selectedAt=50.0),
            b=dict(scope="style", context="x", surface="y", count=2, selectedAt=50.0),
        ),
    ))
    assert migrate([("ja_learned", ja_mem_v1)], binary, ja_mem_store)["applied"] == 1
    assert "2\t2048\t4\t" in ja_mem_store.read_text() and "\tきょうと\tきょうと\t京都\n" in ja_mem_store.read_text()

    # The direct ABI/CLI still accepts deltas, independently of snapshot merges.
    subprocess.run([binary, store], input="VIME-EVENTS\t1\n19\t1\t2048\t2\txing\txing\t行\n",
                   encoding="utf-8", check=True, stdout=subprocess.PIPE)
    assert "1\t2048\t3\t19\txing\txing\t行\n" in store.read_text()
    broken = source("broken.vusr", "truncated")
    try:
        migrate(snapshot, binary, broken, True)
    except subprocess.CalledProcessError:
        pass
    else:
        raise AssertionError("preview missed corrupt destination")
    assert broken.read_text() == "truncated" and not Path(str(broken) + ".lock").exists()
