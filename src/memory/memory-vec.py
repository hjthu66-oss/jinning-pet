# -*- coding: utf-8 -*-
"""
鱼图的语义记忆索引（本地向量检索，不依赖任何外部记忆服务）
- 数据源：archive-*.jsonl（原话）、permanent-facts.txt、memory-facts.jsonl、daily-core.md、knowledge-world.md（上网看到的知识）、state/edge-memory.json
- 向量：智谱 embedding-3（2048 维），存 state/memory-vectors.f32 + state/memory-vectors.meta.jsonl
- 用法：
    python memory-vec.py index            增量建索引（默认）
    python memory-vec.py index --full     全量重建
    python memory-vec.py search "我觉得肚子疼没去上课" -k 8
    python memory-vec.py status
"""
import argparse, hashlib, io, json, os, re, struct, sys, time, urllib.error, urllib.request

ROOT = os.path.dirname(os.path.abspath(__file__))
STATE = os.path.join(ROOT, 'state')
META = os.path.join(STATE, 'memory-vectors.meta.jsonl')
VEC = os.path.join(STATE, 'memory-vectors.f32')
KEYFILE = os.path.join(ROOT, 'vision-key.txt')
API = 'https://open.bigmodel.cn/api/paas/v4/embeddings'
MODEL = 'embedding-3'
DIM = 2048
BATCH = 24


def log(msg):
    line = '[%s] %s' % (time.strftime('%m-%d %H:%M:%S'), msg)
    print(line)
    try:
        with io.open(os.path.join(ROOT, 'memory-vec.log'), 'a', encoding='utf-8') as f:
            f.write(line + '\n')
    except Exception:
        pass


def api_key():
    return io.open(KEYFILE, 'r', encoding='utf-8').read().strip()


class EmbedFatal(Exception):
    """不可重试的错误（余额不足/key 失效），上层应当立刻停下并保留进度"""
    pass


def embed(texts):
    """一次最多 BATCH 条，返回 list[list[float]]"""
    body = json.dumps({'model': MODEL, 'input': texts}, ensure_ascii=False).encode('utf-8')
    req = urllib.request.Request(API, data=body, method='POST')
    req.add_header('Content-Type', 'application/json')
    req.add_header('Authorization', 'Bearer ' + api_key())
    last = None
    for attempt in range(3):
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                d = json.loads(r.read().decode('utf-8'))
            data = sorted(d['data'], key=lambda x: x.get('index', 0))
            return [x['embedding'] for x in data]
        except urllib.error.HTTPError as e:
            # 2026-12-05：区分"能重试"和"重试也没用"
            # 1113 = 余额不足或无可用资源包；401/403 = key 失效
            try:
                detail = e.read().decode('utf-8', 'replace')[:300]
            except Exception:
                detail = ''
            if e.code in (401, 403) or '"code":"1113"' in detail or '余额不足' in detail:
                raise EmbedFatal('HTTP %d %s' % (e.code, detail))
            last = e
            time.sleep(2 + attempt * 3)
        except Exception as e:
            last = e
            time.sleep(2 + attempt * 3)
    raise last


def h(text):
    return hashlib.sha1(text.encode('utf-8')).hexdigest()


def norm(text, cap=220):
    t = (text or '').replace('\r', ' ').replace('\n', ' ').strip()
    t = ' '.join(t.split())
    return t[:cap]


def load_meta():
    rows = []
    if os.path.exists(META):
        with io.open(META, 'r', encoding='utf-8') as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    rows.append(json.loads(line))
                except Exception:
                    pass
    return rows


def load_vecs():
    if not os.path.exists(VEC):
        return []
    data = io.open(VEC, 'rb').read()
    n = len(data) // (DIM * 4)
    out = []
    for i in range(n):
        out.append(struct.unpack_from('<%df' % DIM, data, i * DIM * 4))
    return out


def save_all(rows, vecs):
    os.makedirs(STATE, exist_ok=True)
    with io.open(META, 'w', encoding='utf-8') as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False) + '\n')
    with open(VEC, 'wb') as f:
        for v in vecs:
            f.write(struct.pack('<%df' % DIM, *v))


# ---------------- 数据源 ----------------
OWNER_QQ = '1000000001'   # 图图本人


_people_cache = None


