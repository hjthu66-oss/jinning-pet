# -*- coding: utf-8 -*-
"""memv2 索引安全构建 + 目录代际发布（2026-12-04 WB-R1 第二步）

设计要点（WB 裁决 Q2 / Q3）：
  1. 先写到 .staging-<ts>/，全部校验通过才"发布"；任何失败 → 清理 staging，CURRENT 不动。
  2. 发布 = 目录改名为 v<ts>/ → 再原子替换指针文件 CURRENT（写 CURRENT.tmp 再 os.replace）。
  3. 保留最近 KEEP 代，旧代不删光（至少留 2 份可回滚）。
  4. 不做增量、不动旧 legacy 文件（state/memv2.*），legacy 只作为首个 v 代的数据源。

用法：
  python memv2_build.py                 # 全量构建（10k 条，走 8088 嵌入）
  python memv2_build.py --limit 200     # 小样本（测试用）
  python memv2_build.py --fail-at 2     # 故障注入：第 2 批抛异常，验证"不发布"
  python memv2_build.py --status        # 只看指针与各代信息
环境变量：
  MEMV2_INDEX_ROOT  覆盖索引根目录（测试用，例如 D:\\_memv2-test\\index）
"""
import hashlib
import io
import json
import os
import shutil
import sys
import time

ROOT = r'D:\dsh-pet-tools'
sys.path.insert(0, ROOT)
import memv2  # noqa: E402  （复用 load_meta / embed / clean / DIM / BATCH / META_IN）

INDEX_ROOT = os.environ.get('MEMV2_INDEX_ROOT') or os.path.join(memv2.STATE, 'memv2-index')
CURRENT = os.path.join(INDEX_ROOT, 'CURRENT')
KEEP = 2
# 2026-12-04 Q3/Q5：增量参数与护栏（WB 裁决：新增 >3000 或占比 >60% → 降级全量；硬上限 5 万行）
MAX_ROWS = 50000
FULL_REBUILD_TRIGGER_ROWS = 3000
FULL_REBUILD_TRIGGER_RATIO = 0.60
# 2026-12-04 Q4：文件锁（WB：PID + 开始时间 + 任务名；存活且未超 30 分钟 → 跳过并告警；僵尸则接管）
LOCK_PATH = os.path.join(INDEX_ROOT, '.build.lock')
LOG_PATH = os.path.join(INDEX_ROOT, 'build.log')
LOCK_TIMEOUT_SEC = 1800


def pid_alive(pid):
    """Windows 上 os.kill(pid, 0) 对非子进程会抛 OSError(22)，改用 OpenProcess+GetExitCodeProcess。"""
    if not pid:
        return False
    try:
        import ctypes
        PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
        k32 = ctypes.windll.kernel32
        h = k32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, int(pid))
        if not h:
            return False
        code = ctypes.c_ulong()
        ok = k32.GetExitCodeProcess(h, ctypes.byref(code))
        k32.CloseHandle(h)
        return bool(ok) and code.value == 259  # STILL_ACTIVE
    except Exception:
        return False


