#!/usr/bin/env python3
"""UI-/Mobile-Check für den LifeOS-LXC (Playwright, Chromium).

Prüft die Anmeldeseite (/login.php) und nach echtem Login die App-Startseite
bei 320–430 px auf horizontales Scrollen, Überläufer und Input-Schriftgrößen
(iOS-Auto-Zoom). Zugangsdaten kommen aus der Umgebung:
    LIFEOS_URL=http://<ip>:8080 LIFEOS_ADMIN_USER=admin LIFEOS_ADMIN_PW=... python3 harness/ui_check.py
"""
import json
import os
import sys
from playwright.sync_api import sync_playwright

BASE = os.environ.get("LIFEOS_URL", "http://10.120.1.117:8080").rstrip("/")
ADMIN_USER = os.environ.get("LIFEOS_ADMIN_USER", "admin")
ADMIN_PW = os.environ.get("LIFEOS_ADMIN_PW", "")
WIDTHS = [320, 360, 375, 390, 414, 430]

METRICS_JS = r"""
() => {
  const vw = window.innerWidth;
  const doc = document.documentElement;
  const body = document.body;
  const visibleInputs = [];
  for (const el of document.querySelectorAll('input, select, textarea')) {
    const r = el.getBoundingClientRect();
    const cs = getComputedStyle(el);
    const type = (el.getAttribute('type') || '').toLowerCase();
    if (r.width > 0 && r.height > 0 && cs.visibility !== 'hidden' && cs.display !== 'none' && type !== 'hidden') {
      visibleInputs.push({tag: el.tagName.toLowerCase(), id: el.id || '', type, fontSize: parseFloat(cs.fontSize)});
    }
  }
  const offenders = [];
  for (const el of document.querySelectorAll('body *')) {
    const cs = getComputedStyle(el);
    if (cs.display === 'none' || cs.visibility === 'hidden') continue;
    const r = el.getBoundingClientRect();
    if (r.width > 0 && (r.right > vw + 0.5 || r.left < -0.5)) {
      // Ignoriere Elemente in gewollten horizontalen Scrollern
      let p = el.parentElement, inScroller = false;
      while (p && p !== document.body) {
        const pcs = getComputedStyle(p);
        if (['auto', 'scroll'].includes(pcs.overflowX)) { inScroller = true; break; }
        p = p.parentElement;
      }
      if (!inScroller) offenders.push({tag: el.tagName.toLowerCase(), id: el.id || '', cls: String(el.className || '').slice(0, 60), right: Math.round(r.right), left: Math.round(r.left)});
    }
  }
  window.scrollTo(200, 0);
  return {
    vw,
    docScrollWidth: doc.scrollWidth,
    bodyScrollWidth: body.scrollWidth,
    scrollXAfter: window.scrollX,
    htmlOverflowX: getComputedStyle(doc).overflowX,
    bodyOverscrollX: getComputedStyle(body).overscrollBehaviorX,
    inputs: visibleInputs,
    offenders: offenders.slice(0, 8),
  };
}
"""

def measure(page, url, label, shot_prefix=None):
    page.goto(url, wait_until="domcontentloaded", timeout=30000)
    page.wait_for_timeout(700)
    m = page.evaluate(METRICS_JS)
    problems = []
    if m["docScrollWidth"] > m["vw"]:
        problems.append(f"documentElement.scrollWidth {m['docScrollWidth']} > {m['vw']}")
    if m["bodyScrollWidth"] > m["vw"]:
        problems.append(f"body.scrollWidth {m['bodyScrollWidth']} > {m['vw']}")
    if m["scrollXAfter"] != 0:
        problems.append(f"scrollX nach scrollTo(200,0) = {m['scrollXAfter']}")
    if m["offenders"]:
        problems.append(f"Überläufer: {m['offenders']}")
    small_inputs = [i for i in m["inputs"] if i["fontSize"] < 16]
    if shot_prefix:
        page.screenshot(path=f"/tmp/{shot_prefix}.png", full_page=False)
    return {"label": label, "url": url, "problems": problems, "metrics": m, "small_inputs": small_inputs}

def main():
    results = []
    failed = False
    login_ok = None
    login_info = {}
    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)
        for w in WIDTHS:
            ctx = browser.new_context(
                viewport={"width": w, "height": 800},
                is_mobile=True,
                has_touch=True,
                device_scale_factor=3,
                user_agent="Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148",
            )
            page = ctx.new_page()
            shot = "lifeos" if w in (320, 390) else None
            r = measure(page, f"{BASE}/login.php", f"login@{w}",
                        f"{shot}-login-{w}" if shot else None)
            results.append(r)
            if r["problems"]:
                failed = True

            if ADMIN_PW:
                try:
                    page.fill("#username", ADMIN_USER)
                    page.fill("#password", ADMIN_PW)
                    page.click("button[type=submit]")
                    page.wait_for_url(lambda u: "/login.php" not in u, timeout=20000)
                    page.wait_for_timeout(1200)
                    r2 = measure(page, f"{BASE}/", f"app@{w}",
                                 f"{shot}-app-{w}" if shot else None)
                    results.append(r2)
                    if r2["problems"]:
                        failed = True
                    if w == 390:
                        login_ok = True
                        login_info = {"url_after": page.url, "title": page.title(),
                                      "body_head": page.inner_text("body")[:300]}
                except Exception as e:  # noqa: BLE001
                    login_ok = False
                    login_info = {"error": str(e)}
                    failed = True
                    r2 = {"label": f"app@{w}", "url": f"{BASE}/", "problems": [f"Login fehlgeschlagen: {e}"],
                          "metrics": {"vw": w, "docScrollWidth": -1, "bodyScrollWidth": -1,
                                      "scrollXAfter": -1, "htmlOverflowX": "?", "bodyOverscrollX": "?",
                                      "inputs": [], "offenders": []}, "small_inputs": []}
                    results.append(r2)
            ctx.close()
        browser.close()

    for r in results:
        m = r["metrics"]
        status = "OK" if not r["problems"] else "FAIL"
        print(f"[{status}] {r['label']}: vw={m['vw']} doc={m['docScrollWidth']} body={m['bodyScrollWidth']} "
              f"scrollX={m['scrollXAfter']} inputs={[(i['tag'], i['type'], i['fontSize']) for i in m['inputs']]} "
              f"overflowX={m['htmlOverflowX']} overscrollX={m['bodyOverscrollX']}")
        if r["small_inputs"]:
            print(f"       Hinweis (Upstream-CSS, iOS-Zoom): Inputs < 16px: {r['small_inputs']}")
        if r["problems"]:
            print(f"       Probleme: {r['problems']}")
    print(json.dumps({"login_ok": login_ok, "login": login_info}, ensure_ascii=False, indent=2))
    return 1 if failed else 0

if __name__ == "__main__":
    sys.exit(main())
