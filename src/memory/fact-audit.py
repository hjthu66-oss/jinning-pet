# -*- coding: utf-8 -*-
"""事实卡审计 v2

规则（评审12）：
1. 不信任条目里的「〔出处〕」标记——它只是声明，必须拿 quote 回原文核到才算数。
2. 语料必须包含全量原文；启动自检文件数与行数，不达标直接报错，不静默。
3. 核验通过 = 条目原话（或高相似原文）确实存在于语料；否则 unverified。

输出：docs/事实卡-核验结果.md
"""
import io, os, re, sys, glob, json

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CARD = os.path.join(ROOT, 'memory-facts.md')
OUT = os.path.join(ROOT, 'docs', '事实卡-核验结果.md')

# 语料：盘符写法（/d/ 在 Windows Python 下匹配 0 个文件，别再用）
CORPUS_GLOBS = [
    os.path.join(ROOT, 'archive-private-*.jsonl'),
    '<临时目录>/dumps/archive-private-*.jsonl',
    '<临时目录>/safety-copy-20261205/pet-root/archive-private-*.jsonl',
    '<临时目录>/dumps/dsh-sessions-*.jsonl',
]
MIN_FILES = 25
MIN_LINES = 12000

def norm(s):
    return re.sub(r'[\s，。、！？：；「」『』（）()【】\-\+%“”…*]', '', s)

def grams(s, n=3):
    return {s[i:i + n] for i in range(max(1, len(s) - n + 1))}

def best_score(e, gsets):
    g = grams(e)
    best = 0.0
    for cg in gsets:
        inter = len(g & cg)
        if inter:
            sc = inter / max(1, len(g))
            if sc > best:
                best = sc
            if best >= 0.9:
                break
    return best

def main():
    files = []
    for pat in CORPUS_GLOBS:
        files.extend(glob.glob(pat))
    files = sorted(set(files))
    lines = []
    for f in files:
        try:
            for i, ln in enumerate(io.open(f, encoding='utf-8', errors='ignore'), 1):
                try:
                    d = json.loads(ln)
                except Exception:
                    continue
                for k in ('text', 'content', 'msg', 'raw', 'c'):
                    v = d.get(k)
                    if isinstance(v, str) and len(v) > 3:
                        lines.append((f, i, norm(v)))
                        break
        except Exception as ex:
            print('WARN 读取失败', f, ex)
    print('corpus files=%d lines=%d' % (len(files), len(lines)))
    if len(files) < MIN_FILES or len(lines) < MIN_LINES:
        print('FATAL 语料不足：files=%d (>=%d) lines=%d (>=%d)' % (len(files), MIN_FILES, len(lines), MIN_LINES))
        sys.exit(2)

    ents = [l[2:].strip() for l in io.open(CARD, encoding='utf-8').read().splitlines()
            if l.startswith('- ') and len(l) > 3]
    verified, unverified, candidates = [], [], []
    LOGP = os.path.join(ROOT, 'docs', '事实卡-本人确认.log')
    LOGLINES = [norm(ln) for ln in io.open(LOGP, encoding='utf-8')] if os.path.exists(LOGP) else []
    gsets = [grams(t) for _, _, t in lines]
    for e in ents:
        # 2026-12-08 回执13 第1条：卡内标记不算凭据，一律回「本人确认.log」逐条匹配
        # （标记可能是〔〕或【】两种写法；无标记的也要先查日志，查不到才算候选）
        body0 = norm(re.sub(r'〔[^〕]*〕|【[^】]*】', '', e))
        if body0:
            win = [body0[i:i + 10] for i in range(0, max(1, len(body0) - 10), 3)]
            if any(w and w in l for w in win for l in LOGLINES):
                verified.append((e, 'owner-log'))
                continue
        if re.search(r'图图本人确认|图图确认', e):
            body = norm(re.sub(r'〔[^〕]*〕', '', e))
            key = body[:10]
            if key and any(key in logline for logline in LOGLINES):
                verified.append((e, 'owner-log'))
            else:
                unverified.append((e, 'marker-no-log'))
            continue
        if False:
            verified.append((e, 'owner-confirmed'))
            continue
        m = re.search(r'〔出处[:：]\s*([^〕]+)〕', e)
        if m:
            inner = m.group(1)
            q = re.search(r'"(.+?)"', inner)
            quote = norm(q.group(1)) if q else ''
            body = norm(re.sub(r'〔出处[:：][^〕]+〕', '', e))
            if quote and len(quote) >= 4 and any(quote in c for _, _, c in lines):
                verified.append((e, 'quote-in-corpus'))
                continue
            if body and best_score(body, gsets) >= 0.65:
                candidates.append((e, 'auto>=0.65'))
                continue
            unverified.append((e, 'marker-but-not-found'))
            continue
        sc = best_score(norm(e), gsets)
        if sc >= 0.65:
            candidates.append((e, 'auto>=0.65 %.2f' % sc))
        else:
            unverified.append((e, 'no-evidence %.2f' % sc))

    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with io.open(OUT, 'w', encoding='utf-8') as f:
        f.write('# 事实卡核验结果（%s）\n\n' % '2026-12-08')
        f.write('语料：%d 个文件 / %d 行\n\n' % (len(files), len(lines)))
        if candidates:
            f.write('## 候选 %d 条（只进检索库，不进核心）\n\n' % len(candidates))
            for e, why in candidates:
                f.write('- [%s] %s\n' % (why, e))
            f.write('\n')
        f.write('## 通过 %d 条\n\n' % len(verified))
        for e, why in verified:
            f.write('- [%s] %s\n' % (why, e))
        f.write('\n## 未通过 %d 条（不得进核心）\n\n' % len(unverified))
        for e, why in unverified:
            f.write('- [%s] %s\n' % (why, e))
    print('verified=%d unverified=%d' % (len(verified), len(unverified)))

if __name__ == '__main__':
    main()
