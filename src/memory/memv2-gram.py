# -*- coding: utf-8 -*-
"""memv2-gram.py —— 给"记忆依据闸"用的 3-gram 覆盖表

原理：她在回答里编细节时，会冒出记忆库里从来没出现过的词（比如"歪脖子鱼"）。
把记忆库所有 3-gram 建一张表，再算她这句话的 3-gram 有多少能在表里找到；
覆盖率低 = 这句话的内容在她的记忆里没依据 = 极可能在编。

用法：
  python memv2-gram.py build     # 建表（约 10 秒，写 state/memv2.grams.txt）
  python memv2-gram.py check "记得，镇上碰见条歪脖子鱼"   # 输出 JSON
"""
import io
import os
import re
import sys
import json

ROOT = os.path.dirname(os.path.abspath(__file__))
STATE = os.path.join(ROOT, 'state')
INDEX_ROOT = os.environ.get('MEMV2_INDEX_ROOT') or os.path.join(STATE, 'memv2-index')
META = os.path.join(STATE, 'memv2.meta.jsonl.legacy')   # 2026-12-04 Q2：legacy 已改名，只读回退用
GRAMS = os.path.join(STATE, 'memv2.grams.txt')


def resolve_meta():
    """2026-12-04：索引改为「代际目录 + 指针」，建表要读当前生效的那一份。"""
    cur = os.path.join(INDEX_ROOT, 'CURRENT')
    try:
        if os.path.exists(cur):
            with io.open(cur, 'r', encoding='utf-8') as f:
                gen = f.read().strip()
            if gen:
                cand = os.path.join(INDEX_ROOT, gen, 'memv2.meta.jsonl')
                if os.path.exists(cand):
                    return cand
    except Exception:
        pass
    return META

CJK = re.compile(r'[\u4e00-\u9fa5]')


def content(s):
    return ''.join(CJK.findall(s or ''))


def tri(s):
    s = content(s)
    return set(s[i:i + 3] for i in range(max(0, len(s) - 2)))


def build():
    meta = resolve_meta()
    if not os.path.exists(meta):
        print('先跑 memv2.py index')
        return
    g = set()
    n = 0
    with io.open(meta, 'r', encoding='utf-8') as f:
        for line in f:
            n += 1
            try:
                r = json.loads(line)
            except Exception:
                continue
            g |= tri(r.get('text') or '')
    with io.open(GRAMS, 'w', encoding='utf-8') as f:
        f.write('\n'.join(sorted(g)))
    print('texts=%d grams=%d file=%.1fMB' % (n, len(g), os.path.getsize(GRAMS) / 1048576.0))


def check(claim):
    if not os.path.exists(GRAMS):
        print(json.dumps({'cover': 1.0, 'n': 0, 'note': 'no grams'}, ensure_ascii=False))
        return
    with io.open(GRAMS, 'r', encoding='utf-8') as f:
        known = set(f.read().split('\n'))
    q = tri(claim)
    if not q:
        print(json.dumps({'cover': 1.0, 'n': 0}, ensure_ascii=False))
        return
    hit = sum(1 for x in q if x in known)
    print(json.dumps({'cover': round(hit / float(len(q)), 3), 'n': len(q)}, ensure_ascii=False))


if __name__ == '__main__':
    a = sys.argv[1:]
    if not a:
        print(__doc__)
    elif a[0] == 'build':
        build()
    elif a[0] == 'check':
        check(' '.join(a[1:]))
    else:
        print('未知命令')
