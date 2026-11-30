# Deep Clone test: More actions -> Deep Clone -> confirm Deep Clone, then wait (up to 180 s) for the success toast.
# Logs toasts, console errors, failed aura responses and screenshots so a silent failure can be diagnosed.
import sys, subprocess, json, time, datetime, zoneinfo, os
from playwright.sync_api import sync_playwright
D = zoneinfo.ZoneInfo('Asia/Dubai'); now = lambda: datetime.datetime.now(D); ts = lambda d: d.strftime('%H:%M:%S.%f')[:-4] if d else '-'
HERE = os.path.dirname(os.path.abspath(__file__))
qid, lines = sys.argv[1], sys.argv[2]
url = json.loads(subprocess.run(['sf','org','open','--url-only','--json','-o',os.environ.get('SF_ORG', 'CommsCloudOrg'),'--path',f'/lightning/r/Quote/{qid}/view'],capture_output=True,text=True).stdout)['result']['url']
ev, toasts, errs = [], [], []
with sync_playwright() as p:
    b = p.chromium.launch(channel='chrome', headless=False)
    pg = b.new_page(viewport={'width':1600,'height':1000})
    pg.on('console', lambda m: errs.append(f'console {m.type}: {m.text[:200]}') if m.type in ('error',) else None)
    def resp(r):
        if 'aura' in r.url and r.request.method == 'POST':
            try:
                body = r.text()
                if '"state":"ERROR"' in body or 'exception' in body.lower(): errs.append(f'{ts(now())} aura error: {body[:400]}')
            except Exception: pass
    pg.on('response', resp)
    pg.goto(url); pg.wait_for_url('**/lightning/r/Quote/**', timeout=60000); pg.get_by_role('button', name='Reprice All').first.wait_for(timeout=120000); pg.wait_for_timeout(6000)
    pg.locator('runtime_platform_actions-actions-ribbon button[title*="more actions" i], button:has-text("Show more actions")').first.click()
    item = pg.get_by_role('menuitem', name='Deep Clone'); item.wait_for(timeout=20000)
    t0 = now(); item.click()
    pg.get_by_text('Deep Clone Quote?').wait_for(timeout=60000); ev.append(('Confirm dialog shown', now()))
    pg.wait_for_timeout(2000); pg.screenshot(path=os.path.join(HERE, f'clone_{lines}_dialog.png'))
    dlg = pg.locator('section[role=dialog]:visible, div[role=dialog]:visible').filter(has_text='Deep Clone Quote?').last
    btns = dlg.get_by_role('button').all_inner_texts(); ev.append(('Dialog buttons: ' + ' / '.join(' '.join(x.split()) for x in btns), now()))
    t1 = now(); dlg.get_by_role('button', name='Deep Clone', exact=True).click(); ev.append(('Clicked Deep Clone (confirm)', t1))
    closed, toast_at, ban_on, ban_off, shot = None, None, None, None, 0
    BANNER = pg.get_by_text("Stay on this page until it")
    while (now() - t1).total_seconds() < 300:
        for t in pg.locator('.forceToastMessage, .slds-notify_toast').all_inner_texts():
            t = ' '.join(t.replace('Press Command + F6 to navigate to the next toast notification or focusable region.', '').replace('Close', '').split())[:200]
            if t and t not in toasts and 'Loading' not in t: toasts.append(t); ev.append((f'Message: {t[:90]}', now())); toast_at = toast_at or now()
        if closed is None and pg.get_by_text('Deep Clone Quote?').count() == 0: closed = now(); ev.append(('Dialog closed', closed))
        b_vis = BANNER.count() > 0
        if b_vis and ban_on is None: ban_on = now(); ev.append(('Progress banner shown', ban_on))
        if ban_on and not b_vis and ban_off is None: ban_off = now(); ev.append(('Progress banner gone', ban_off))
        if (now() - t1).total_seconds() > shot * 3 and shot < 12: pg.screenshot(path=os.path.join(HERE, f'clone_{lines}_{shot}.png')); shot += 1
        if (ban_off or (ban_on is None and (now() - t1).total_seconds() > 30)) and toast_at and (now() - max(toast_at, ban_off or toast_at)).total_seconds() > 2: break
        if ban_off and (now() - ban_off).total_seconds() > 15: break
        time.sleep(0.05)
    pg.wait_for_timeout(1000); pg.screenshot(path=os.path.join(HERE, f'clone_{lines}_end.png'))
    ev.append(('URL ' + pg.url[-70:], now()))
    b.close()
print(f'UI|Clicked Deep Clone (menu)|{ts(t0)}|0.00')
for n, d in ev: print(f'UI|{n}|{ts(d)}|{(d - t0).total_seconds():.2f}')
free = max([x for x in (ban_off, toast_at) if x], default=None)
print(f'UI|Screen free (banner gone + message)|{ts(free)}|{(free - t1).total_seconds():.2f} after confirm|{(free - t0).total_seconds():.2f} from menu click' if free else 'UI|Screen free|NOT SEEN|')
for t in toasts: print('MSG|', t)
for e in errs[:15]: print('ERR|', e)
print('T1', t1.strftime('%H:%M:%S'))
