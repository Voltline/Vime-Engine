"""Paired, order-balanced runs. Each row of the experiment is a fresh process."""
import os
import random
import subprocess
import sys
from pathlib import Path

root, resources = map(Path, sys.argv[1:3])
rng = random.Random(20261220)
runs = [(mode, i) for mode in ('micro', 'off', 'on') for i in range(16)]
rng.shuffle(runs)
runs.extend(('paced', i) for i in range(4))
if sys.argv[3:] == ['menus']:
    runs = [('menus', i) for i in range(16)]
elif sys.argv[3:] == ['confirm']:
    runs = [('micro', i) for i in range(16, 40)] + [('on', i) for i in range(16, 24)]
    rng.shuffle(runs)
for mode, i in runs:
    for name in (['base','change'] if i % 4 in (0,3) else ['change','base']):
        args = [root/name/('Flow' if mode == 'micro' else 'Latency')]
        args += [resources/'RimeData.bundle'] if mode == 'micro' else [resources, mode, str(i)]
        if mode == 'menus':
            args = [root/name/'MenuFlow',resources/'RimeData.bundle',Path(__file__).resolve().parents[1]/'M7/cases.txt']
        stem = root/f'{mode}-{i}-{name}'
        with stem.with_suffix('.log').open('x') as log, stem.with_suffix('.err').open('x') as err:
            subprocess.run(['/usr/bin/time','-l',*args], env=dict(os.environ, VIME_RESOURCES=str(resources)),
                           stdout=log,stderr=err,check=True,timeout=120)
    print(mode, i, flush=True)
