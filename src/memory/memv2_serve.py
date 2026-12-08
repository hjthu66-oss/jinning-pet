# -*- coding: utf-8 -*-
"""memv2 常驻检索服务：把 20 MB 向量与 meta 常驻内存，查询走 HTTP，省掉每条消息的
python 冷启动 + 索引重载（实测 ~0.6–0.9 s）。

用法：python memv2_serve.py [--port 8090]
接口：GET /search?q=<查询>&k=4  ->  NDJSON（字段与 memv2.py search --ndjson 一致）
      GET /health -> ok
"""
import io, json, os, sys, time, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np

ROOT = r'D:\dsh-pet-tools'
sys.path.insert(0, ROOT)
import memv2  # 复用 embed / STOP / NOISE_RE / too_short / tidy

STATE_DIR = os.path.join(ROOT, 'state')
# 2026-12-04 WB-R2 Q2：legacy 改名为 *.legacy（只读留档）。回落仍可用，但会 WARN + /health degraded，
# 让缺新鲜数据这件事变成可见的，而不是静默降级。
LEGACY_META = os.path.join(STATE_DIR, 'memv2.meta.jsonl.legacy')
LEGACY_VEC = os.path.join(STATE_DIR, 'memv2.f32.legacy')
# 2026-12-04 WB-R1 第二步：目录代际发布。索引放在 <INDEX_ROOT>/v<ts>/，指针文件 CURRENT 指向当前代；
# 指针缺失或该代文件不全时回落 legacy（state/memv2.*），保证改坏也能跑。
INDEX_ROOT = os.environ.get('MEMV2_INDEX_ROOT') or os.path.join(STATE_DIR, 'memv2-index')
CURRENT = os.path.join(INDEX_ROOT, 'CURRENT')
DIM = memv2.DIM

import threading
_LOCK = threading.Lock()
STATE = {'sig': None, 'rows': [], 'V': None, 'NORM': None, 'BOOST': None, 'ROLE': None, 'NOISE': None, 'junk': None,
         'gen': None}
_LAST_BAD_SIG = {'sig': None, 'ts': 0.0}


class _QuietServer(ThreadingHTTPServer):
    daemon_threads = True
    def handle_error(self, request, client_address):
        try:
            import sys as _s, traceback as _tb
            et = _s.exc_info()[0]
            if et in (ConnectionResetError, ConnectionAbortedError, BrokenPipeError, TimeoutError):
                return
        except Exception:
            pass
        return super().handle_error(request, client_address)


def _resolve():
    """返回 (gen, meta_path, vec_path)：优先指针所指代，无效则回落 legacy。"""
    try:
        name = io.open(CURRENT, encoding='utf-8').read().strip()
    except Exception:
        name = ''
    if name:
        d = os.path.join(INDEX_ROOT, name)
        m = os.path.join(d, 'memv2.meta.jsonl')
        v = os.path.join(d, 'memv2.f32')
        if os.path.exists(m) and os.path.exists(v):
            return name, m, v
    if os.path.exists(LEGACY_META) and os.path.exists(LEGACY_VEC):
        print('[serve] WARN legacy fallback：指针代不可用，正在读 %s（数据可能不新鲜）'
              % os.path.basename(LEGACY_META), flush=True)
        return '(legacy)', LEGACY_META, LEGACY_VEC
    return None, None, None


def _file_sig():
    gen, m, v = _resolve()
    if not m:
        return None
    try:
        return (gen, os.path.getmtime(m), os.path.getsize(m), os.path.getmtime(v), os.path.getsize(v))
    except Exception:
        return None


