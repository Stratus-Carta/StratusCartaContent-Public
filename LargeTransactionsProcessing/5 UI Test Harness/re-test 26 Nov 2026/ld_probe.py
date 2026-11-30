# Second-tab probe for ld_timeline.py (own browser): reload the quote, read Grand Total and line 1 Quantity,
# try to open line 1's Quantity editor (Escape, nothing saved), record any message shown. Repeats until killed.
# Usage: ld_probe.py <quoteId> <outdir> <prefix> <t0 epoch>
import sys, subprocess, json, time, datetime, zoneinfo, re
from playwright.sync_api import sync_playwright
D = zoneinfo.ZoneInfo('Asia/Dubai')
qid, OUT, pre, T0 = sys.argv[1], sys.argv[2], sys.argv[3], float(sys.argv[4])
u = json.loads(subprocess.run(['sf', 'org', 'open', '--url-only', '--json', '-o', 'CommsCloudOrg', '--path', f'/lightning/r/Quote/{qid}/view'],
                              capture_output=True, text=True).stdout)['result']['url']
MSG_SEL = '.forceToastMessage, .slds-notify_toast, [role=alert], .slds-notify, section[role=dialog]:visible, div[role=dialog]:visible'
def clean(t): return ' '.join(t.replace('Press Command + F6 to navigate to the next toast notification or focusable region.', '').replace('Close', '').split())[:400]
def out(s): print(f'{time.time():.2f}|{s}', flush=True)
seen = set()
def msgs(pg, where):
    for t in pg.locator(MSG_SEL).all_inner_texts():
        t = clean(t)
        if t and t != 'Loading' and t not in seen: seen.add(t); out(f'MSG|{where}|{t}')
with sync_playwright() as p:
    b = p.chromium.launch(channel='chrome', headless=False, args=['--window-position=900,0'])
    pg = b.new_page(viewport={'width': 1600, 'height': 1000})
    pg.goto(u, timeout=120000, wait_until='commit'); pg.wait_for_url('**/lightning/r/Quote/**', timeout=60000)
    n = 0
    while True:
        try:
            ts0 = time.time()
            pg.goto(pg.url.split('?')[0]); pg.get_by_role('button', name='Reprice All').first.wait_for(timeout=180000); pg.wait_for_timeout(3000)
            msgs(pg, 'after reload')
            try:
                t = pg.locator('records-highlights-details-item:has-text("Grand Total")').first.inner_text(timeout=3000)
                gt = re.search(r'£[\d,]+\.\d\d', t).group(0)
            except Exception: gt = '?'
            try: q1 = pg.locator('[role=row][row-index="0"] [role=gridcell][col-id="Quantity"]').first.inner_text(timeout=3000).split()[0]
            except Exception: q1 = '?'
            busy = pg.locator('text=Processing your request').count() > 0
            c = pg.locator('[role=row][row-index="0"] [role=gridcell][col-id="Quantity"]').first
            c.dblclick(timeout=5000); pg.wait_for_timeout(1500)
            editable = pg.locator('[role=row][row-index="0"] [col-id="Quantity"] input').count() > 0
            msgs(pg, 'on edit attempt')
            pg.keyboard.press('Escape'); pg.wait_for_timeout(500)
            out(f'PROBE|reload started {ts0 - T0:.1f} s|Grand Total {gt}|line 1 Qty {q1}|editable {editable}|processing banner {busy}')
            pg.screenshot(path=f'{OUT}/{pre}_B_{int(time.time() - T0):03d}s.png'); n += 1
        except Exception as e:
            out(f'PROBE|error {str(e).splitlines()[0][:150]}')
        time.sleep(2)
