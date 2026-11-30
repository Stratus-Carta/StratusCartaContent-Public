# Generate PDF Document test (Document Builder): More actions -> Generate PDF Document; UI time until the Document Editor preview
# has rendered (Create PDF ready, no spinner, preview rows stable). Then Create PDF; system time from that click to the PDF file saved
# (QuoteDocument / ContentVersion timestamps). The saved PDF is downloaded and its line rows counted, to catch empty documents (E4).
# Usage: gp_test.py <quoteId> <lines> [product name to count = Simple Test One Time Product]
import sys, subprocess, json, time, datetime, zoneinfo, os
from playwright.sync_api import sync_playwright
D = zoneinfo.ZoneInfo('Asia/Dubai'); now = lambda: datetime.datetime.now(D); ts = lambda d: d.strftime('%H:%M:%S.%f')[:-4] if d else '-'
HERE = os.path.dirname(os.path.abspath(__file__)); ORG = os.environ.get('SF_ORG', 'CommsCloudOrg')
qid, lines = sys.argv[1], sys.argv[2]; PRODUCT = sys.argv[3] if len(sys.argv) > 3 else 'Simple Test One Time Product'
CAP = int(os.environ.get('CAP', 900))
def sf_json(*a): return json.loads(subprocess.run(['sf', *a, '--json', '-o', ORG], capture_output=True, text=True).stdout)
def soql(q): return sf_json('data', 'query', '-q', q)['result']['records']
url = sf_json('org', 'open', '--url-only', '--path', f'/lightning/r/Quote/{qid}/view')['result']['url']
ev, toasts = [], []
def mark(name, d=None): d = d or now(); ev.append((name, d)); return d
with sync_playwright() as p:
    b = p.chromium.launch(channel='chrome', headless=False)
    pg = b.new_page(viewport={'width': 1600, 'height': 1000})
    pg.goto(url); pg.get_by_role('button', name='Reprice All').first.wait_for(timeout=180000); pg.wait_for_timeout(6000)
    pg.locator('runtime_platform_actions-actions-ribbon button[title*="more actions" i], button:has-text("Show more actions")').first.click()
    item = pg.get_by_role('menuitem', name='Generate PDF Document'); item.wait_for(timeout=20000)
    t0 = now(); item.click()
    create = pg.get_by_role('button', name='Create PDF')
    rows, stable_since, ready, shot = -1, None, None, 0
    while (now() - t0).total_seconds() < CAP:
        n = pg.locator('table tr').count()
        busy = pg.locator('.slds-spinner:visible, lightning-spinner:visible').count() > 0
        ok = create.count() > 0 and create.first.is_enabled() and not busy and n > 0
        if ok and n == rows: stable_since = stable_since or now()
        else: stable_since = None
        rows = n
        if stable_since and (now() - stable_since).total_seconds() >= 2: ready = stable_since; break
        if (now() - t0).total_seconds() > shot * 15 and shot < 8: pg.screenshot(path=os.path.join(HERE, f'gp_{lines}_{shot}.png')); shot += 1
        for t in pg.locator('.forceToastMessage, .slds-notify_toast').all_inner_texts():
            t = ' '.join(t.replace('Press Command + F6 to navigate to the next toast notification or focusable region.', '').replace('Close', '').split())[:200]
            if t and t not in toasts: toasts.append(t); mark(f'Message: {t[:80]}')
        time.sleep(0.1)
    if ready: mark('UI: Document Editor preview shown', ready)
    pg.screenshot(path=os.path.join(HERE, f'gp_{lines}_editor.png'))
    print(f'ROWS|{rows}')
    t1 = None
    if ready:
        t1 = mark('Clicked Create PDF'); create.first.click()
        while (now() - t1).total_seconds() < 60:
            for t in pg.locator('.forceToastMessage, .slds-notify_toast').all_inner_texts():
                t = ' '.join(t.replace('Press Command + F6 to navigate to the next toast notification or focusable region.', '').replace('Close', '').split())[:200]
                if t and t not in toasts: toasts.append(t); mark(f'Message: {t[:80]}')
            if toasts and any('pdf' in t.lower() or 'error' in t.lower() for t in toasts): break
            time.sleep(0.05)
        pg.wait_for_timeout(1500)
    b.close()
print(f'UI|Clicked Generate PDF Document|{ts(t0)}|0.00')
for n, d in ev: print(f'UI|{n}|{ts(d)}|{(d - t0).total_seconds():.2f}')
for t in toasts: print('MSG|', t)
if not t1: print('RESULT|editor not ready within cap'); sys.exit()
# system side: the QuoteDocument is written at once (Status In Progress); wait for Completed (file attached) or Failed
u = t1.astimezone(datetime.timezone.utc).replace(microsecond=0) - datetime.timedelta(seconds=1)
since = u.strftime('%Y-%m-%dT%H:%M:%SZ'); doc = None
while (now() - t1).total_seconds() < CAP:
    r = soql(f"SELECT Id, Name, Status, CreatedDate, LastModifiedDate, ContentVersionDocumentId FROM QuoteDocument WHERE QuoteId = '{qid}' AND CreatedDate >= {since} ORDER BY CreatedDate DESC LIMIT 1")
    if r and r[0]['Status'] in ('Completed', 'Failed'): doc = r[0]; break
    time.sleep(5)
if not doc: print('RESULT|PDF not finished within cap'); sys.exit()
p = lambda s: datetime.datetime.strptime(s[:19], '%Y-%m-%dT%H:%M:%S').replace(tzinfo=datetime.timezone.utc)
t1s = t1.astimezone(datetime.timezone.utc).replace(microsecond=0)
done = p(doc['LastModifiedDate'])
if doc['Status'] == 'Failed':   # the reason only reaches the bell: "PDF creation incomplete … too many web elements" (E23)
    print(f"RESULT|PDF failed|{done.astimezone(D):%H:%M:%S}|{int((done - t1s).total_seconds())}"); sys.exit()
cv = soql(f"SELECT Id, CreatedDate, ContentSize FROM ContentVersion WHERE Id = '{doc['ContentVersionDocumentId']}'")[0]
print(f"SYS|PDF file saved ({doc['Name']}, {cv['ContentSize']} bytes)|{done.astimezone(D):%H:%M:%S}|{int((done - t1s).total_seconds())}")
# check the content: download and count line rows
path = os.path.join(HERE, f'gp_{lines}.pdf')
subprocess.run(['sf', 'api', 'request', 'rest', f"/services/data/v68.0/sobjects/ContentVersion/{cv['Id']}/VersionData", '-o', ORG, '--stream-to-file', path], capture_output=True)
import pypdf
rd = pypdf.PdfReader(path); text = ' '.join(' '.join((pg.extract_text() or '') for pg in rd.pages).split())
print(f'PDF|pages {len(rd.pages)}|product rows {text.count(PRODUCT)}|expected {lines}')
