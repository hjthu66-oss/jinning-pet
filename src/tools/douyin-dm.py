import json
import os
import sys
import time

from playwright.sync_api import sync_playwright

import atexit
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from dy_lock import DyBrowserLock, kill_stale_browsers
_browser_lock = DyBrowserLock()
if not _browser_lock.ok:
    print("BUSY")
    sys.exit(3)
atexit.register(_browser_lock.release)

BASE = r"D:\dsh-pet-tools"
PROFILE = os.path.join(BASE, "douyin-profile")
FRIEND = "图图"
SHOTS = os.path.join(BASE, "_shots")

# 参数：视频链接 + 标题（可选）
arg1 = sys.argv[1] if len(sys.argv) > 1 else ""
url = arg1 if arg1.startswith("http") else ""
title = sys.argv[2] if len(sys.argv) > 2 else ""
if (not url) and os.path.exists(os.path.join(BASE, "douyin-list.json")):
    lst = json.load(open(os.path.join(BASE, "douyin-list.json"), encoding="utf-8-sig"))
    idx = 0
    if arg1.isdigit():
        idx = max(0, int(arg1) - 1)
        if idx >= len(lst):
            idx = 0
    url = lst[idx]["url"]
    title = lst[idx]["title"]

custom_msg = sys.argv[3] if len(sys.argv) > 3 else ""
if custom_msg:
    msg = custom_msg + "\n" + url
else:
    msg = ("给你看这个：" + title[:40] + "\n" + url) if title else ("给你看这个：" + url)
print("要发的消息:", msg.replace("\n", " | ")[:120])

with sync_playwright() as p:
    kill_stale_browsers(PROFILE, wait_s=1.5)
    ctx = p.chromium.launch_persistent_context(
        PROFILE, channel="msedge", headless=False,
        viewport={"width": 1280, "height": 900},
        args=["--disable-blink-features=AutomationControlled", "--window-position=-3200,-3200"],
    )
    page = ctx.pages[0] if ctx.pages else ctx.new_page()
    page.goto("https://www.douyin.com/chat", timeout=60000, wait_until="domcontentloaded")
    time.sleep(10)

    # 点好友"图图"
    ok = False
    try:
        rect = page.evaluate("""(name) => {
            const els = Array.from(document.querySelectorAll('*')).filter(e => (e.innerText||'').trim() === name && e.children.length === 0);
            for (const e of els) {
                const r = e.getBoundingClientRect();
                if (r.width > 10 && r.height > 10) return [r.x, r.y, r.width, r.height];
            }
            return null;
        }""", FRIEND)
        print("好友位置:", rect)
        if rect:
            page.mouse.click(rect[0] + rect[2] / 2, rect[1] + rect[3] / 2)
            ok = True
    except Exception as e:
        print("点好友失败:", str(e)[:120])
    time.sleep(5)
    page.screenshot(path=os.path.join(SHOTS, "dy-dm1.png"))

    # 找输入框
    inp = page.evaluate("""() => {
        const cands = Array.from(document.querySelectorAll('textarea, [contenteditable=true], input[type=text]'));
        const list = [];
        for (const e of cands) {
            const r = e.getBoundingClientRect();
            if (r.width > 100 && r.height > 15 && r.y > 500 && r.x > 300) list.push([r.x, r.y, r.width, r.height, e.tagName]);
        }
        return list.length ? list[0] : null;
    }""")
    print("输入框:", inp)
    if not inp:
        print("找不到输入框")
        page.screenshot(path=os.path.join(SHOTS, "dy-dm-fail.png"))
        ctx.close()
        sys.exit(1)

    page.mouse.click(inp[0] + 20, inp[1] + inp[3] / 2)
    time.sleep(1)
    page.keyboard.type(msg, delay=15)
    time.sleep(1)
    page.screenshot(path=os.path.join(SHOTS, "dy-dm2.png"))

    # 发送：回车优先
    page.keyboard.press("Enter")
    time.sleep(4)
    page.screenshot(path=os.path.join(SHOTS, "dy-dm3.png"))
    # 检查对话框里是否出现消息
    body = ""
    try:
        body = page.inner_text("body")
    except Exception:
        pass
    sent = ("给你看这个" in body) or ("douyin.com/video" in body)
    print("发送结果:", sent)
    ctx.close()