def _load():
    """全量载入：rows 与 V 严格同序；行数/维度不一致就**拒绝加载**（保留旧代次，不静默截断）。"""
    t0 = time.time()
    gen, meta_p, vec_p = _resolve()
    if not meta_p:
        print('[serve] ERROR 找不到可用索引（指针与 legacy 都不可用）', flush=True)
        return False
    rows = [json.loads(l) for l in io.open(meta_p, encoding='utf-8') if l.strip()]
    V = np.fromfile(vec_p, dtype=np.float32)
    if V.size % DIM != 0:
        print('[serve] ERROR 向量字节数 %d 不是 %d 的整数倍，拒绝加载（gen=%s）' % (V.size, DIM, gen), flush=True)
        return False
    vec_rows = V.size // DIM
    if vec_rows != len(rows):
        print('[serve] ERROR meta=%d vec=%d 不一致，拒绝加载（gen=%s）；继续使用上一代' % (len(rows), vec_rows, gen),
              flush=True)
        return False
    n = vec_rows
    V = V.reshape(n, DIM)
    now_ms = time.time() * 1000.0
    BOOST = np.ones(n, dtype=np.float32)
    for j, r in enumerate(rows):
        try:
            ts = float(r.get('ts') or 0)
        except Exception:
            ts = 0.0
        if ts > 1e12:
            age_d = max(0.0, (now_ms - ts) / 86400000.0)
            BOOST[j] = 1.0 + 0.18 * (2.718281828 ** (-age_d / 45.0))
    ROLE = np.array([1.06 if (r.get('role') or '') == 'assistant' else 1.0 for r in rows], dtype=np.float32)
    NOISE = np.array([0.45 if memv2.NOISE_RE.search(str(r.get('text') or '')) else 1.0 for r in rows], dtype=np.float32)
    junk = np.array([memv2.too_short(str(r.get('text') or '')) for r in rows], dtype=bool)
    with _LOCK:
        STATE.update(sig=_file_sig(), rows=rows, V=V, NORM=np.linalg.norm(V, axis=1) + 1e-9,
                     BOOST=BOOST, ROLE=ROLE, NOISE=NOISE, junk=junk, gen=gen)
    print('[serve] HOT_RELOAD gen=%s rows=%d junk=%d vec=%.1fMB in %.0f ms'
          % (gen, n, int(junk.sum()), n * DIM * 4 / 1048576.0, (time.time() - t0) * 1000), flush=True)
    return True


def _ensure_fresh():
    """每请求检查一次签名（含指针代次），变了就重载；重载失败保留旧代次并限流报错。"""
    sig = _file_sig()
    if sig != STATE['sig']:
        ok = _load()
        if not ok:
            now = time.time()
            if _LAST_BAD_SIG['sig'] != sig or now - _LAST_BAD_SIG['ts'] > 60:
                _LAST_BAD_SIG['sig'] = sig
                _LAST_BAD_SIG['ts'] = now
                print('[serve] ERROR 重载失败，继续使用上一代（rows=%d gen=%s）' % (len(STATE['rows']), STATE.get('gen')),
                      flush=True)


_load()


def search(q, k=6, allow=None):
    q = (q or '').strip()
    if not q:
        return []
    _ensure_fresh()
    st = STATE
    rows, V, NORM, BOOST, ROLE, NOISE, junk = st['rows'], st['V'], st['NORM'], st['BOOST'], st['ROLE'], st['NOISE'], st['junk']
    qv = np.asarray(memv2.embed([q])[0], dtype=np.float32)
    qn = float(np.linalg.norm(qv)) or 1.0
    sims = (V @ qv) / (NORM * qn + 1e-9)
    qs = ''.join(ch for ch in q if ch not in ' ，。！？、；：""\'\'（）()[]【】.,!?;:')
    grams = set(qs[i:i + 2] for i in range(len(qs) - 1)) - memv2.STOP
    if grams:
        lex = np.array([sum(1 for g in grams if g in str(r.get('text') or '')) / float(len(grams)) for r in rows], dtype=np.float32)
        final = sims * 0.82 + lex * 0.38
    else:
        final = sims
    final = final * BOOST * ROLE * NOISE
    order = np.argsort(-final)
    out, seen = [], []
    for j in order:
        if len(out) >= k:
            break
        if junk[int(j)]:
            continue
        r = rows[int(j)]
        if allow and (str(r.get('chat') or '') not in allow):
            continue
        tx = memv2.tidy(str(r.get('text') or ''))
        if not tx:
            continue
        if any(_near_dup(tx, s) for s in seen):
            continue
        seen.append(tx)
        out.append({
            'score': round(float(final[int(j)]), 3),
            'sim': round(float(sims[int(j)]), 3),
            'src': r.get('src') or '',
            'role': r.get('role') or '',
            'ts': r.get('ts') or 0,
            'chat': r.get('chat') or '',
            'who': r.get('who') or '',
            'text': tx,
        })
    return out