def acquire_lock(task='memv2_build'):
    """返回 (ok, msg)。ok=False 表示"另有实例在跑"，调用方应跳过（不报错退出）。"""
    os.makedirs(INDEX_ROOT, exist_ok=True)
    now = time.time()
    if os.path.exists(LOCK_PATH):
        info = {}
        try:
            info = json.loads(io.open(LOCK_PATH, encoding='utf-8').read() or '{}')
        except Exception:
            pass
        pid = info.get('pid')
        started = float(info.get('start') or 0)
        alive = pid_alive(pid)
        age = now - started if started else 99999
        if alive and age < LOCK_TIMEOUT_SEC:
            log('WARN 已有构建在跑（pid=%s，任务=%s，已 %.0f 分钟）→ 本次跳过'
                % (pid, info.get('task'), age / 60.0))
            return False, 'busy'
        log('WARN 接管僵尸锁（pid=%s 存活=%s，已 %.0f 分钟）：%s'
            % (pid, alive, age / 60.0, '超 30 分钟' if alive else '进程已不存在'))
        try:
            os.remove(LOCK_PATH)
        except Exception:
            pass
    payload = {'pid': os.getpid(), 'start': now, 'task': task,
               'started_at': time.strftime('%Y-%m-%d %H:%M:%S')}
    try:
        fd = os.open(LOCK_PATH, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
        os.write(fd, json.dumps(payload, ensure_ascii=False).encode('utf-8'))
        os.close(fd)
        return True, 'ok'
    except FileExistsError:
        log('WARN 抢锁失败（并发写入），本次跳过')
        return False, 'busy'


def release_lock():
    try:
        info = json.loads(io.open(LOCK_PATH, encoding='utf-8').read() or '{}')
        if int(info.get('pid') or 0) == os.getpid():
            os.remove(LOCK_PATH)
    except Exception:
        pass


def text_hash(text):
    """内容指纹：清洗后文本的 sha256 前 16 hex（写进 meta 的 h 字段，用来判断"同一条是否被编辑过"）。"""
    return hashlib.sha256(memv2.clean(text).encode('utf-8')).hexdigest()[:16]


def load_current_vectors():
    """读当前指针代的 meta+vec，返回 (id → (内容指纹, 行号), np 数组)。没有可用代返回 ({}, None)。"""
    name, d = current_gen()
    if not name:
        return {}, None
    meta_p = os.path.join(d, 'memv2.meta.jsonl')
    vec_p = os.path.join(d, 'memv2.f32')
    if not (os.path.exists(meta_p) and os.path.exists(vec_p)):
        return {}, None
    import numpy as np
    rows = [json.loads(l) for l in io.open(meta_p, encoding='utf-8') if l.strip()]
    V = np.fromfile(vec_p, dtype=np.float32).reshape(-1, memv2.DIM)
    if len(rows) != V.shape[0]:
        log('WARN 当前代 meta=%d vec=%d 不一致，放弃复用（转全量）' % (len(rows), V.shape[0]))
        return {}, None
    idx = {}
    for i, r in enumerate(rows):
        rid = r.get('id')
        if not rid:
            continue
        h = r.get('h') or text_hash(r.get('text') or '')
        idx[rid] = (h, i)
    return idx, V


def log(msg):
    line = '[build %s] %s' % (time.strftime('%H:%M:%S'), msg)
    print(line, flush=True)
    try:
        with io.open(LOG_PATH, 'a', encoding='utf-8') as f:
            f.write(line + '\n')
    except Exception:
        pass


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def current_gen():
    """读指针 → 返回 (gen_name, gen_dir)；非法/缺失返回 (None, None)。"""
    try:
        name = io.open(CURRENT, encoding='utf-8').read().strip()
    except Exception:
        return None, None
    if not name:
        return None, None
    d = os.path.join(INDEX_ROOT, name)
    if not os.path.isdir(d):
        return None, None
    return name, d


def publish(staging, gen_name):
    """staging 目录改名成 v<ts>，再原子替换指针。返回 (ok, msg)。"""
    final = os.path.join(INDEX_ROOT, gen_name)
    if os.path.exists(final):
        return False, '目标代已存在：%s' % final
    os.replace(staging, final)  # 同盘 rename
    tmp_ptr = CURRENT + '.tmp'
    with io.open(tmp_ptr, 'w', encoding='utf-8') as f:
        f.write(gen_name + '\n')
        f.flush()
        os.fsync(f.fileno())
    ok = True
    try:
        os.replace(tmp_ptr, CURRENT)
    except Exception as e:  # 指针替换失败：回退（删掉刚发布目录，避免"孤儿代"）
        ok = False
        msg = '指针替换失败：%r；已保留旧指针，删除孤儿代' % (e,)
        shutil.rmtree(final, ignore_errors=True)
        return False, msg
    return ok, 'published %s' % gen_name


def prune():
    """保留最近 KEEP 代（按目录名里的时间戳排序），旧的删掉。"""
    gens = []
    for n in os.listdir(INDEX_ROOT):
        d = os.path.join(INDEX_ROOT, n)
        if n.startswith('v') and os.path.isdir(d):
            gens.append(n)
    gens.sort()
    cur, _ = current_gen()
    drop = [g for g in gens[:-KEEP] if g != cur] if len(gens) > KEEP else []
    for g in drop:
        shutil.rmtree(os.path.join(INDEX_ROOT, g), ignore_errors=True)
    return drop


def build(limit=None, fail_at=None, full=False):
    os.makedirs(INDEX_ROOT, exist_ok=True)
    ts = time.strftime('%Y%m%d-%H%M%S')
    gen_name = 'v' + ts
    # 同秒并发时避免撞名（Q4 演练暴露：两个构建在同一秒生成同名代）
    if os.path.exists(os.path.join(INDEX_ROOT, gen_name)):
        gen_name = gen_name + '-' + str(os.getpid() % 997)
    staging = os.path.join(INDEX_ROOT, '.staging-' + ts)
    os.makedirs(staging, exist_ok=True)
    t0 = time.time()
    ok, _msg = acquire_lock()
    if not ok:
        shutil.rmtree(staging, ignore_errors=True)
        return 4
    try:
        rows = memv2.load_meta()
        if limit:
            rows = rows[-int(limit):]
        if len(rows) > MAX_ROWS:
            log('ERROR 待入库 %d 条 > 硬上限 %d，拒绝构建（只告警，不静默截断）' % (len(rows), MAX_ROWS))
            release_lock()
            return 3
        log('来源 %s → 待建 %d 条；staging=%s' % (memv2.META_IN, len(rows), staging))
        if not rows:
            raise RuntimeError('没有可入库的行')
        import numpy as np
        idx, V = ({}, None) if full else load_current_vectors()
        reuse = 0
        vecs = [None] * len(rows)
        pending = []
        for pos, r in enumerate(rows):
            rid = r.get('id')
            h = text_hash(r.get('text') or '')
            hit = idx.get(rid) if rid else None
            if hit and V is not None and hit[0] == h:
                vecs[pos] = V[hit[1]].copy()
                reuse += 1
            else:
                pending.append(pos)
        new_n = len(pending)
        ratio = (new_n / float(len(rows))) if rows else 0.0
        if not full and new_n > FULL_REBUILD_TRIGGER_ROWS:
            # 2026-12-04 WB 裁决 Q7：新增超过 3,000 → 拒绝构建（要人工确认后再全量），不自动跑
            log('ERROR 新增 %d 条 > 触发阈值 %d，拒绝增量构建（请人工确认后跑 --full）'
                % (new_n, FULL_REBUILD_TRIGGER_ROWS))
            release_lock()
            return 5
        if not full and ratio > FULL_REBUILD_TRIGGER_RATIO:
            log('WARN 新增占比 %.1f%% > %.0f%% → 降级全量重建' % (ratio * 100, FULL_REBUILD_TRIGGER_RATIO * 100))
            full = True
            reuse = 0
            vecs = [None] * len(rows)
            pending = list(range(len(rows)))
            new_n = len(rows)
        log('增量：复用 %d 条，新嵌入 %d 条（新占比 %.1f%%）%s'
            % (reuse, new_n, (new_n / float(len(rows)) * 100 if rows else 0), '，全量' if full else ''))
        embeds = 0
        for b in range(0, len(pending), memv2.BATCH):
            if fail_at is not None and (b // memv2.BATCH) + 1 == int(fail_at):
                raise RuntimeError('probe: 故障注入，第 %d 批失败' % fail_at)
            poss = pending[b:b + memv2.BATCH]
            texts = [memv2.clean(rows[p].get('text')) for p in poss]
            out = memv2.embed(texts)
            if len(out) != len(poss):
                raise RuntimeError('嵌入返回 %d 条 != 请求 %d 条' % (len(out), len(poss)))
            for p, v in zip(poss, out):
                vecs[p] = v
            embeds += len(poss)
            if (b // memv2.BATCH) % 20 == 0:
                log('嵌入 %d/%d  %.1fs' % (min(b + memv2.BATCH, len(pending)), len(pending), time.time() - t0))
        n = len(vecs)
        if n != len(rows):
            raise RuntimeError('向量 %d != 行 %d' % (n, len(rows)))
        if n * memv2.DIM * 4 != sum(len(v) for v in vecs) * 4:
            raise RuntimeError('向量维度异常')
        meta_p = os.path.join(staging, 'memv2.meta.jsonl')
        vec_p = os.path.join(staging, 'memv2.f32')
        np.asarray(vecs, dtype=np.float32).tofile(vec_p)
        with io.open(meta_p, 'w', encoding='utf-8') as f:
            for r in rows:
                keep = {k: r.get(k) for k in ('src', 'chat', 'role', 'ts', 'text', 'id', 'who')}
                keep['h'] = text_hash(r.get('text') or '')   # Q3：内容指纹，供下次增量判断"是否被编辑"
                f.write(json.dumps(keep, ensure_ascii=False) + '\n')
        # 落盘后再从磁盘复核一遍（不信内存）
        lines = sum(1 for l in io.open(meta_p, encoding='utf-8') if l.strip())
        vrows = os.path.getsize(vec_p) // (memv2.DIM * 4)
        if lines != n or vrows != n:
            raise RuntimeError('落盘校验失败：meta=%d vec=%d 期望 %d' % (lines, vrows, n))
        info = {
            'gen': gen_name, 'built_at': time.strftime('%Y-%m-%d %H:%M:%S'),
            'rows': n, 'dim': memv2.DIM, 'vec_bytes': os.path.getsize(vec_p),
            'meta_bytes': os.path.getsize(meta_p),
            'vec_sha256': sha256_file(vec_p), 'meta_sha256': sha256_file(meta_p),
            'source': memv2.META_IN, 'source_lines': None, 'limit': limit,
            'build_seconds': round(time.time() - t0, 1),
            'mode': 'full' if full else 'incremental', 'reused_rows': reuse, 'embedded_rows': new_n,
        }
        with io.open(os.path.join(staging, 'info.json'), 'w', encoding='utf-8') as f:
            json.dump(info, f, ensure_ascii=False, indent=2)
        ok, msg = publish(staging, gen_name)
        if not ok:
            raise RuntimeError(msg)
        dropped = prune()
        log('完成：%d 条，%.1fs，%s（清理旧代：%s）' % (n, time.time() - t0, msg, dropped or '无'))
        release_lock()
        return 0
    except Exception as e:
        log('构建失败，未发布：%r' % (e,))
        shutil.rmtree(staging, ignore_errors=True)
        release_lock()
        return 2


def show_status():
    cur, d = current_gen()
    print('INDEX_ROOT =', INDEX_ROOT, '(exists=%s)' % os.path.isdir(INDEX_ROOT))
    print('CURRENT    =', cur or '(无指针，serve 会回落 legacy)')
    if d:
        info_p = os.path.join(d, 'info.json')
        if os.path.exists(info_p):
            print('info.json  =', io.open(info_p, encoding='utf-8').read().strip()[:600])
    if os.path.isdir(INDEX_ROOT):
        for n in sorted(os.listdir(INDEX_ROOT)):
            p = os.path.join(INDEX_ROOT, n)
            if n.startswith('v') and os.path.isdir(p):
                print('  %-18s %s' % (n, ' <- CURRENT' if n == cur else ''))


if __name__ == '__main__':
    args = sys.argv[1:]
    if '--status' in args:
        show_status()
        sys.exit(0)
    lim = None
    if '--limit' in args:
        lim = int(args[args.index('--limit') + 1])
    fail = None
    if '--fail-at' in args:
        fail = int(args[args.index('--fail-at') + 1])
    sys.exit(build(limit=lim, fail_at=fail, full=('--full' in args)))
