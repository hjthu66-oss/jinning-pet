# -*- coding: utf-8 -*-
"""memv2.py —— 本地向量记忆检索（bge-small-zh @ 127.0.0.1:8088，512 维，免费、离线）

为什么要它：原来的 memory-vec.py 用智谱 embedding-3 远程接口，单次查询 ~16 秒，
没法接进每轮回复。这个版本复用同一份 meta（state/memory-vectors.meta.jsonl），
但自己用本地小模型重建向量，查询 0.3~0.6 秒。

用法：
  python memv2.py index            # 全量重建（约 1~3 分钟）
  python memv2.py index --limit 500  # 只建前 500 条（试跑）
  python memv2.py search "歪脖子鱼" -k 6 [--ndjson]
  python memv2.py status
"""
import io
import os
import sys
import json
import time
import urllib.request

import re
import numpy as np

ROOT = os.path.dirname(os.path.abspath(__file__))
STATE = os.path.join(ROOT, 'state')
META_IN = os.path.join(STATE, 'memory-vectors.meta.jsonl')
META = os.path.join(STATE, 'memv2.meta.jsonl')      # legacy 名（只读回退用；写入请走 memv2_build.py）
VEC = os.path.join(STATE, 'memv2.f32')
USAGE = os.path.join(STATE, 'memv2-usage.log')

# 2026-12-04 WB-R2 Q1：索引改为「代际目录 + 指针」。以下解析函数供 status/search 使用；
# index 一律转交 memv2_build.py（不再有直接写 legacy 的分支）。
INDEX_ROOT = os.environ.get('MEMV2_INDEX_ROOT') or os.path.join(STATE, 'memv2-index')
LEGACY_META = META + '.legacy'      # 2026-12-04 Q2：legacy 改名只读留档
LEGACY_VEC = VEC + '.legacy'


def resolve_index():
    """返回 (meta_path, vec_path, gen)。优先 CURRENT 指向的代；缺失/不完整回落 legacy 并 WARN。"""
    cur = os.path.join(INDEX_ROOT, 'CURRENT')
    try:
        if os.path.exists(cur):
            with io.open(cur, 'r', encoding='utf-8') as f:
                gen = f.read().strip()
            if gen:
                d = os.path.join(INDEX_ROOT, gen)
                m = os.path.join(d, 'memv2.meta.jsonl')
                v = os.path.join(d, 'memv2.f32')
                if os.path.exists(m) and os.path.exists(v):
                    return m, v, gen
                log('WARN 指针代不完整（%s），回落 legacy' % gen)
    except Exception as e:
        log('WARN 读索引指针失败（%s），回落 legacy' % e)
    log('WARN legacy fallback: %s' % LEGACY_META)
    return LEGACY_META, LEGACY_VEC, 'legacy'

EMBED_URL = 'http://127.0.0.1:8088/v1/embeddings'
MODEL = 'bge-small-zh'
DIM = 512
BATCH = 24

JUNK_RE = re.compile(r'^(在吗|在不在|嗯+[。.!！]?|哦+[。.]?|哈+[。]?|好的?[。.]?|行吧?[。.]?|你在说什么|你说什么|对+|是+|行+|ok+|OK+|……?)$')
def too_short(text):
    t = (text or '').strip()
    if len(t) < 6:
        return True
    if JUNK_RE.match(t):
        return True
    return False

NOISE_RE = re.compile(r'(记不记得|还记得|上次跟你说|我跟你说过|记不记|有没有说过)')
STOP = set('我们 你们 他们 这个 那个 什么 怎么 就是 不是 可以 没有 一个 现在 今天 明天 昨天 之前 时候 事情 感觉 觉得 真的 有点 还是 然后 但是 所以 因为 如果 已经 知道 记得 说过 一下 这样 那样 那事 这事 那个'.split())


def log(msg):
    print('[memv2] ' + str(msg), flush=True)


def embed(texts):
    body = json.dumps({'model': MODEL, 'input': texts}, ensure_ascii=False).encode('utf-8')
    req = urllib.request.Request(EMBED_URL, data=body, method='POST')
    req.add_header('Content-Type', 'application/json')
    with urllib.request.urlopen(req, timeout=120) as r:
        d = json.loads(r.read().decode('utf-8'))
    data = sorted(d['data'], key=lambda x: x.get('index', 0))
    out = [x['embedding'] for x in data]
    if out and len(out[0]) != DIM:
        raise RuntimeError('维度不对: %d' % len(out[0]))
    return out


def load_meta():
    rows = []
    bad = 0          # 2026-12-04 WB-R1：坏行/被滤行的计数，静默丢行要能在日志里看见
    filtered = 0
    if not os.path.exists(META_IN):
        return rows
    with io.open(META_IN, 'r', encoding='utf-8') as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                _o = json.loads(line)
            except Exception:
                bad += 1
                continue
            if too_short(str(_o.get('text', ''))):
                filtered += 1
                continue
            line = json.dumps(_o, ensure_ascii=False)
            try:
                r = json.loads(line)
            except Exception:
                bad += 1
                continue
            t = (r.get('text') or '').strip()
            if len(t) < 4:
                filtered += 1
                continue
            # 内部指令/提示词不是她的记忆，别进检索库
            if t.startswith('【内部】') or t.startswith('（内部）'):
                filtered += 1
                continue
            rows.append(r)
    if bad or filtered:
        log('load_meta: 可入库 %d 条；解析失败 %d 条；规则过滤 %d 条' % (len(rows), bad, filtered))
    return rows


