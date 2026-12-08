# -*- coding: utf-8 -*-
"""事实库（唯一源）→ 派生卡片

设计（WB 评审12）：
- 唯一源：memory-facts.jsonl（只追加，不覆盖；retire 用 status，不改旧行）。
- 主键：entity + topic；同键新条写 supersedes=<旧 id>，旧条由 retire 标 retired。
- 派生：memory-facts.md（核心，≤1200 字符）与 memory-usual.md（常用，≤1800 字符）。
- TTL 只降层：core → usual → archived，永不物理删除。
- 主人确认：prov=图图本人确认 且 docs/事实卡-本人确认.log 有对应行才算 verified。

用法：
  python tools/fact-store.py migrate            # 给旧行补 id/entity/topic/status
  python tools/fact-store.py build              # 重建 core/usual 两个派生文件
  python tools/fact-store.py add --text "..." --entity 图图 --topic 作息 [--status usual] [--supersedes f0007]
  python tools/fact-store.py retire --id f0007
"""
import io, os, re, json, sys, argparse, datetime, hashlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STORE = os.path.join(ROOT, 'memory-facts.jsonl')
CORE_STORE = os.path.join(ROOT, 'core-facts.jsonl')
CORE_MD = os.path.join(ROOT, 'memory-facts.md')
USUAL_MD = os.path.join(ROOT, 'memory-usual.md')
LOG = os.path.join(ROOT, 'docs', '事实卡-本人确认.log')
CORE_BUDGET = 1200
USUAL_BUDGET = 1800

ENTITIES = [('图图', ('图图', '主人')), ('小米', ('小米', '河下心', '鲸鲸')), ('堇宁', ('堇宁', '宁宁', '鱼图'))]
TOPIC_RULES = [
    ('名字', ('名字', '叫', '改口', '称呼')),
    ('关系', ('养女', '生母', '互称', '阿潜')),
    ('事故', ('断线', '误删', '重装', '丢', '恢复')),
    ('作息', ('睡', '作息', '犯困', '早八', '生日', '岁')),
    ('工具', ('工具', '脚本', '模型', 'token', '插件', '仓库')),
    ('日常', ('打', '吃', '买', '玩', '看', '听')),
]

def load():
    rows = []
    for path, tag in ((CORE_STORE, 'core'), (STORE, 'usual')):
        if not os.path.exists(path):
            continue
        for ln in io.open(path, encoding='utf-8'):
            ln = ln.strip()
            if not ln:
                continue
            try:
                r = json.loads(ln)
            except Exception:
                continue
            r['_src'] = tag
            rows.append(r)
    return rows

def save(rows):
    core = [r for r in rows if r.get('status') == 'core']
    rest = [r for r in rows if r.get('status') != 'core']
    for path, group in ((CORE_STORE, core), (STORE, rest)):
        tmp = path + '.tmp'
        with io.open(tmp, 'w', encoding='utf-8', newline='\n') as f:
            for r in group:
                r = {k: v for k, v in r.items() if k != '_src'}
                f.write(json.dumps(r, ensure_ascii=False) + '\n')
        os.replace(tmp, path)

def guess_entity(t):
    for name, kws in ENTITIES:
        if any(k in t for k in kws):
            return name
    return '其他'

def guess_topic(t):
    for name, kws in TOPIC_RULES:
        if any(k in t for k in kws):
            return name
    return '其他'

def owner_ok(text):
    if not os.path.exists(LOG):
        return False
    key = re.sub(r'\s+', '', text)[:20]
    for ln in io.open(LOG, encoding='utf-8'):
        if key and key in re.sub(r'\s+', '', ln):
            return True
    return False

def cmd_migrate():
    rows = load()
    n = 0
    for i, r in enumerate(rows, 1):
        if not r.get('id'):
            r['id'] = 'f%04d' % i
            n += 1
        t = r.get('text') or ''
        r.setdefault('entity', guess_entity(t))
        r.setdefault('topic', r.get('topic') or guess_topic(t))
        st = r.get('status')
        if not st:
            r['status'] = 'core' if r.get('layer') == 'L1' and r.get('imp') == 1.0 else 'usual'
    save(rows)
    print('migrated=%d total=%d' % (n, len(rows)))

def _score(r):
    imp = float(r.get('imp') or 0.5)
    st = r.get('status')
    bonus = {'core': 2.0, 'usual': 0.0, 'impression': -0.5, 'retired': -9, 'archived': -3}.get(st, 0)
    if '确认' in (r.get('text') or '') or '确认' in (r.get('prov') or ''):
        imp += 1.0
    return imp + bonus

def _render(rows, budget, title, note):
    out, used = [], 0
    for r in rows:
        body = re.sub(r'^[-—]\s*', '', (r.get('text') or '').strip())
        if (r.get('kind') == 'state') and r.get('valid_from') and '的状态' not in body:
            body = '〔' + str(r['valid_from'])[:10] + ' 的状态，可能已变〕' + body
        if r.get('prov') == '图图本人确认' and '图图本人确认' not in body:
            body = '〔图图本人确认〕' + body
        line = '- ' + body
        if not line or len(line) <= 2:
            continue
        if used + len(line) + 1 > budget:
            continue
        out.append(line)
        used += len(line) + 1
    head = title + '\n\n> ' + note + '\n\n'
    return head + '\n'.join(out) + '\n'

