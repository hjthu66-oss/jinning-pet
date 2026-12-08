# -*- coding: utf-8 -*-
"""
本地 embedding 服务（bge-small-zh-v1.5，ONNX，CPU，不需要 ollama / GPU）
模型目录: <PROJECT_DIR>/tools/embed-bge/  (model_quantized.onnx + tokenizer.json)

用法:
  python local-embed.py embed "今天好累啊"              # 打一句话的向量摘要
  python local-embed.py cosine "A" "B"                   # 两句话相似度
  python local-embed.py batch --file in.txt --out out.npy
  python local-embed.py serve --port 8088                # 常驻 HTTP 服务（OpenAI 兼容 /v1/embeddings）

依赖：onnxruntime、tokenizers、numpy（都在 py312-embed 里）
"""
import argparse
import io
import json
import os
import sys
import time

import numpy as np
import onnxruntime as ort
from tokenizers import Tokenizer

ROOT = os.path.dirname(os.path.abspath(__file__))
MODEL_DIR = os.path.join(ROOT, 'tools', 'embed-bge')
MODEL = os.path.join(MODEL_DIR, 'model_quantized.onnx')
TOKENIZER = os.path.join(MODEL_DIR, 'tokenizer.json')
MAX_LEN = 512
DIM = 512

_sess = None
_tok = None


def load():
    global _sess, _tok
    if _sess is not None:
        return
    if not os.path.exists(MODEL):
        raise SystemExit('缺模型文件: ' + MODEL)
    so = ort.SessionOptions()
    so.intra_op_num_threads = 4
    so.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
    # 2026-12-06 图图批准：关掉 CPU 内存 arena。常驻服务 + 变长输入会让 arena 只增不减，
    # 一次全量构建能把它推到 8.5GB，和 DSH/Edge 叠起来就是「虚拟内存不足」。
    so.enable_cpu_mem_arena = False
    _sess = ort.InferenceSession(MODEL, sess_options=so, providers=['CPUExecutionProvider'])
    _tok = Tokenizer.from_file(TOKENIZER)
    _tok.enable_truncation(max_length=MAX_LEN)
    _tok.enable_padding(direction='right', pad_id=0, pad_type_id=0, pad_token='[PAD]')


def embed(texts):
    """返回 list[np.ndarray]，L2 归一化"""
    load()
    if not texts:
        return []
    encs = _tok.encode_batch([str(t or '') for t in texts])
    ids = np.array([e.ids for e in encs], dtype=np.int64)
    mask = np.array([e.attention_mask for e in encs], dtype=np.int64)
    types = np.zeros_like(ids)
    feeds = {'input_ids': ids, 'attention_mask': mask, 'token_type_ids': types}
    # 兼容只吃两个输入导出的模型
    names = {i.name for i in _sess.get_inputs()}
    feeds = {k: v for k, v in feeds.items() if k in names}
    out = _sess.run(None, feeds)[0]
    m = mask.astype(np.float32)[..., None]
    vec = (out * m).sum(axis=1) / np.maximum(m.sum(axis=1), 1e-6)
    norm = np.linalg.norm(vec, axis=1, keepdims=True)
    vec = vec / np.maximum(norm, 1e-12)
    return [vec[i] for i in range(vec.shape[0])]


def cmd_embed(args):
    t0 = time.time()
    vs = embed([args.text])
    dt = time.time() - t0
    v = vs[0]
    print('dim=%d  norm=%.4f  %.0f ms' % (v.shape[0], float(np.linalg.norm(v)), dt * 1000))
    print('head: ' + ', '.join('%.4f' % x for x in v[:8]))


def cmd_cosine(args):
    a, b = embed([args.a, args.b])
    print('%.4f' % float(np.dot(a, b)))


def cmd_batch(args):
    texts = [l.rstrip('\n') for l in io.open(args.file, encoding='utf-8') if l.strip()]
    t0 = time.time()
    vs = np.array(embed(texts), dtype=np.float32)
    np.save(args.out, vs)
    print('saved %s  shape=%s  %.1fs' % (args.out, vs.shape, time.time() - t0))


def cmd_serve(args):
    from http.server import BaseHTTPRequestHandler, HTTPServer

    class H(BaseHTTPRequestHandler):
        def _send(self, obj, code=200):
            body = json.dumps(obj, ensure_ascii=False).encode('utf-8')
            self.send_response(code)
            self.send_header('Content-Type', 'application/json; charset=utf-8')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path.startswith('/health'):
                self._send({'ok': True, 'model': os.path.basename(MODEL), 'dim': DIM})
            else:
                self._send({'ok': False}, 404)

        def do_POST(self):
            if not self.path.startswith('/v1/embeddings'):
                return self._send({'error': 'not found'}, 404)
            try:
                n = int(self.headers.get('Content-Length') or 0)
                req = json.loads(self.rfile.read(n).decode('utf-8'))
                inp = req.get('input')
                texts = [inp] if isinstance(inp, str) else list(inp or [])
                vs = embed(texts)
                self._send({
                    'object': 'list',
                    'model': req.get('model') or 'bge-small-zh-v1.5',
                    'data': [{'object': 'embedding', 'index': i, 'embedding': [float(x) for x in v]}
                             for i, v in enumerate(vs)],
                    'usage': {'prompt_tokens': 0, 'total_tokens': 0},
                })
            except Exception as e:
                self._send({'error': str(e)}, 500)

        def log_message(self, *a):
            pass

    load()
    t0 = time.time()
    embed(['预热'])
    print('[embed] 模型已加载 %.1fs，监听 127.0.0.1:%d' % (time.time() - t0, args.port), flush=True)
    HTTPServer(('127.0.0.1', args.port), H).serve_forever()


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest='cmd', required=True)
    p1 = sub.add_parser('embed'); p1.add_argument('text'); p1.set_defaults(fn=cmd_embed)
    p2 = sub.add_parser('cosine'); p2.add_argument('a'); p2.add_argument('b'); p2.set_defaults(fn=cmd_cosine)
    p3 = sub.add_parser('batch'); p3.add_argument('--file', required=True); p3.add_argument('--out', required=True); p3.set_defaults(fn=cmd_batch)
    p4 = sub.add_parser('serve'); p4.add_argument('--port', type=int, default=8088); p4.set_defaults(fn=cmd_serve)
    args = ap.parse_args()
    args.fn(args)


if __name__ == '__main__':
    main()
