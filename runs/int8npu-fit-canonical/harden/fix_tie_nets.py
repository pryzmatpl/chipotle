"""Reclassify the generated tie nets as signal nets before detailed routing.

OpenROAD's DEF writer marks the constant `one_`/`zero_` nets as POWER/GROUND
because they drive tie inputs. TritonRoute refuses to route POWER/GROUND nets.
The full-die reference has no PDN yet, so these are ordinary signal nets for
this flow; reclassify them explicitly and record the transform.
"""
import re
import sys

src, dst = sys.argv[1], sys.argv[2]
current = None
changed = 0
with open(src) as f, open(dst, 'w') as out:
    for line in f:
        m = re.match(r'^    - (\S+) ', line)
        if m:
            current = m.group(1)
        if current in ('one_', 'zero_') and '+ USE ' in line:
            new = re.sub(r'\+ USE (POWER|GROUND)', '+ USE SIGNAL', line)
            if new != line:
                changed += 1
            line = new
        out.write(line)
print(f'tie-net reclassification: {changed} line(s) -> {dst}')
