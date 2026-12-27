#!/usr/bin/env python3
"""check_prints.py [MOD_ROOT] - FLOW prints nothing while the Debug HUD setting
is off. Every print( in scripts/Flow must be Log.print / Log.printf, or sit
behind a debug test (Log.on(), Settings.debugMode(), or the backend's
data.debug) on the same line or in the `if` just above it."""
import os, re, sys
root = sys.argv[1] if len(sys.argv) > 1 else '.'
GATES = ('Log.on()', 'Settings.debugMode()', 'data.debug')
bad, total = [], 0
for d, _, files in os.walk(os.path.join(root, 'scripts', 'Flow')):
    for f in files:
        if not f.endswith('.lua'):
            continue
        p = os.path.join(d, f)
        rel = os.path.relpath(p, root)
        if rel.replace('\\', '/') == 'scripts/Flow/core/log.lua':
            continue
        lines = open(p, encoding='utf-8').read().split('\n')
        for i, line in enumerate(lines):
            code = line.split('--', 1)[0]
            if not re.search(r'(?<![\w.])print\s*\(', code):
                continue
            total += 1
            if any(g in code for g in GATES):
                continue
            above = [l.split('--', 1)[0] for l in lines[max(0, i - 3):i]]
            if any(re.search(r'\bif\b', a) and any(g in a for g in GATES) for a in above):
                continue
            bad.append('%s:%d: %s' % (rel, i + 1, line.strip()))
for b in bad:
    print('  UNGATED  ' + b)
if bad:
    print('FAIL  %d ungated print(s) of %d' % (len(bad), total))
    sys.exit(1)
print('OK    %d direct print(s), all behind a debug test (the rest go through Log)' % total)
