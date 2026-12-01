# Document Generation test: the quote's Document Generation button (under More actions) opens the Quote Document from Word Template
# flow; select the template, click Next. UI time until the Document Requested screen shows, then Finish. System time from the
# Next click to the DocumentGenerationProcess record leaving InProgress (Success or Failure), and to
# the PDF file attached to the quote (Notes & Attachments). The PDF is downloaded and its product rows counted.
# Usage: dg_test.py <quoteId> <lines> [product name to count = Simple Test One Time Product]
# Env: TEMPLATE = Word template to pick (default Basic Quote Template). The 12/11/2026 results ran an earlier version from a Quote page tab.
import sys, subprocess, json, time, datetime, zoneinfo, os
from playwright.sync_api import sync_playwright
D = zoneinfo.ZoneInfo('Asia/Dubai'); now = lambda: datetime.datetime.now(D); ts = lambda d: d.strftime('%H:%M:%S.%f')[:-4] if d else '-'
HERE = os.path.dirname(os.path.abspath(__file__)); ORG = os.environ.get('SF_ORG', 'CommsCloudOrg')
OUT = os.environ.get('OUT', HERE)
qid, lines = sys.argv[1], sys.argv[2]; PRODUCT = sys.argv[3] if len(sys.argv) > 3 else 'Simple Test One Time Product'
CAP = int(os.environ.get('CAP', 2400)); TEMPLATE = os.environ.get('TEMPLATE', 'Basic Quote Template')
def sf_json(*a): return json.loads(subprocess.run(['sf', *a, '--json', '-o', ORG], capture_output=True, text=True).stdout)
def soql(q): return sf_json('data', 'query', '-q', q)['result']['records']
url = sf_json('org', 'open', '--url-only', '--path', f'/lightning/r/Quote/{qid}/view')['result']['url']
p_utc = lambda s: datetime.datetime.strptime(s[:19], '%Y-%m-%dT%H:%M:%S').replace(tzinfo=datetime.timezone.utc)
ev, toasts, bell = [], [], []
def mark(name, d=None): d = d or now(); ev.append((name, d)); return d
def grab_toasts(pg):
    for t in pg.locator('.forceToastMessage, .slds-notify_toast').all_inner_texts():
        t = ' '.join(t.replace('Press Command + F6 to navigate to the next toast notification or focusable region.', '').replace('Close', '').split())[:200]
        if t and t not in toasts: toasts.append(t); mark(f'Message: {t[:80]}')
with sync_playwright() as p:
    b = p.chromium.launch(channel='chrome', headless=False)
    pg = b.new_page(viewport={'width': 1600, 'height': 1000})
    pg.goto(url); pg.get_by_role('button', name='Reprice All').first.wait_for(timeout=180000); pg.wait_for_timeout(6000)
    pg.locator('runtime_platform_actions-actions-ribbon button[title*="more actions" i], button:has-text("Show more actions")').first.click()
    pg.get_by_role('menuitem', name='Document Generation').first.click()
    pg.get_by_text(TEMPLATE, exact=True).first.click()
    nxt = pg.get_by_role('button', name='Next'); nxt.wait_for(timeout=30000)
    t0 = now(); nxt.click()
    done_msg = pg.get_by_text('Your document is being generated')
    try: done_msg.first.wait_for(timeout=120000); mark('UI: Document Requested screen shown')
    except Exception: mark('UI: Document Requested screen not shown within 120 s')
    grab_toasts(pg)
    pg.screenshot(path=os.path.join(OUT, f'dg_{lines}_after_next.png'))
    fin = pg.get_by_role('button', name='Finish')
    if fin.count(): fin.first.click()
    # system side: the flow creates the DocumentGenerationProcess (InProgress); wait for Success or Failure
    since = (t0.astimezone(datetime.timezone.utc).replace(microsecond=0) - datetime.timedelta(seconds=2)).strftime('%Y-%m-%dT%H:%M:%SZ')
    dgp, seen = None, []
    while (now() - t0).total_seconds() < CAP:
        r = soql(f"SELECT Id, Name, Status, CreatedDate, LastModifiedDate, ResponseText, EstimatedDocumentSize, ShouldUseLargeFileSizeProc "
                 f"FROM DocumentGenerationProcess WHERE ReferenceObject = '{qid}' AND CreatedDate >= {since} ORDER BY CreatedDate DESC LIMIT 1")
        if r:
            if r[0]['Status'] not in seen: seen.append(r[0]['Status']); mark(f"DGP status {r[0]['Status']}")
            if r[0]['Status'] in ('Success', 'Failure'): dgp = r[0]; break
        time.sleep(3)
    if dgp and dgp['Status'] != 'Success':       # look for a bell notification
        pg.reload(); pg.wait_for_timeout(8000)
        try:
            pg.locator('button.unsNotificationsCounter, button[title*="Notifications"]').first.click(); pg.wait_for_timeout(4000)
            bell = [' '.join(t.split())[:300] for t in pg.locator('.notification-row, li.notification').all_inner_texts()[:3]]
            pg.screenshot(path=os.path.join(OUT, f'dg_{lines}_bell.png'))
        except Exception as e: bell = [f'(bell not read: {e})']
    b.close()
