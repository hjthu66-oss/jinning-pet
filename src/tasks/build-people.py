# -*- coding: utf-8 -*-
# 生成 memory-people.md：好友 + 群里活跃的人（只读，不写她的话）
import json, urllib.request, re, io, time, glob, datetime
cfg = json.load(open('qq-config.json', encoding='utf-8-sig'))
if isinstance(cfg, list): cfg = cfg[0]
BASE = f"http://{cfg['host']}:{cfg['port']}"
H = {'Authorization': 'Bearer ' + cfg['token'], 'Content-Type': 'application/json'}

def api(name, body=None):
    req = urllib.request.Request(f"{BASE}/{name}", data=json.dumps(body or {}).encode(), headers=H)
    return json.load(urllib.request.urlopen(req, timeout=25)).get('data')

friends = api('get_friend_list') or []
groups = api('get_group_list') or []
now = time.time()
lines_f, lines_g = [], []
for f in friends:
    lines_f.append((f.get('nickname') or '?', f.get('remark') or '', 0))

# 群：取成员数最多的 3 个
groups = sorted(groups, key=lambda g: -(g.get('member_count') or 0))[:3]
seen = set()
for g in groups:
    try:
        mem = api('get_group_member_list', {'group_id': g['group_id']}) or []
    except Exception:
        continue
    gname = g.get('group_name') or str(g['group_id'])
    act = [m for m in mem if (m.get('last_sent_time') or 0) > now - 30*86400 and str(m.get('user_id')) != str(cfg.get('self_id', ''))]
    act.sort(key=lambda m: -(m.get('last_sent_time') or 0))
    for m in act[:12]:
        uid = str(m.get('user_id'))
        if uid in seen: continue
        seen.add(uid)
        nm = (m.get('card') or m.get('nickname') or '').strip('\u200b\ufeff\u3164\u2060 \t')
        if not nm or len(nm) < 1 or not re.search(r'[\w\u4e00-\u9fa5]', nm): continue
        t = datetime.datetime.fromtimestamp(m.get('last_sent_time') or now).strftime('%m-%d')
        lines_g.append((nm, gname, t))

out = ['# 她认识的人（自动生成，只读）', '', f'生成时间：{datetime.datetime.now():%Y-%m-%d %H:%M}', '']
out.append('## 好友')
for nm, rm, _ in lines_f:
    out.append(f'- {nm}' + (f'（{rm}）' if rm and rm != nm else ''))
out.append('')
out.append('## 群里常说话的人（近 30 天，按最近发言）')
for nm, gname, t in lines_g:
    out.append(f'- {nm}｜在「{gname}」｜最近 {t}')
io.open('memory-people.md', 'w', encoding='utf-8').write('\n'.join(out) + '\n')
print('friends=', len(lines_f), 'group_people=', len(lines_g), 'bytes=', len('\n'.join(out)))
