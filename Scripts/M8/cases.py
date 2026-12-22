"""Same targets in five input forms. No user text or phone data."""
from pathlib import Path
import sys

for i, line in enumerate(Path(sys.argv[1]).read_text().splitlines()):
    word, *units = line.split()
    full = ''.join(units)
    j = len(full) // 2
    while full[j] == full[j+1]:
        j += 1
    for kind, keys in [
        ('full', full),
        ('mixed', ''.join(s if n % 2 == 0 else s[0] for n, s in enumerate(units))),
        ('short', ''.join(s[0] for s in units)),
        ('delete', full[:j] + full[j+1:]),
        ('swap', full[:j] + full[j:j+2][::-1] + full[j+2:])
    ]:
        print(f'{kind}-{i}', keys, word)