def _near_dup(a, b):
    ga = set(a[i:i + 2] for i in range(max(0, len(a) - 1)))
    gb = set(b[i:i + 2] for i in range(max(0, len(b) - 1)))
    if not ga or not gb:
        return False
    return len(ga & gb) / float(len(ga | gb)) >= 0.75


class H(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    # 2026-12-02：Windows 下 SO_REUSEADDR 会让两个进程同时绑 8090（请求随机落到旧代码实例上），
    # 审计发现后改成独占绑定：端口被占就启动失败，由 keeper 负责只留一个。
    allow_reuse_address = False

    def log_message(self, *a):
        pass

    def _send(self, code, body, ctype='application/json; charset=utf-8'):
        data = body.encode('utf-8') if isinstance(body, str) else body
        self.send_response(code)
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Access-Control-Allow-Origin', '*')
        self.send_header('Access-Control-Allow-Methods', 'GET, OPTIONS')
        self.send_header('Access-Control-Allow-Headers', '*')
        self.end_headers()
        self.wfile.write(data)

    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header('Access-Control-Allow-Origin', '*')
        self.send_header('Access-Control-Allow-Methods', 'GET, OPTIONS')
        self.send_header('Access-Control-Allow-Headers', '*')
        self.send_header('Content-Length', '0')
        self.end_headers()

    def do_GET(self):
        try:
            _ensure_fresh()   # 2026-12-04：/health 也走一次刷新，否则监控看到的是上一代
        except Exception:
            pass
        u = urllib.parse.urlparse(self.path)
        qs = urllib.parse.parse_qs(u.query)
        if u.path == '/health':
            gen = STATE.get('gen') or '(none)'
            degraded = (gen == '(legacy)')
            return self._send(200, json.dumps({'ok': True, 'rows': len(STATE['rows']),
                                               'gen': gen, 'degraded': degraded}, ensure_ascii=False))
        if u.path == '/search':
            q = (qs.get('q') or [''])[0]
            k = int((qs.get('k') or ['4'])[0])
            allow_raw = (qs.get('allow') or [''])[0]
            allow = set(x.strip() for x in allow_raw.split(',') if x.strip()) or None
            try:
                res = search(q, k, allow)
            except Exception as e:
                return self._send(500, json.dumps({'error': str(e)}, ensure_ascii=False))
            txt = '\n'.join(json.dumps(x, ensure_ascii=False) for x in res)
            return self._send(200, txt, 'text/plain; charset=utf-8')
        self._send(404, '{"error":"not found"}')


if __name__ == '__main__':
    port = 8090
    if '--port' in sys.argv:
        port = int(sys.argv[sys.argv.index('--port') + 1])
    # 2026-12-04：支持 --log，便于用 WMI 分离启动时仍能把日志落到文件（不依赖 cmd 重定向）
    if '--log' in sys.argv:
        _lp = sys.argv[sys.argv.index('--log') + 1]
        try:
            _lf = io.open(_lp, 'a', encoding='utf-8', buffering=1)
            sys.stdout = _lf
            sys.stderr = _lf
        except Exception as _e:
            print('[serve] WARN 无法打开日志文件 %r：%r' % (_lp, _e), flush=True)
    print('[serve] pid=%d start %s' % (os.getpid(), time.strftime('%Y-%m-%d %H:%M:%S')), flush=True)
    srv = _QuietServer(('127.0.0.1', port), H)
    print('[serve] listening on %d' % port, flush=True)
    _code = 0
    try:
        srv.serve_forever()
    except BaseException as _e:
        import traceback as _tb
        _code = 1
        print('[serve] EXIT by %r' % (_e,), flush=True)
        _tb.print_exc()
    finally:
        print('[serve] stop %s code=%s' % (time.strftime('%Y-%m-%d %H:%M:%S'), _code), flush=True)