def load_people():
    """people.json → {qq: 规范名}；同一个人多个昵称只算一个。
    优先用私聊频道里记下的名字（qqNNN 的 name），否则用出现次数最多的。"""
    global _people_cache
    if _people_cache is not None:
        return _people_cache
    import json
    out = {}
    pp = os.path.join(ROOT, 'people.json')
    if not os.path.exists(pp):
        _people_cache = out
        return out
    try:
        with io.open(pp, encoding='utf-8') as f:
            data = json.load(f)
    except Exception:
        _people_cache = out
        return out
    best = {}
    for key, v in data.items():
        if not isinstance(v, dict):
            continue
        qq = name = ''
        cnt = 0
        m = re.search(r'#(\d+)$', key)
        if m:
            qq = m.group(1)
        else:
            m = re.match(r'^qq(\d+)$', key)
            if m:
                qq = m.group(1)
        name = re.sub(r'#\d+$', '', str(v.get('name') or '')).strip()
        try:
            cnt = int(v.get('count') or 0)
        except Exception:
            cnt = 0
        if not qq or not name:
            continue
        priv = not key.startswith('\u7fa4') and key.startswith('qq')
        score = (1000000 if priv else 0) + cnt
        if qq not in best or score > best[qq][0]:
            best[qq] = (score, name)
    for qq, (_sc, name) in best.items():
        out[qq] = name
    _people_cache = out
    return out


def who_of(text, role='user'):
    """从原话前缀解析发言人。认人一律认 QQ 号：assistant=鱼图；【图图】=图图；
    前缀【群xxx 昵称#QQ号】→ 按 QQ 查规范名，昵称换了也是同一个人。"""
    if role == 'assistant':
        return '鱼图'
    t = (text or '').strip()
    m = re.match(r'^(?:\u3010@\u4f60\u3011)?\u3010(.{1,60}?)\u3011', t)
    if not m:
        return ''
    h = m.group(1).strip()
    if h in ('\u56fe\u56fe', '\u5185\u90e8', '\u5176\u4ed6\u4eba', '\u6d4b\u8bd5'):
        return '' if h != '\u56fe\u56fe' else '\u56fe\u56fe'
    qq = ''
    mqq = re.search(r'#(\d+)$', h)
    if mqq:
        qq = mqq.group(1)
    if qq and qq == OWNER_QQ:
        return '图图'
    if qq:
        name = load_people().get(qq)
        if name:
            return name
    if h.startswith('\u7fa4') and ' ' in h:
        h = h.split(' ', 1)[1]
    h = re.sub(r'#\d+$', '', h).strip()
    if h in ('\u5185\u90e8', '\u5176\u4ed6\u4eba', '\u6d4b\u8bd5'):
        return ''
    return h


def collect_archive():
    out = []
    files = sorted([x for x in os.listdir(ROOT) if x.startswith('archive-') and x.endswith('.jsonl')])
    for fn in files:
        ck = fn[len('archive-'):-len('.jsonl')]
        ck = ck[:-len('-2026-10')] if ck.endswith('-2026-10') else ck
        try:
            with io.open(os.path.join(ROOT, fn), 'r', encoding='utf-8') as f:
                for line in f:
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        o = json.loads(line)
                    except Exception:
                        continue
                    role = 'user' if str(o.get('r')) == 'user' else 'assistant'
                    text = norm(o.get('c'))
                    if len(text) < 4:
                        continue
                    out.append({'src': 'archive', 'chat': ck, 'role': role,
                                'ts': int(o.get('t') or 0), 'text': text,
                                'who': who_of(text, role)})
        except Exception as e:
            log('读 %s 失败：%s' % (fn, e))
    return out


def collect_misc():
    out = []
    p = os.path.join(ROOT, 'permanent-facts.txt')
    if os.path.exists(p):
        for line in io.open(p, 'r', encoding='utf-8'):
            t = norm(line)
            if len(t) >= 4:
                out.append({'src': 'fact', 'chat': 'core', 'role': 'fact', 'ts': 0, 'text': t})
    p = os.path.join(ROOT, 'memory-facts.jsonl')
    if os.path.exists(p):
        for line in io.open(p, 'r', encoding='utf-8'):
            line = line.strip()
            if not line:
                continue
            try:
                o = json.loads(line)
            except Exception:
                continue
            t = norm(o.get('text') or o.get('fact') or '')
            if len(t) >= 4:
                out.append({'src': 'memfact', 'chat': 'important', 'role': 'fact', 'ts': 0, 'text': t})
    p = os.path.join(ROOT, 'daily-core.md')
    if os.path.exists(p):
        for line in io.open(p, 'r', encoding='utf-8'):
            t = norm(line.lstrip('- ').strip())
            if len(t) >= 6 and not t.startswith('====='):
                out.append({'src': 'daily', 'chat': 'daily', 'role': 'event', 'ts': 0, 'text': t})
    p = os.path.join(ROOT, 'knowledge-world.md')
    if os.path.exists(p):
        for line in io.open(p, 'r', encoding='utf-8'):
            t = norm(line.lstrip('- ').strip())
            if len(t) >= 8 and not t.startswith('====='):
                out.append({'src': 'know', 'chat': 'knowledge', 'role': 'fact', 'ts': 0, 'text': t})
    p = os.path.join(STATE, 'edge-memory.json')
    if os.path.exists(p):
        try:
            d = json.loads(io.open(p, 'r', encoding='utf-8').read())
            for it in d.get('items', []):
                if it.get('gone'):
                    continue
                t = norm(it.get('text'))
                if len(t) >= 4:
                    out.append({'src': 'edge', 'chat': 'edge', 'role': 'event',
                                'ts': 0, 'text': t})
        except Exception as e:
            log('读 edge-memory 失败：%s' % e)
    return out