t0s = t0.astimezone(datetime.timezone.utc).replace(microsecond=0)
print(f'UI|Clicked Next|{ts(t0)}|0.00')
for n, d in ev: print(f'UI|{n}|{ts(d)}|{(d - t0).total_seconds():.2f}')
for t in toasts: print('MSG|', t)
for t in bell: print('BELL|', t)
if not dgp: print(f'RESULT|document not finished within cap|statuses {seen}'); sys.exit()
created, done = p_utc(dgp['CreatedDate']), p_utc(dgp['LastModifiedDate'])
print(f"DGP|{dgp['Name']}|created {created.astimezone(D):%H:%M:%S} (+{int((created - t0s).total_seconds())} s)|{dgp['Status']} "
      f"{done.astimezone(D):%H:%M:%S}|estimated size {dgp['EstimatedDocumentSize']}|large file {dgp['ShouldUseLargeFileSizeProc']}|statuses {seen}")
if dgp['Status'] != 'Success':
    print(f"RESULT|Document generation {dgp['Status']}|{done.astimezone(D):%H:%M:%S}|{int((done - t0s).total_seconds())}|{(dgp['ResponseText'] or '')[:500]}"); sys.exit()
cv = soql(f"SELECT Id, Title, CreatedDate, ContentSize, ContentDocumentId FROM ContentVersion WHERE Id = '{dgp['ResponseText'][:15]}'")[0]
linked = soql(f"SELECT Id FROM ContentDocumentLink WHERE LinkedEntityId = '{qid}' AND ContentDocumentId = '{cv['ContentDocumentId']}'")
filed = p_utc(cv['CreatedDate'])
print(f"SYS|PDF file attached ({cv['Title']}, {cv['ContentSize']} bytes, on quote {bool(linked)})|{filed.astimezone(D):%H:%M:%S}|{int((filed - t0s).total_seconds())}")
print(f"SYS|Document generation Success|{done.astimezone(D):%H:%M:%S}|{int((done - t0s).total_seconds())}")
path = os.path.join(OUT, f'dg_{lines}.pdf')
subprocess.run(['sf', 'api', 'request', 'rest', f"/services/data/v68.0/sobjects/ContentVersion/{cv['Id']}/VersionData", '-o', ORG, '--stream-to-file', path], capture_output=True)
import pypdf
rd = pypdf.PdfReader(path); text = ' '.join(' '.join((pg.extract_text() or '') for pg in rd.pages).split())
import re; m = re.search(r'Total (?:Quoted )?Price: ?(\S+)', text); tot = m.group(1) if m else '?'
print(f'PDF|pages {len(rd.pages)}|product rows {text.count(PRODUCT)}|expected {lines}|header total {tot}')
