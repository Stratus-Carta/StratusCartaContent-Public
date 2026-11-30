# Quote Edit test: Select All (first page) -> Quantity +1 on line 1 (applies to all selected) -> Save.
# UI time from the Save click until "Quote ... was updated." shows and the pricing progress bar is gone. Cap 300 s.
import sys, subprocess, json, time, datetime, zoneinfo, os
from playwright.sync_api import sync_playwright
D = zoneinfo.ZoneInfo('Asia/Dubai'); now = lambda: datetime.datetime.now(D); ts = lambda d: d.strftime('%H:%M:%S.%f')[:-4] if d else '-'
HERE = os.path.dirname(os.path.abspath(__file__))
qid, lines = sys.argv[1], sys.argv[2]
url = json.loads(subprocess.run(['sf','org','open','--url-only','--json','-o',os.environ.get('SF_ORG', 'CommsCloudOrg'),'--path',f'/lightning/r/Quote/{qid}/view'],capture_output=True,text=True).stdout)['result']['url']
ev, toasts = [], []
CAPS = int(os.environ.get('EDIT_CAP', 300))
REFRESH = 'text=Refreshing prices and validating configuration'
with sync_playwright() as p:
    b = p.chromium.launch(channel='chrome', headless=False)
    pg = b.new_page(viewport={'width':1600,'height':1000})
    pg.goto(url); pg.get_by_role('button', name='Reprice All').first.wait_for(timeout=180000); pg.wait_for_timeout(6000)
    pg.locator('label[for="' + pg.get_by_role('checkbox').first.get_attribute('id') + '"]').click(); pg.wait_for_timeout(1000)
    sel = pg.get_by_text('items selected').first.inner_text() if pg.get_by_text('items selected').count() else '?'
    q = pg.locator('[role=row][row-index="0"] [role=gridcell][col-id="Quantity"]').first
    old = float(q.inner_text().split()[0].replace(',', '')); new = old + 1
    q.dblclick(); ed = pg.locator('[role=row][row-index="0"] [col-id="Quantity"] input').first; ed.wait_for(timeout=10000)
    ed.fill(f'{new:g}'); pg.keyboard.press('Enter'); pg.wait_for_timeout(1500)
    vis = pg.locator('[role=gridcell][col-id="Quantity"]').all_inner_texts()
    changed = sum(1 for v in vis if f'{new:.2f}' in v)
    ev.append((f'{sel}; Quantity {old:g} -> {new:g} on {changed} visible rows', now()))
    save = pg.get_by_role('button', name='Save', exact=True)
    t0 = now(); save.click()
    bar_on = bar_off = toast_at = None
    while (now() - t0).total_seconds() < CAPS:
        for t in pg.locator('.forceToastMessage, .slds-notify_toast').all_inner_texts():
            t = ' '.join(t.replace('Press Command + F6 to navigate to the next toast notification or focusable region.', '').replace('Close', '').split())[:200]
            if t and t not in toasts and 'Loading' not in t: toasts.append(t); ev.append((f'Message: {t[:90]}', now())); toast_at = toast_at or now()
        r = pg.locator(REFRESH).count() > 0
        if r and not bar_on: bar_on = now(); ev.append(('Progress bar shown', bar_on))
        if bar_on and not r and not bar_off: bar_off = now(); ev.append(('Progress bar gone', bar_off))
        if toast_at and (bar_off or (not bar_on and (now() - toast_at).total_seconds() > 3)) and pg.get_by_role('button', name='Save', exact=True).count() == 0:
            break
        if any(w in ' '.join(toasts).lower() for w in ("couldn", "error", "went wrong")): break
        time.sleep(0.05)
    if not toast_at:
        icon = pg.locator('lightning-icon[icon-name*="error"], button[title*="rror"], .slds-icon-utility-error, lightning-button-icon[class*="error"]').last
        try:
            icon.click(timeout=5000); pg.wait_for_timeout(1500)
            ev.append(('Save error: ' + ' '.join(pg.locator('section[role=dialog], .slds-popover').last.inner_text().split())[:300], now()))
        except Exception as e: ev.append((f'Save error icon not readable: {str(e)[:80]}', now()))
    pg.wait_for_timeout(1500); pg.screenshot(path=os.path.join(HERE, f'after_edit_{lines}.png'))
    b.close()
free = max([x for x in (bar_off, toast_at) if x], default=None)
print(f'UI|Clicked Save|{ts(t0)}|0.00')
for n, d in ev: print(f'UI|{n}|{ts(d)}|{(d - t0).total_seconds():.2f}')
print(f'UI|Screen free (updated message + progress bar gone)|{ts(free)}|{(free - t0).total_seconds():.2f}' if free else 'UI|Screen free|TIMEOUT|')
for t in toasts: print('MSG|', t)
print('T0', t0.strftime('%H:%M:%S'))
