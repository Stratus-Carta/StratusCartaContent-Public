# Create PDF test: More actions -> Create PDF; time until the PDF preview has rendered. Then Save to Quote (not timed, just confirmed).
import sys, subprocess, json, time, datetime, zoneinfo, os
from playwright.sync_api import sync_playwright
D = zoneinfo.ZoneInfo('Asia/Dubai'); now = lambda: datetime.datetime.now(D); ts = lambda d: d.strftime('%H:%M:%S.%f')[:-4] if d else '-'
HERE = os.path.dirname(os.path.abspath(__file__))
qid, lines = sys.argv[1], sys.argv[2]
url = json.loads(subprocess.run(['sf','org','open','--url-only','--json','-o',os.environ.get('SF_ORG', 'CommsCloudOrg'),'--path',f'/lightning/r/Quote/{qid}/view'],capture_output=True,text=True).stdout)['result']['url']
ev, toasts, net = [], [], {}
with sync_playwright() as p:
    b = p.chromium.launch(channel='chrome', headless=False)
    pg = b.new_page(viewport={'width':1600,'height':1000})
    pg.goto(url); pg.get_by_role('button', name='Reprice All').first.wait_for(timeout=180000); pg.wait_for_timeout(6000)
    def on_resp(r):
        ct = (r.headers or {}).get('content-type', '')
        if 'application/pdf' in ct and 'quoteTemplateDataViewer' in r.url and 'pdf_done' not in net:
            net['pdf_done'] = now(); ev.append(('PDF generated (server response received)', net['pdf_done']))
    def on_nav(f):
        if f.url.startswith('chrome-extension://') and 'shown' not in net: net['shown'] = now(); ev.append(('UI: PDF preview shown', net['shown']))
    pg.on('response', on_resp); pg.on('framenavigated', on_nav)
    pg.locator('runtime_platform_actions-actions-ribbon button[title*="more actions" i], button:has-text("Show more actions")').first.click()
    item = pg.get_by_role('menuitem', name='Create PDF'); item.wait_for(timeout=20000)
    t0 = now(); item.click()
    shot = 0
    while (now() - t0).total_seconds() < int(os.environ.get('CAP', 120)):
        if 'shown' in net and (now() - net['shown']).total_seconds() > 1: break
        if (now() - t0).total_seconds() > shot * 5 and shot < 10: pg.screenshot(path=os.path.join(HERE, f'pdf_{lines}_{shot}.png')); shot += 1
        time.sleep(0.05)
    save = pg.get_by_role('button', name='Save to Quote'); save.wait_for(timeout=int(os.environ.get('CAP', 120))*1000); pg.wait_for_timeout(500)
    pg.screenshot(path=os.path.join(HERE, f'pdf_{lines}_preview.png'))
    t1 = now(); save.click(); ev.append(('Clicked Save to Quote (not timed)', t1))
    while (now() - t1).total_seconds() < 60:
        for t in pg.locator('.forceToastMessage, .slds-notify_toast').all_inner_texts():
            t = ' '.join(t.replace('Press Command + F6 to navigate to the next toast notification or focusable region.', '').replace('Close', '').split())[:200]
            if t and t not in toasts and 'Loading' not in t: toasts.append(t); ev.append((f'Message: {t[:80]}', now()))
        if toasts: break
        time.sleep(0.05)
    pg.wait_for_timeout(1000); b.close()
print(f'UI|Clicked Create PDF|{ts(t0)}|0.00')
for n, d in ev: print(f'UI|{n}|{ts(d)}|{(d - t0).total_seconds():.2f}')
for t in toasts: print('MSG|', t)
print('T1', t1.strftime('%H:%M:%S'))