# ---------------- 索引 ----------------
def do_index(full=False):
    t0 = time.time()
    rows = [] if full else load_meta()
    vecs = [] if full else load_vecs()
    if full:
        log('全量重建')
    new_rows = []
    items = collect_archive() + collect_misc()
    log('待处理 %d 条（已有 %d 条）' % (len(items), len(rows)))
    seen = set(r['id'] for r in rows)
    for it in items:
        it['id'] = h(it['text'])[:16]
        if it['id'] in seen:
            continue
        seen.add(it['id'])
        new_rows.append(it)
    log('新增 %d 条' % len(new_rows))
    done = 0
    fatal = None
    try:
        for i in range(0, len(new_rows), BATCH):
            chunk = new_rows[i:i + BATCH]
            texts = [c['text'] for c in chunk]
            vs = None
            for attempt in range(2):
                try:
                    vs = embed(texts)
                    break
                except EmbedFatal:
                    raise
                except Exception as e:
                    log('第 %d 批失败（%s），重试' % (i // BATCH + 1, e))
                    time.sleep(3)
            if not vs:
                log('第 %d 批放弃' % (i // BATCH + 1))
                continue
            for c, v in zip(chunk, vs):
                rows.append(c)
                vecs.append(v)
            done += len(chunk)
            if done % 240 == 0 or done == len(new_rows):
                log('进度 %d / %d（%.0f 秒）' % (done, len(new_rows), time.time() - t0))
            time.sleep(0.15)
    except EmbedFatal as e:
        fatal = e
    save_all(rows, vecs)
    if fatal is not None:
        # 2026-12-05：智谱余额不足（1113）时会一直 429。以前是每批重试 2 次、
        # 一天白打几百次，还把 3 千多条卡的更久。现在立刻停、保住已入库的部分。
        log('暂停：嵌入接口不可用（%s）→ 本次入库 %d 条，剩余 %d 条等下次' % (str(fatal)[:160], done, len(new_rows) - done))
        return 3
    log('完成：共 %d 条，用时 %.0f 秒' % (len(rows), time.time() - t0))
    return 0


def do_status():
    rows = load_meta()
    vecs = load_vecs()
    cnt = {}
    for r in rows:
        cnt[r.get('src')] = cnt.get(r.get('src'), 0) + 1
    print('索引条目：%d，向量：%d' % (len(rows), len(vecs)))
    print('按来源：' + '，'.join('%s %d' % (k, v) for k, v in sorted(cnt.items())))
    if os.path.exists(VEC):
        print('向量文件：%.1f MB' % (os.path.getsize(VEC) / 1048576.0))


def do_enrich():
    """给已有 meta 补 who（不重新 embed）"""
    rows = load_meta()
    n = 0
    force = os.environ.get('MEMVEC_FORCE') == '1' or '--force' in sys.argv
    for r in rows:
        if force or 'who' not in r:
            nw = who_of(r.get('text'), r.get('role'))
            if nw != r.get('who'):
                r['who'] = nw
                n += 1
    os.makedirs(STATE, exist_ok=True)
    with io.open(META, 'w', encoding='utf-8') as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False) + '\n')
    log('补齐 who：%d 条，总 %d 条' % (n, len(rows)))


def do_search(q, k=8, ndjson=False):
    # numpy 矩阵乘法：6206×2048 一组点积，毫秒级（纯 Python 要两秒）
    import numpy as np
    rows = load_meta()
    if not os.path.exists(VEC) or not rows:
        print('（还没有索引，先跑 index）')
        return
    V = np.fromfile(VEC, dtype=np.float32)
    n = V.size // DIM
    V = V[:n * DIM].reshape(n, DIM)
    qv = np.asarray(embed([q])[0], dtype=np.float32)
    norms = np.linalg.norm(V, axis=1) * (np.linalg.norm(qv) or 1.0) + 1e-9
    sims = (V @ qv) / norms
    # 语义 + 字面混合：纯语义容易被"记得我上次跟你说的事吗"这种空话骗到
    STOP = set('我们 你们 他们 这个 那个 什么 怎么 就是 不是 可以 没有 一个 现在 今天 明天 昨天 之前 时候 事情 感觉 觉得 真的 有点 还是 然后 但是 所以 因为 如果 已经 知道 记得 说过 一下 这样 那样'.split())
    qs = ''.join(ch for ch in q if ch not in ' ，。！？、；：""''（）()[]【】.,!?;:')
    grams = set()
    for i in range(len(qs) - 1):
        g = qs[i:i+2]
        if g in STOP:
            continue
        grams.add(g)
    if grams:
        lex = np.zeros(n, dtype=np.float32)
        texts = [rows[i].get('text', '') if i < len(rows) else '' for i in range(n)]
        for j, tx in enumerate(texts):
            hit = 0
            for g in grams:
                if g in tx:
                    hit += 1
            lex[j] = hit / float(len(grams))
        final = sims * 0.78 + lex * 0.42
    else:
        final = sims
    # who 加权：查询里提到某个人名，且这条记忆的发言人命中 → 乘 1.12
    whos = set()
    for r in rows:
        w = (r.get('who') or '').strip()
        if w:
            whos.add(w)
    if whos:
        boost = np.ones(len(rows), dtype=np.float32)
        for i, r in enumerate(rows):
            w = (r.get('who') or '').strip()
            if not w:
                continue
            if w in q or (len(w) >= 3 and w[:3] in q):
                boost[i] = 1.12
        final = final * boost
    idx = np.argsort(-final)[:k]
    out = []
    for i in idx:
        if i >= len(rows):
            continue
        r = rows[int(i)]
        out.append({'score': round(float(final[int(i)]), 3), 'sim': round(float(sims[int(i)]), 3), 'src': r.get('src'), 'role': r.get('role'),
                    'ts': r.get('ts'), 'chat': r.get('chat'), 'who': r.get('who') or '', 'text': r.get('text')})
    # 记一行用法日志：memory-watch.ps1 靠它统计"今天语义翻档几次"
    try:
        ts = time.strftime('%Y-%m-%d %H:%M:%S')
        top = out[0]['score'] if out else 0
        with io.open(os.path.join(STATE, 'memory-vec-usage.log'), 'a', encoding='utf-8') as f:
            f.write('%s|%s|%d|%.3f\n' % (ts, q.replace('|', ' ')[:60].replace('\n', ' '), len(out), top))
    except Exception:
        pass
    if ndjson:
        for row in out:
            print(json.dumps(row, ensure_ascii=False))
    else:
        print(json.dumps(out, ensure_ascii=False, indent=1))


if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest='cmd')
    pi = sub.add_parser('index')
    pi.add_argument('--full', action='store_true')
    ps = sub.add_parser('search')
    ps.add_argument('query')
    ps.add_argument('-k', type=int, default=8)
    ps.add_argument('--ndjson', action='store_true')
    sub.add_parser('status')
    sub.add_parser('enrich')
    a = ap.parse_args()
    if a.cmd == 'index':
        # 2026-12-04 WB 开放项 B：与 memv2 构建共用同一把文件锁，避免同时改写源 meta
        _lock = None
        try:
            import memv2_build as _mb
            ok, msg = _mb.acquire_lock('memory_vec_index')
            if not ok:
                _mb.log('WARN 智谱索引：%s → 本次跳过（等下一轮）' % msg)
                sys.exit(4)
            _lock = _mb
        except SystemExit:
            raise
        except Exception as e:
            print('WARN 共享锁不可用（%r）→ 无锁继续，但仅限本轮' % e)
        try:
            sys.exit(do_index(a.full) or 0)
        finally:
            if _lock is not None:
                try:
                    _lock.release_lock()
                except Exception:
                    pass
    elif a.cmd == 'enrich':
        do_enrich()
    elif a.cmd == 'search':
        do_search(a.query, a.k, getattr(a, 'ndjson', False))
    else:
        do_status()
