import json
import os
import sys
import time
import urllib.parse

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
OUT = os.path.join(BASE, "douyin-list.json")

kw = sys.argv[1] if len(sys.argv) > 1 else "大肥鱼"
url = "https://www.douyin.com/search/" + urllib.parse.quote(kw) + "?type=video"

with sync_playwright() as p:
    kill_stale_browsers(PROFILE, wait_s=1.5)
    ctx = p.chromium.launch_persistent_context(
        PROFILE, channel="msedge", headless=False,
        viewport={"width": 1280, "height": 900},
        args=["--disable-blink-features=AutomationControlled", "--window-position=-3200,-3200"],
    )
    page = ctx.pages[0] if ctx.pages else ctx.new_page()
    page.goto(url, timeout=60000, wait_until="domcontentloaded")
    time.sleep(10)

    # 检测验证码
    try:
        body = page.inner_text("body")[:200]
    except Exception:
        body = ""
    if "拖动" in body or "验证" in body or "滑动" in body:
        print("CAPTCHA 出现:", body.replace("\n", " ")[:120])
        page.screenshot(path=os.path.join(BASE, "_shots", "douyin-captcha.png"))
        ctx.close()
        sys.exit(2)

    for _ in range(4):
        page.mouse.wheel(0, 900)
        time.sleep(2)

    items = page.evaluate("""() => {
        const out = [];
        document.querySelectorAll('a[href*="/video/"]').forEach(a => {
            const t = (a.innerText || '').trim().replace(/\\s+/g, ' ');
            const href = a.href;
            if (href && t.length > 4) out.push({title: t.slice(0, 80), url: href});
        });
        // 去重
        const seen = new Set();
        return out.filter(x => { if (seen.has(x.url)) return false; seen.add(x.url); return true; }).slice(0, 12);
    }""")
    print("ITEMS", len(items))
    for i, it in enumerate(items):
        print("%d. %s\n   %s" % (i + 1, it["title"], it["url"]))
    with open(OUT, "w", encoding="utf-8") as f:
        json.dump(items, f, ensure_ascii=False, indent=1)
    page.screenshot(path=os.path.join(BASE, "_shots", "douyin-search.png"))
    ctx.close()