def clean(t, cap=220):
    t = ' '.join((t or '').split())
    return t[:cap]


def tidy(t):
    t = (t or '').replace('|||', ' ')
    for mk in ('【图图】', '【内部】', '（补收）', '【补收】'):
        t = t.replace(mk, '')
    return ' '.join(t.split())


def do_index(limit=None):
    # 2026-12-04 WB-R2 Q1：完全转发，不再保留任何直接写 legacy 的分支。
    log('已转交 memv2_build.py（本命令不再直接写 state\\memv2.*）')
    import subprocess
    cmd = [sys.executable, os.path.join(ROOT, 'memv2_build.py')]
    if limit:
        cmd += ['--limit', str(limit)]
    raise SystemExit(subprocess.call(cmd))


def do_status():
    m, v, gen = resolve_index()
    if not (os.path.exists(v) and os.path.exists(m)):
        print('还没建索引')
        return
    n = os.path.getsize(v) // (DIM * 4)
    with io.open(m, 'r', encoding='utf-8') as f:
        rows = sum(1 for _ in f)
    print('gen=%s  vectors=%d  meta=%d  %s=%.1fMB' % (gen, n, rows, v, os.path.getsize(v) / 1048576.0))
    if gen == 'legacy':
        print('WARN 正在使用 legacy（无可用指针代）')


def do_search(q, k=6, ndjson=False):
    m, vpath, gen = resolve_index()
    if not (os.path.exists(vpath) and os.path.exists(m)):
        print('（还没有索引，先跑 index）')
        return
    with io.open(m, 'r', encoding='utf-8') as f:
        rows = [json.loads(l) for l in f if l.strip()]
    V = np.fromfile(vpath, dtype=np.float32)
    n = V.size // DIM
    V = V[:n * DIM].reshape(n, DIM)
    n = min(n, len(rows))
    V = V[:n]
    rows = rows[:n]
    qv = np.asarray(embed([q])[0], dtype=np.float32)
    norms = np.linalg.norm(V, axis=1) * (np.linalg.norm(qv) or 1.0) + 1e-9
    sims = (V @ qv) / norms

    qs = ''.join(ch for ch in q if ch not in ' ，。！？、；：""''（）()[]【】.,!?;:')
    grams = set()
    for i in range(len(qs) - 1):
        g = qs[i:i + 2]
        if g not in STOP:
            grams.add(g)
    if grams:
        lex = np.zeros(n, dtype=np.float32)
        for j, r in enumerate(rows):
            tx = r.get('text') or ''
            hit = 0
            for g in grams:
                if g in tx:
                    hit += 1
            lex[j] = hit / float(len(grams))
        final = sims * 0.82 + lex * 0.38
    else:
        final = sims

    # 时间加权：越新越容易被想起（半衰期约 45 天）
    now_ms = time.time() * 1000.0
    boost = np.ones(n, dtype=np.float32)
    for j, r in enumerate(rows):
        try:
            ts = float(r.get('ts') or 0)
        except Exception:
            ts = 0
        if ts > 1e12:
            age_d = max(0.0, (now_ms - ts) / 86400000.0)
            boost[j] = 1.0 + 0.18 * (2.718 ** (-age_d / 45.0))
    final = final * boost
    # 去掉"你记不记得…"这类自问句：她要想起的是事实，不是自己问过的话
    for j, r in enumerate(rows):
        if NOISE_RE.search(r.get('text') or ''):
            final[j] *= 0.45
        if (r.get('role') or '') == 'assistant':
            final[j] *= 1.06

    def near_dup(a, b):
        ga = set(a[i:i + 2] for i in range(max(0, len(a) - 1)))
        gb = set(b[i:i + 2] for i in range(max(0, len(b) - 1)))
        if not ga or not gb:
            return False
        return len(ga & gb) / float(len(ga | gb)) >= 0.75

    idx = np.argsort(-final)[:int(k) * 4]
    out = []
    picked = []
    for i in idx:
        if len(out) >= int(k):
            break
        tx = tidy(clean(rows[int(i)].get('text'), 300))
        if any(near_dup(tx, pv) for pv in picked):
            continue
        picked.append(tx)

        r = rows[int(i)]
        out.append({'score': round(float(final[int(i)]), 3), 'sim': round(float(sims[int(i)]), 3),
                    'src': r.get('src'), 'role': r.get('role'), 'ts': r.get('ts'),
                    'chat': r.get('chat'), 'who': r.get('who') or '', 'text': tidy(clean(r.get('text'), 300))})
    try:
        with io.open(USAGE, 'a', encoding='utf-8') as f:
            f.write('%s|%s|%d|%.3f\n' % (time.strftime('%Y-%m-%d %H:%M:%S'), clean(q, 60), len(out),
                                         out[0]['score'] if out else 0))
    except Exception:
        pass
    if ndjson:
        for row in out:
            print(json.dumps(row, ensure_ascii=False))
    else:
        print(json.dumps(out, ensure_ascii=False, indent=1))


def main():
    a = sys.argv[1:]
    if not a:
        print(__doc__)
        return
    cmd = a[0]
    if cmd == 'index':
        limit = None
        if '--limit' in a:
            limit = a[a.index('--limit') + 1]
        do_index(limit)
    elif cmd == 'status':
        do_status()
    elif cmd == 'search':
        q = a[1] if len(a) > 1 else ''
        k = 6
        if '-k' in a:
            k = int(a[a.index('-k') + 1])
        do_search(q, k, '--ndjson' in a)
    else:
        print('未知命令: ' + cmd)


if __name__ == '__main__':
    main()
