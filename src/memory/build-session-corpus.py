# -*- coding: utf-8 -*-
"""把 DSH 会话日志里主人/她说过的话抽成审计语料（只读原会话，另写一个 corpus 文件）。"""
import io, os, json, glob, sys

try:
    import zstandard
except ImportError:
    print('FATAL 需要 zstandard'); sys.exit(2)

ROOT = os.path.expanduser(r'~\.dsh\sessions')
OUT = r'<临时目录>\dumps\dsh-sessions-text.jsonl'
MAXLEN = 4000

def texts(msg):
    c = msg.get('content')
    if isinstance(c, str):
        yield c
    elif isinstance(c, list):
        for b in c:
            if isinstance(b, dict) and b.get('type') == 'text':
                yield b.get('text') or ''

def main():
    files = glob.glob(os.path.join(ROOT, '**', 'session.v4.jsonl.zstd'), recursive=True)
    print('sessions=%d' % len(files))
    n_msg = n_out = 0
    seen = set()
    with io.open(OUT, 'w', encoding='utf-8') as out:
        for f in files:
            try:
                with open(f, 'rb') as fh, zstandard.ZstdDecompressor().stream_reader(fh) as r:
                    for line in io.TextIOWrapper(r, encoding='utf-8', errors='ignore'):
                        try:
                            o = json.loads(line)
                        except Exception:
                            continue
                        if o.get('type') not in ('user/message', 'assistant/message'):
                            continue
                        m = o.get('data', {}).get('message') or {}
                        role = m.get('role')
                        if role not in ('user', 'assistant'):
                            continue
                        n_msg += 1
                        for t in texts(m):
                            t = (t or '').strip()
                            if len(t) < 8:
                                continue
                            t = t[:MAXLEN]
                            h = hash(t)
                            if h in seen:
                                continue
                            seen.add(h)
                            out.write(json.dumps({'text': t}, ensure_ascii=False) + '\n')
                            n_out += 1
            except Exception as ex:
                print('WARN', f, ex)
    print('messages=%d wrote=%d' % (n_msg, n_out))

if __name__ == '__main__':
    main()
