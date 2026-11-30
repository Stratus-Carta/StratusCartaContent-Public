# Calc + sync test, as Naz times it by hand: on a syncing quote, Quantity +1 on the first line only -> Save.
# Times from the Save click until (1) the "Processing your request" alert has gone (screen free: calculation done)
# and (2) the message "Quote ... was synced to its Opportunity" appears (sync done). Cap 600 s (CALCSYNC_CAP).
import sys, subprocess, json, time, datetime, zoneinfo, os
from playwright.sync_api import sync_playwright
D = zoneinfo.ZoneInfo('Asia/Dubai'); now = lambda: datetime.datetime.now(D); ts = lambda d: d.strftime('%H:%M:%S.%f')[:-4] if d else '-'
HERE = os.path.dirname(os.path.abspath(__file__))
qid, lines = sys.argv[1], sys.argv[2]
url = json.loads(subprocess.run(['sf','org','open','--url-only','--json','-o',os.environ.get('SF_ORG', 'CommsCloudOrg'),'--path',f'/lightning/r/Quote/{qid}/view'],capture_output=True,text=True).stdout)['result']['url']
ev, toasts = [], []
CAPS = int(os.environ.get('CALCSYNC_CAP', 600))
PROCESSING = 'text=Processing your request'
SYNCED = 'text=/was synced to its Opportunity/i'
with sync_playwright() as p:
    b = p.chromium.launch(channel='chrome', headless=False)
    pg = b.new_page(viewport={'width':1600,'height':1000})
    pg.goto(url); pg.get_by_role('button', name='Reprice All').first.wait_for(timeout=180000); pg.wait_for_timeout(6000)
    syncing = pg.get_by_role('button', name='Cancel Sync').count() > 0
    ev.append((f'Quote syncing (Cancel Sync shown): {syncing}', now()))
    q = pg.locator('[role=row][row-index="0"] [role=gridcell][col-id="Quantity"]').first
    old = float(q.inner_text().split()[0].replace(',', '')); new = old + 1
    q.dblclick(); ed = pg.locator('[role=row][row-index="0"] [col-id="Quantity"] input').first; ed.wait_for(timeout=10000)
    ed.fill(f'{new:g}'); pg.keyboard.press('Enter'); pg.wait_for_timeout(1500)
    ev.append((f'First line only: Quantity {old:g} -> {new:g}', now()))
    t0 = now(); pg.get_by_role('button', name='Save', exact=True).click()
    proc_on = proc_off = synced_at = None
    while (now() - t0).total_seconds() < CAPS:
        for t in pg.locator('.forceToastMessage, .slds-notify_toast').all_inner_texts():
            t = ' '.join(t.replace('Press Command + F6 to navigate to the next toast notification or focusable region.', '').replace('Close', '').split())[:200]
            if t and t not in toasts and 'Loading' not in t: toasts.append(t); ev.append((f'Message: {t[:90]}', now()))
        busy = pg.locator(PROCESSING).count() > 0
        if busy and not proc_on: proc_on = now(); ev.append(('"Processing your request" shown', proc_on))
        if proc_on and not busy and not proc_off: proc_off = now(); ev.append(('"Processing your request" gone', proc_off))
        if not synced_at and (pg.locator(SYNCED).count() > 0 or any('synced to its opportunity' in t.lower() for t in toasts)):
            synced_at = now(); ev.append(('"was synced to its Opportunity" shown', synced_at))
        if synced_at and (proc_off or not proc_on): break
        if any(w in ' '.join(toasts).lower() for w in ("couldn", "error", "went wrong")): break
        time.sleep(0.1)
    pg.wait_for_timeout(1500); pg.screenshot(path=os.path.join(HERE, f'after_calcsync_{lines}.png'))
    b.close()
print(f'UI|Clicked Save|{ts(t0)}|0.00')
for n, d in ev: print(f'UI|{n}|{ts(d)}|{(d - t0).total_seconds():.2f}')
print(f'UI|Calculation done (screen free)|{ts(proc_off)}|{(proc_off - t0).total_seconds():.2f}' if proc_off else 'UI|Calculation done (screen free)|NOT SEEN|')
print(f'UI|Sync done (synced message)|{ts(synced_at)}|{(synced_at - t0).total_seconds():.2f}' if synced_at else 'UI|Sync done (synced message)|NOT SEEN|')
for t in toasts: print('MSG|', t)
print('T0', t0.strftime('%H:%M:%S'))
