"""Replay ChinesePreeditCaretTests one key at a time through the public CLI."""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

replay = sys.argv[1]


def run(pack, lang, *actions):
    result = subprocess.run([replay, pack, lang, *actions], text=True, capture_output=True)
    assert result.returncode == 0, (actions, result.stderr, result.stdout[-500:])
    states = []
    for line in result.stdout.splitlines():
        if "\tcommit=" in line:
            action, commit, display = line.split("\t")
            states.append(dict(action=action, commit=commit[7:], text=display[8:], choices=[]))
        elif line.startswith("  caret="):
            states[-1]["caret"] = int(line[8:])
        elif line.startswith("  raw="):
            states[-1]["raw"] = line[6:]
        elif line.startswith("  ["):
            match = re.search(r"] (.*?) / .*  keys=(\d+)", line)
            states[-1]["choices"].append((match[1], int(match[2])))
    assert [s["action"] for s in states] == list(actions)
    for i, state in enumerate(states):
        if state["action"].startswith(":caret="):
            assert state["text"] == states[i - 1]["text"]
    return states


def state(s, text, caret=None, commit=""):
    end = len(text.encode("utf-16-le")) // 2
    assert (s["text"], s["caret"], s["commit"]) == (text, end if caret is None else caret, commit), s


def check(pack):
    original = "nihaoshijie"
    steps = run(pack, "zh", *original, ":caret=5", ":back", "i", ":choose=你还", ":choose=世界")
    for i, s in enumerate(steps[:len(original)]):
        state(s, original[:i+1])
    state(steps[-5], original, 5)
    state(steps[-4], "nihashijie", 4)
    state(steps[-3], "nihaishijie", 5)
    assert ("你还", 5) in steps[-3]["choices"]
    assert all(n <= 5 for _, n in steps[-3]["choices"])
    state(steps[-2], "你还shijie")
    state(steps[-1], "", commit="你还世界")

    end = run(pack, "zh", *"nihao", ":caret=5", "a")
    state(end[-2], "nihao")
    assert end[-2]["choices"] == end[-3]["choices"]
    state(end[-1], "nihaoa")

    flypy = run(pack, "shuangpin", ":options=1024", *"nihcuiji", ":caret=5", ":back", ":back",
                ":raw", "h", "d", ":raw", ":choose=你还", ":raw")
    state(flypy[-10], "ni hao shi ji")
    state(flypy[-9], "ni hao shi ji", 6)
    state(flypy[-8], "ni h shi ji", 4)
    state(flypy[-7], "ni shi ji", 2)
    assert flypy[-6]["raw"] == "niuiji"
    state(flypy[-5], "ni h shi ji", 4)
    state(flypy[-4], "ni hai shi ji", 6)
    assert flypy[-3]["raw"] == flypy[-1]["raw"] == "nihduiji"
    state(flypy[-2], "你还shi ji")

    fixed = run(pack, "zh", ":options=16384", *original, ":choose=你好", ":caret=0", "a", ":raw")
    state(fixed[-4], "你好shijie")
    state(fixed[-3], "你好shijie", 2)
    state(fixed[-2], "你好ashijie", 3)
    assert fixed[-1]["raw"] == "nihaoashijie"

    for language, key in (("english", "a"), ("ja", "か"), ("romaji", "a"), ("korean", "ㄱ"), ("cheonjiin", "ㄱ")):
        result = subprocess.run([replay, pack, language, key, ":caret=0"], text=True, capture_output=True)
        assert result.returncode == 1 and "step 2 failed, status=7" in result.stderr, (language, result)
    print("5 caret scenarios passed")


if len(sys.argv) == 3:
    check(sys.argv[2])
else:
    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp) / "caret.tsv"
        pack = source.with_suffix(".vdict")
        source.write_text(Path(sys.argv[3]).read_text(encoding="utf-8") + "\n" + "".join(
            f"shuangpin\t{reading}\t{word}\t2\t{keys}\n"
            for reading, word, keys in [("ni", "你", "ni"), ("hao", "好", "hc"), ("hai", "还", "hd"),
                                        ("shi", "世", "ui"), ("ji", "纪", "ji")]), encoding="utf-8")
        subprocess.run([sys.argv[2], source, pack], check=True)
        check(pack)