def _dedupe(rows):
    from difflib import SequenceMatcher
    N = lambda x: re.sub(r'\s+', '', x)
    kept = []
    for r in sorted(rows, key=_score, reverse=True):
        t = N(r.get('text') or '')
        if not t:
            continue
        dup = False
        for k in kept:
            kt = N(k.get('text') or '')
            if not kt:
                continue
            if t in kt or kt in t:
                dup = True
                break
            if SequenceMatcher(None, t, kt).ratio() >= 0.92:
                dup = True
                break
        if not dup:
            kept.append(r)
    return kept

def expire(rows):
    """TTL 只降层：core→usual→archived，永不删除（WB 评审12）"""
    today = datetime.date.today().strftime('%Y-%m-%d')
    n = 0
    for r in rows:
        vt = (r.get('valid_to') or '')[:10]
        if not vt or vt >= today or r.get('status') in ('retired', 'archived'):
            continue
        if r.get('status') == 'core':
            r['status'] = 'usual'
        elif r.get('status') == 'usual':
            r['status'] = 'archived'
        else:
            continue
        r['expired_at'] = today
        n += 1
    return n


def cmd_build():
    _rows = load()
    ex = expire(_rows)
    if ex:
        save(_rows)
    rows = [r for r in _rows if r.get('status') in ('core', 'usual') and (r.get('text') or '').strip()]
    rows = _dedupe(rows)
    core = sorted([r for r in rows if r.get('status') == 'core'], key=_score, reverse=True)
    usual = sorted([r for r in rows if r.get('status') == 'usual'], key=_score, reverse=True)
    with io.open(CORE_MD, 'w', encoding='utf-8', newline='\n') as f:
        f.write(_render(core, CORE_BUDGET, '# 事实卡（核心 · 派生）',
                        '由 core-facts.jsonl 派生，别手改；写入 tools/fact-write.py；核验 tools/fact-audit.py。'))
    with io.open(USUAL_MD, 'w', encoding='utf-8', newline='\n') as f:
        f.write(_render(usual, USUAL_BUDGET, '# 常用事实（派生，≤1800 字符）',
                        '由 memory-facts.jsonl 派生；进提示词的"常用"段，不占核心。'))
    print('core=%d usual=%d' % (len(core), len(usual)))

def guess_kind(t):
    if re.search(r'名字|称呼|改名|叫', t): return 'identity'
    if re.search(r'养女|生母|互称|关系', t): return 'relation'
    if re.search(r'暗号', t): return 'codeword'
    if re.search(r'不许|禁忌|禁止|别跟', t): return 'taboo'
    if re.search(r'作息|这周|最近|计划', t): return 'state'
    return 'other'

PROTECTED = ('identity', 'relation', 'taboo', 'codeword')

def cmd_add(a):
    rows = load()
    kind = a.kind or guess_kind(a.text)
    if kind in PROTECTED and a.prov != '图图本人确认':
        print('REFUSED 身份/关系/禁忌/暗号类只能由主人确认写入（kind=%s）' % kind)
        sys.exit(4)
    nid = 'f%04d' % (len(rows) + 1)
    st = a.status or 'usual'
    if a.prov == '图图本人确认':
        if not owner_ok(a.text):
            print('REFUSED 没有本人确认记录（docs/事实卡-本人确认.log）')
            sys.exit(3)
        st = 'core'
    if a.supersedes:
        for r in rows:
            if r.get('id') == a.supersedes:
                r['status'] = 'retired'
                r['retired_at'] = datetime.datetime.now().strftime('%Y-%m-%d %H:%M:%S')
    rec = {'id': nid, 't': datetime.datetime.now().strftime('%Y-%m-%d %H:%M:%S'),
                 'entity': a.entity or guess_entity(a.text), 'topic': a.topic or guess_topic(a.text),
                 'text': a.text, 'layer': 'L1' if st == 'core' else 'L2', 'imp': 1.0 if st == 'core' else 0.5,
                 'emo': 0.0, 'prov': a.prov or '手动写入', 'src': 'fact-store', 'status': st,
                 'supersedes': a.supersedes or '', 'kind': kind}
    if kind == 'state':
        days = a.ttl_days or (14 if re.search(r'计划|这周|下周|打算', a.text) else 7)
        today = datetime.date.today()
        rec['valid_from'] = today.strftime('%Y-%m-%d')
        rec['valid_to'] = (today + datetime.timedelta(days=days)).strftime('%Y-%m-%d')
    rows.append(rec)
    save(rows)
    cmd_build()
    print('added', nid, st)

def cmd_retire(a):
    rows = load()
    hit = 0
    for r in rows:
        if r.get('id') == a.id:
            if (r.get('kind') or 'other') in PROTECTED:
                print('REFUSED 身份/关系/禁忌/暗号类不能由她退休，需主人确认')
                sys.exit(4)
            r['status'] = 'retired'
            r['retired_at'] = datetime.datetime.now().strftime('%Y-%m-%d %H:%M:%S')
            hit += 1
    save(rows)
    cmd_build()
    print('retired', hit)

def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest='cmd', required=True)
    sub.add_parser('migrate')
    sub.add_parser('build')
    a1 = sub.add_parser('add')
    a1.add_argument('--text', required=True)
    a1.add_argument('--entity', default='')
    a1.add_argument('--topic', default='')
    a1.add_argument('--status', default='')
    a1.add_argument('--prov', default='')
    a1.add_argument('--supersedes', default='')
    a1.add_argument('--kind', default='')
    a1.add_argument('--ttl-days', type=int, default=0)
    a2 = sub.add_parser('retire')
    a2.add_argument('--id', required=True)
    a = p.parse_args()
    {'migrate': cmd_migrate, 'build': cmd_build, 'add': lambda: cmd_add(a), 'retire': lambda: cmd_retire(a)}[a.cmd]()

if __name__ == '__main__':
    main()
