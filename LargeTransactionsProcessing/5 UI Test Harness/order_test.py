# Create Order test: Create Order -> Create Single Order -> Next, then any further Next/Finish screens. Cap 180 s.
import sys, subprocess, json, time, datetime, zoneinfo, os
from playwright.sync_api import sync_playwright
D = zoneinfo.ZoneInfo('Asia/Dubai'); now = lambda: datetime.datetime.now(D); ts = lambda d: d.strftime('%H:%M:%S.%f')[:-4] if d else '-'
qid = sys.argv[1]
url = json.loads(subprocess.run(['sf','org','open','--url-only','--json','-o',os.environ.get('SF_ORG', 'CommsCloudOrg'),'--path',f'/lightning/r/Quote/{qid}/view'],capture_output=True,text=True).stdout)['result']['url']
ev = []
with sync_playwright() as p:
    b = p.chromium.launch(channel='chrome', headless=False)
    pg = b.new_page(viewport={'width':1600,'height':1000})
    pg.goto(url); pg.wait_for_url('**/lightning/r/Quote/**', timeout=60000); pg.get_by_role('button', name='Reprice All').first.wait_for(timeout=120000); pg.wait_for_timeout(6000)
    t0 = now(); pg.get_by_role('button', name='Create Order').click()
    pg.get_by_text('Create Single Order').wait_for(timeout=180000); ev.append(('Wizard shown', now()))
    pg.get_by_text('Create Single Order').click(); pg.wait_for_timeout(300)
    dlg = 'section[role=dialog]:visible, div[role=dialog]:visible'
    t1 = now(); pg.locator(dlg).last.get_by_role('button', name='Next', exact=True).click(); ev.append(('Clicked Next', t1))
    toasts, done, shot = [], None, 0
    while (now() - t0).total_seconds() < int(__import__('os').environ.get('CAP', 180)):
        for t in pg.locator('.forceToastMessage, .slds-notify_toast').all_inner_texts():
            t = ' '.join(t.split())[:200]
            if t not in toasts: toasts.append(t); ev.append(('Toast', now()))
        d = pg.locator(dlg)
        if d.count() == 0: done = now(); break
        try: txt = ' '.join(d.last.inner_text(timeout=2000).split())
        except Exception: txt = ''   # dialog closing or still a spinner
        if 'Select an order creation method' in txt: ev.append(('Validation shown', now())); break
        for name in ('Finish', 'Done', 'Create Order', 'Submit'):
            bt = d.last.get_by_role('button', name=name, exact=True)
            if bt.count() and bt.first.is_enabled(): ev.append((f'Clicked {name}', now())); bt.first.click(); break
        if (now() - t1).total_seconds() > shot * 3: pg.screenshot(path=f'ordstep_{shot}.png'); shot += 1
        time.sleep(0.1)
    pg.wait_for_timeout(1500); pg.screenshot(path='ord_end.png')
    print('URL', pg.url[-60:])
    b.close()
print(f'UI|Clicked Create Order|{ts(t0)}|0.00')
for n, d in ev: print(f'UI|{n}|{ts(d)}|{(d - t0).total_seconds():.2f}')
print(f'UI|Screen free (wizard closed)|{ts(done)}|{(done - t0).total_seconds():.2f}' if done else 'UI|Screen free|TIMEOUT|')
for t in toasts: print('MSG|', t)
print('T0', t0.strftime('%H:%M:%S'))
