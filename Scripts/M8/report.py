"""Counts only. Every group has the same 40 distinct targets."""
from collections import Counter
from pathlib import Path
import sys

groups = ['full', 'mixed', 'short', 'delete', 'swap']
columns = ['noSuggestion','multiple','lead','afterThird','unknownRule','eligible','unstable',
           'multiRime','uniqueMulti','offscreen','skip3','skipAll','hit','changed']
rows = {}
for line in Path(sys.argv[1]).read_text().splitlines():
    key, reason, *features = line.split()
    assert key not in rows and reason in columns[:7]
    row = Counter([reason])
    if reason != 'unstable':
        rime, unique, hidden, skip, allskip, hit, changes = map(int, features)
        row.update(dict(multiRime=int(reason == 'multiple' and rime),uniqueMulti=unique,
                        offscreen=hidden,skip3=skip,skipAll=allskip,hit=hit,changed=int(changes>0)))
    rows[key] = row
assert set(rows)=={f'{kind}-{i}' for kind in groups for i in range(40)}
print('group',*columns)
for kind in groups+['all']:
    total = Counter()
    for key, row in rows.items():
        if kind == 'all' or key.startswith(kind+'-'):
            total.update(row)
    print(kind, *(total[k] for k in columns))
