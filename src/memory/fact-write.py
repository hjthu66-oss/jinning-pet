# -*- coding: utf-8 -*-
"""事实写入闸门（2026-12-08 起接入事实库）

用法:
  python tools/fact-write.py "<事实>" --ref m12345 --quote "<图图原话>"
  python tools/fact-write.py "<转述>" --kind relay
规则:
  - kind=fact 必须带 --ref 与 --quote；写入 memory-facts.jsonl（status=usual），再派生卡片。
  - 核心（status=core）只由「图图本人确认」入口升，需 docs/事实卡-本人确认.log 有原话记录。
  - 不再直接追加 memory-facts.md（那是派生文件）。
"""
import sys, os, subprocess, argparse

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

ap = argparse.ArgumentParser()
ap.add_argument('text')
ap.add_argument('--ref', default='')
ap.add_argument('--quote', default='')
ap.add_argument('--kind', default='fact', choices=['fact', 'infer', 'relay'])
ap.add_argument('--entity', default='')
ap.add_argument('--topic', default='')
ap.add_argument('--status', default='')
ap.add_argument('--supersedes', default='')
a = ap.parse_args()

if a.kind == 'fact' and not (a.ref and a.quote):
    print('REJECT: 事实条目必须带 --ref 与 --quote（原话）。转述请用 --kind relay，推断用 --kind infer。')
    sys.exit(2)

text = a.text.strip()
if a.kind == 'fact' and a.ref:
    text = text + '  〔出处：' + a.ref + ' "' + a.quote[:60] + '"〕'

cmd = [sys.executable, os.path.join(HERE, 'fact-store.py'), 'add', '--text', text,
       '--prov', (a.ref or a.kind), '--status', (a.status or 'usual')]
if a.entity:
    cmd += ['--entity', a.entity]
if a.topic:
    cmd += ['--topic', a.topic]
if a.supersedes:
    cmd += ['--supersedes', a.supersedes]
r = subprocess.run(cmd, capture_output=True, text=True, encoding='utf-8')
print(r.stdout.strip() or r.stderr.strip())
sys.exit(r.returncode)
