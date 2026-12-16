"""Exercise the Swift word-correction gate with controlled dictionary paths."""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

replay, compiler, fixture = sys.argv[1:]
cases = []
# Give a competing correction a much cheaper dictionary cost than the
# deliberate mixed abbreviation. It can be offered without taking the lead.
entries = {"zh\tdian ying piao\t电影票\t1500", "initials\tdian ying piao\t电影票\t1500\td y p",
           "zh\tdian ping\t点评\t1",
           "zh\tshou ji ke\t手机壳\t8000", "initials\tshou ji ke\t手机壳\t8000\ts j k",
           "zh\tshou ji\t手机\t1"}
for line in Path(fixture).read_text(encoding="utf8").splitlines():
    typed, literal, spelling, word, enabled = line.split("\t")
    for syllable, text in zip(typed.split(), literal.split()):
        entries.add(f"zh\t{syllable}\t{text}\t100")
    entries.add(f"zh\t{spelling}\t{word}\t20")
    cases.append((typed.replace(" ", ""), literal.replace(" ", ""), word, enabled == "1"))

cases.append(("dianyp", "电影票", "点评", True))
# "shoujk" can also be a slip for "shouji". Frequency alone cannot decide.
cases.append(("shoujk", "手机壳", "手机", True))

with tempfile.TemporaryDirectory() as folder:
    source, pack = Path(folder) / "words.tsv", Path(folder) / "words.vdict"
    source.write_text("\n".join(sorted(entries)) + "\n", encoding="utf8")
    subprocess.run([compiler, source, pack], check=True)
    for keys, literal, word, enabled in cases:
        def run(*extra):
            return subprocess.check_output([replay, pack, "zh", ":options=16391", *keys, *extra],
                                           encoding="utf8").split("\tcommit=")[-1]

        final = run()
        rows = re.findall(r"^  \[\d+\] (.+) / .+  keys=(\d+)", final, re.M)
        assert rows[0] == (literal, str(len(keys))), keys
        assert ((word, str(len(keys))) in rows) == enabled, keys
        if enabled:
            assert run(":choose=" + word).startswith(word + "\tpreedit=\n"), keys
