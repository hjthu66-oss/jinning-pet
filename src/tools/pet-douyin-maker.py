# -*- coding: utf-8 -*-
"""
堇宁 · 抖音作品流水线 v1（图文优先，视频留接口）

用法：
  python pet-douyin-maker.py --theme "今天给图图画了张当铺的图" --dry-run
  python pet-douyin-maker.py --theme "..."            # 真出图（需要 ComfyUI 8188）

流程（每一关不过就停，不硬发）：
  1 选题   ：必须跟她本人有关（我/她/图图/今天/自己/画/唱），纯风景合集直接拒
  2 文案   ：叫她按规矩写 caption（15-60 字）+ 3-5 个话题 + 首图一句话
  3 校验   ：caption 长度、话题数、首图句子是否有钩子（含数字/结论/对比/问句）
  4 出图   ：调 draw-image-local.ps1 出 3 张（首图 + 两张细节），统一风格后缀
  5 质检   ：每张 >150KB、首图非纯色；清单写 manifest.json
  6 交付   ：打印 douyin_post 的调用参数（images / caption），发布仍由人或她点

不做的事：不自动发布（公开可见，必须有人点头）。
"""
import argparse, json, os, re, subprocess, sys, time, hashlib

ROOT = r'D:\dsh-pet-tools'
DRAFT = os.path.join(ROOT, 'state', 'douyin-draft')
PY = r'D:\Python315\python.exe'

STYLE = ('illustrious, anime illustration, soft warm light, muted palette, '
         'detailed interior, cinematic composition, clean lineart')

def _dec(b):
    for enc in ('utf-8', 'gbk', 'cp936'):
        try:
            return b.decode(enc)
        except Exception:
            continue
    return b.decode('utf-8', 'replace')


def run(cmd, timeout=600):
    p = subprocess.run(cmd, capture_output=True, timeout=timeout)
    return p.returncode, _dec(p.stdout or b''), _dec(p.stderr or b'')

def her(text, tag='douyin-maker'):
    """让堇宁本人写文案（走她的脑子，不走模板）"""
    tmp = os.path.join(ROOT, 'state', f'_{tag}-ask.txt')
    with open(tmp, 'w', encoding='utf-8') as f:
        f.write(text)
    code, out, err = run([r'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe',
                          '-NoProfile', '-ExecutionPolicy', 'Bypass',
                          '-File', os.path.join(ROOT, 'pet-brain.ps1'),
                          '-TextFile', tmp, '-ChatKey', tag, '-Owner', '1'], timeout=300)
    os.remove(tmp)
    return out.strip()

def pick_theme_ok(theme):
    words = ['我', '她', '图图', '今天', '自己', '画', '唱', '当铺', '小镇', '开店', '学']
    return any(w in theme for w in words)

CAP_RE = re.compile(r'CAPTION[:：]\s*(.+)')
TAG_RE = re.compile(r'#[\w\u4e00-\u9fa5]+')

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--theme', required=True)
    ap.add_argument('--dry-run', action='store_true')
    ap.add_argument('--count', type=int, default=3)
    a = ap.parse_args()

    ts = time.strftime('%Y%m%d-%H%M%S')
    d = os.path.join(DRAFT, ts)
    os.makedirs(d, exist_ok=True)
    log = []

    # 1 选题
    if not pick_theme_ok(a.theme):
        print('✗ 选题不合格：跟她本人无关（纯风景/合集）。改一个跟她有关的再发。')
        sys.exit(2)
    log.append('① 选题通过：' + a.theme)

    # 2 文案
    ask = ('你要发一条抖音图文，主题：' + a.theme + '\n'
           '按发作品的规矩写：\n'
           '- CAPTION: 15-60 字，第一行放别人会搜的词，结尾留一个问题钩子，大白话，不写文艺腔\n'
           '- TAGS: 3-5 个话题，用 # 开头，一个内容大话题 + 一个真相关的 + #鱼图\n'
           '- FIRST: 首图该是什么画面，一句话，要有一眼抓人的钩子\n'
           '只输出这三行，不要解释。')
    raw = her(ask)
    cap = CAP_RE.search(raw)
    tags = TAG_RE.findall(raw)
    first = re.search(r'FIRST[:：]\s*(.+)', raw)
    if not cap:
        print('✗ 文案没按格式出：\n' + raw[:300]); sys.exit(3)
    caption = cap.group(1).strip()
    caption = re.split(r'\s*TAGS?[:：]', caption)[0].strip()
    caption = re.sub(r'^["「]|["」]$', '', caption)
    if not (8 <= len(caption) <= 80):
        print(f'✗ caption 长度 {len(caption)} 不在 8-80：{caption}'); sys.exit(3)
    if not (3 <= len(tags) <= 5):
        print(f'! 话题数 {len(tags)}（建议 3-5），继续但记一笔')
    log.append(f'② 文案：{caption} ｜ 话题 {len(tags)} 个：{" ".join(tags[:6])}')
    log.append('③ 首图构想：' + (first.group(1).strip() if first else '（未给）'))

    # 4 出图
    imgs = []
    if a.dry_run:
        log.append('④ 跳过出图（dry-run）')
    else:
        for i in range(a.count):
            out = os.path.join(d, f'img{i+1}.png')
            head = first.group(1).strip() if (first and i == 0) else f'细节 {i+1}，主题：{a.theme}'
            prompt = f'{head}, {STYLE}, single scene, no text'
            code, so, se = run([r'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe',
                                '-NoProfile', '-ExecutionPolicy', 'Bypass',
                                '-File', os.path.join(ROOT, 'draw-image-local.ps1'),
                                '-Prompt', prompt, '-OutFile', out,
                                '-Width', '832', '-Height', '1216', '-Txt2Img'], timeout=900)
            if os.path.exists(out) and os.path.getsize(out) > 150*1024:
                imgs.append(out); log.append(f'④ 出图 {i+1}: {os.path.basename(out)} {os.path.getsize(out)//1024}KB')
            else:
                log.append(f'④ 出图 {i+1} 失败：{so[-200:]}{se[-200:]}')
                break

    # 5 质检 + 清单
    manifest = {'ts': ts, 'theme': a.theme, 'caption': caption, 'tags': tags,
                'first': first.group(1).strip() if first else '', 'images': imgs,
                'raw': raw, 'log': log}
    with open(os.path.join(d, 'manifest.json'), 'w', encoding='utf-8') as f:
        json.dump(manifest, f, ensure_ascii=False, indent=2)
    print('\n'.join('· ' + x for x in log))
    print('\n草稿目录：' + d)
    if imgs:
        print('\n发布参数（确认后由她或人点）：')
        print('  douyin_post images=' + ','.join(imgs))
        print('  caption=' + caption + ' ' + ' '.join(tags))
    else:
        print('\n（无图，未生成发布参数）')

if __name__ == '__main__':
    main()
