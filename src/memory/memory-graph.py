# -*- coding: utf-8 -*-
r"""
memory-graph.py —— 把记忆压成一张「人和事的关系图」。

节点：
  人 —— 记忆里的 who（图图、河下心、金昌银木…）
  事 —— 关键词（吃、睡、游戏、考试、画图…）
边：
  人-事 —— 这个人的记忆里提到过这件事（权重 = 次数）
  人-人 —— 某人的记忆里提到了另一个人（权重 = 次数）

用法：
  python memory-graph.py                # 生成 memory-map\memory-graph.json
  python memory-graph.py --min-w 2      # 只保留权重 >=2 的边
  python memory-graph.py --stats        # 只看统计，不写文件
"""
import argparse
import io
import json
import os
import re
from collections import Counter, defaultdict

ROOT = r'D:\dsh-pet-tools'
META = os.path.join(ROOT, 'state', 'memory-vectors.meta.jsonl')
PEOPLE = os.path.join(ROOT, 'people.json')
INTEREST = os.path.join(ROOT, 'interest.json')
OUT = os.path.join(ROOT, 'memory-map', 'memory-graph.json')

# 人和事的词表：事件类关键词（不追求全，够画出结构就行）
TOPICS = [
    '吃', '饭', '睡', '困', '熬夜', '咖啡', '茶', '酒',
    '游戏', '原神', '星穹', '明日方舟', '打游戏',
    '工作', '上班', '加班', '开会', '老板', '同事',
    '学习', '考试', '上课', '作业', '毕业', '学校', '大学',
    '天气', '下雨', '雪', '冷', '热',
    '猫', '狗', '海豹', '玩偶', '表情包',
    '电脑', '显卡', '代码', '脚本', 'bug', '工具',
    '画画', '画图', '语音', '唱歌', '视频', 'B站', '微博', '贴吧', '抖音',
    '音乐', '电影', '番', '动漫',
    '钱', '买东西', '快递', '礼物', '生日', '纪念日',
    '家', '房间', '床', '桌子', '窗',
    '开心', '生气', '难过', '委屈', '想他', '撒娇',
]


def load_jsonl(path):
    out = []
    if not os.path.exists(path):
        return out
    with io.open(path, encoding='utf-8') as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                out.append(json.loads(line))
            except Exception:
                continue
    return out


def known_names():
    """people.json 里所有出现过的名字（去重、去掉太短的）。"""
    names = {}
    try:
        ppl = json.load(io.open(PEOPLE, encoding='utf-8-sig'))
    except Exception:
        ppl = {}
    for k, v in (ppl or {}).items():
        nm = (v.get('name') or k).split('#')[0].strip()
        if 2 <= len(nm) <= 12:
            names[nm] = names.get(nm, 0) + (v.get('count') or 1)
    # 固定几个重要的
    for extra in ('图图', '鱼图'):
        names.setdefault(extra, 1)
    return names


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--min-w', type=int, default=2)
    ap.add_argument('--max-nodes', type=int, default=90)
    ap.add_argument('--stats', action='store_true')
    a = ap.parse_args()

    rows = load_jsonl(META)
    names = known_names()
    name_list = [n for n, _ in sorted(names.items(), key=lambda x: -x[1]) if n not in ('鱼图',)]

    person = defaultdict(int)          # who -> 记忆条数
    pe = Counter()                     # (person, topic)
    pp = Counter()                     # (personA, personB)
    samples = defaultdict(list)        # who -> 代表记忆

    for r in rows:
        text = (r.get('text') or '').strip()
        who = (r.get('who') or '').strip()
        if not text or len(text) < 6:
            continue
        if text.startswith('【内部】') or text.startswith('【系统'):
            continue
        if who and who != '鱼图':
            person[who] += 1
            if len(samples[who]) < 3:
                samples[who].append(text[:60])

        # 人-事
        if who and who != '鱼图':
            for t in TOPICS:
                if t in text:
                    pe[(who, t)] += 1
        # 人-人（记忆里提到的别的名字）
        if who and who != '鱼图':
            for nm in name_list:
                if nm == who or len(nm) < 2:
                    continue
                if nm in text:
                    key = tuple(sorted((who, nm)))
                    pp[key] += 1

    # 取人节点：按记忆条数，最多 20 个
    top_people = [p for p, _ in sorted(person.items(), key=lambda x: -x[1])][:20]
    # 取事节点：按出现次数，最多 max_nodes - 人数
    topic_cnt = Counter()
    for (p, t), w in pe.items():
        if p in top_people:
            topic_cnt[t] += w
    top_topics = [t for t, _ in sorted(topic_cnt.items(), key=lambda x: -x[1])][:max(10, a.max_nodes - len(top_people))]

    edges = []
    for (p, t), w in pe.items():
        if p in top_people and t in top_topics and w >= a.min_w:
            edges.append({'s': 'p:' + p, 't': 't:' + t, 'w': w, 'kind': 'person-topic'})
    for (pa, pb), w in pp.items():
        if pa in top_people and pb in top_people and w >= a.min_w:
            edges.append({'s': 'p:' + pa, 't': 'p:' + pb, 'w': w, 'kind': 'person-person'})

    # 只留真有连线的事节点（孤零零飘着的那几个没有信息量）
    linked_topics = set()
    for e in edges:
        if e['s'].startswith('t:'):
            linked_topics.add(e['s'][2:])
        if e['t'].startswith('t:'):
            linked_topics.add(e['t'][2:])

    nodes = []
    for p in top_people:
        nodes.append({'id': 'p:' + p, 'label': p, 'kind': 'person', 'count': person[p], 'samples': samples[p]})
    for t in top_topics:
        if t in linked_topics:
            nodes.append({'id': 't:' + t, 'label': t, 'kind': 'topic', 'count': topic_cnt[t]})

    data = {
        'builtAt': __import__('datetime').datetime.now().strftime('%Y-%m-%d %H:%M'),
        'totalMemories': len(rows),
        'nodes': nodes,
        'edges': edges,
    }

    if a.stats:
        print('记忆条数', len(rows))
        print('人节点', len(top_people), '事节点', len(top_topics), '边', len(edges))
        print('人 top10:', ', '.join('%s(%d)' % (p, person[p]) for p in top_people[:10]))
        print('事 top12:', ', '.join('%s(%d)' % (t, topic_cnt[t]) for t in top_topics[:12]))
        return

    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with io.open(OUT, 'w', encoding='utf-8') as f:
        json.dump(data, f, ensure_ascii=False, separators=(',', ':'))
    # 同时写一份 .js（file:// 下 fetch 会被浏览器拦，用 script 标签加载）
    JSOUT = os.path.join(ROOT, 'memory-map', 'memory-graph.js')
    with io.open(JSOUT, 'w', encoding='utf-8') as f:
        f.write('window.MEMORY_GRAPH = ')
        json.dump(data, f, ensure_ascii=False, separators=(',', ':'))
        f.write(';')
    print('OK', OUT, len(nodes), 'nodes /', len(edges), 'edges', os.path.getsize(OUT), 'B')


if __name__ == '__main__':
    main()
