# 26 Nov 2026 re-test: full timeline of one calculation-type action on a Large Deal quote.
# Usage: ld_timeline.py <quoteId> <lines> <action> <outdir>
#   action: reprice  = Reprice All
#           line1    = first line Quantity +1, Save
#           editall  = Select All (first page), Quantity +1, Save  (as the earlier Quote Edit test)
#           sync     = (27 Nov) Cancel Sync first if syncing (not timed), then Initiate Sync + confirm
#           order    = (27 Nov) Create Order (+ any confirm dialog)
# Tab A (the user's tab) is never reloaded: it records every message the user sees, word for word, with screenshots.
# Tab B (a second tab) reloads every ~10 s and checks: Grand Total and line 1 Quantity on screen, and whether the
#   line 1 Quantity cell opens for editing (then Escape, nothing saved). Any lock message shown there is recorded too.
# A server thread polls Quote.GrandTotal / CalculationStatus / line 1 Quantity every ~3 s.
# Ends when the server value has changed, the server is idle, Tab B shows the new value and the cell is editable; cap 900 s.
import sys, subprocess, json, time, datetime, zoneinfo, os, threading, re
from playwright.sync_api import sync_playwright
D = zoneinfo.ZoneInfo('Asia/Dubai'); now = lambda: datetime.datetime.now(D)
ts = lambda d: d.strftime('%H:%M:%S.%f')[:-4] if d else '-'
qid, lines, action, OUT = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
os.makedirs(OUT, exist_ok=True)
ORG = os.environ.get('SF_ORG', 'CommsCloudOrg'); CAP = int(os.environ.get('TL_CAP', 900))
def url():
    return json.loads(subprocess.run(['sf', 'org', 'open', '--url-only', '--json', '-o', ORG, '--path', f'/lightning/r/Quote/{qid}/view'],
                                     capture_output=True, text=True).stdout)['result']['url']
ev = []; t0 = None
def log(what, d=None):
    d = d or now(); ev.append((d, what)); print(f'EV|{ts(d)}|{(d - t0).total_seconds() if t0 else 0:.2f}|{what}', flush=True)

# ---------- server poll ----------
srv = {'rows': [], 'stop': False}
def q(soql):
    r = subprocess.run(['sf', 'data', 'query', '-o', ORG, '-q', soql, '--json'], capture_output=True, text=True).stdout
    try: return json.loads(r)['result']['records']
    except Exception: return []
def server_state():
    a = q(f"SELECT GrandTotal, CalculationStatus, Resync_In_Progress__c, Resync_Pending__c, LastModifiedDate FROM Quote WHERE Id='{qid}'")
    b = q(f"SELECT Quantity FROM QuoteLineItem WHERE QuoteId='{qid}' ORDER BY SortOrder, LineNumber LIMIT 1")
    j = q(f"SELECT JobType, Status FROM AsyncOperationTracker WHERE ReferenceEntityId='{qid}' AND CreatedDate = TODAY AND Status NOT IN ('Completed','Failed','Failure','Error','Canceled','Cancelled','Success','CompletedWithErrors')")
    if not a: return None
    a = a[0]
    return {'total': a['GrandTotal'], 'calc': a['CalculationStatus'], 'resync': f"{a['Resync_In_Progress__c']}/{a['Resync_Pending__c']}",
            'qty1': b[0]['Quantity'] if b else None, 'jobs': ','.join(f"{x['JobType']}:{x['Status']}" for x in j)}
def server_loop():
    last = None
    while not srv['stop']:
        s = server_state()
        if s:
            key = (s['total'], s['qty1'], s['calc'], s['resync'], s['jobs'])
            if key != last:
                last = key; srv['rows'].append((now(), s))
                if t0: log(f"SERVER: Grand Total £{s['total']:,.2f}; line 1 Qty {s['qty1']}; CalculationStatus {s['calc']}; re-sync {s['resync']}; running jobs [{s['jobs'] or 'none'}]")
            srv['last'] = s
        time.sleep(2)

# ---------- page helpers ----------
MSG_SEL = '.forceToastMessage, .slds-notify_toast, [role=alert], [role=status], .slds-notify, section[role=dialog]:visible, div[role=dialog]:visible, .slds-modal:visible'
SPIN_SEL = 'lightning-spinner:visible, .slds-spinner_container:visible, .slds-spinner:visible'
def clean(t):
    return ' '.join(t.replace('Press Command + F6 to navigate to the next toast notification or focusable region.', '').replace('Close', '').split())
def grand_total(pg):
    try:
        t = pg.locator('records-highlights-details-item:has-text("Grand Total"), .slds-page-header__detail-block:has-text("Grand Total")').first.inner_text(timeout=2000)
        m = re.search(r'£[\d,]+\.\d\d', t); return m.group(0) if m else t
    except Exception: return None
def qty1(pg):
    try: return pg.locator('[role=row][row-index="0"] [role=gridcell][col-id="Quantity"]').first.inner_text(timeout=2000).split()[0]
    except Exception: return None
CONFIRM = re.compile(r'^(Continue|Sync|Confirm|Yes|OK|Cancel Sync|Create Order|Create)$')
def more_menu(pg, item):
    pg.locator('runtime_platform_actions-actions-ribbon button[title*="more actions" i], button:has-text("Show more actions")').locator('visible=true').first.click()
    mi = pg.get_by_role('menuitem', name=item).locator('visible=true').first
    mi.wait_for(timeout=20000); pg.wait_for_timeout(1500); return mi
def action_button(pg, name):
    b = pg.get_by_role('button', name=name, exact=True).locator('visible=true')
    if b.count(): return b.first
    return more_menu(pg, name)
def confirm_dialog(pg, wait=20):
    end = time.time() + wait
    while time.time() < end:
        for d in pg.locator('section[role=dialog]:visible, div[role=dialog]:visible, .slds-modal:visible').all():
            for b in d.get_by_role('button').all():
                try:
                    if b.is_visible() and CONFIRM.match((b.inner_text() or '').strip()):
                        txt = ' '.join(d.inner_text().split())[:300]; b.click(); return txt
                except Exception: pass
        time.sleep(0.2)
    return None
def open_quote(pg, u):
    pg.goto(u, timeout=120000, wait_until='commit'); pg.get_by_role('button', name='Reprice All').first.wait_for(timeout=180000); pg.wait_for_timeout(5000)

with sync_playwright() as p:
    b = p.chromium.launch(channel='chrome', headless=False)
    ctx = b.new_context(viewport={'width': 1600, 'height': 1000})
    A = ctx.new_page(); u = url(); open_quote(A, u)
    th = threading.Thread(target=server_loop, daemon=True); th.start()
    while 'last' not in srv: time.sleep(0.5)
    before = dict(srv['last']); print(f'BEFORE|server total {before["total"]}|qty1 {before["qty1"]}|calc {before["calc"]}|screen total {grand_total(A)}|screen qty1 {qty1(A)}', flush=True)
    syncing = q(f"SELECT IsSyncing FROM Quote WHERE Id='{qid}'")[0]['IsSyncing']
    print(f'BEFORE|quote syncing (IsSyncing): {syncing}', flush=True)

    # ---- set up and click ----
    if action in ('line1', 'editall'):
        if action == 'editall':
            A.locator('label[for="' + A.get_by_role('checkbox').first.get_attribute('id') + '"]').click(); A.wait_for_timeout(1000)
        c = A.locator('[role=row][row-index="0"] [role=gridcell][col-id="Quantity"]').first
        old = float(c.inner_text().split()[0].replace(',', '')); new = old + 1
        c.dblclick(); ed = A.locator('[role=row][row-index="0"] [col-id="Quantity"] input').first; ed.wait_for(timeout=10000)
        ed.fill(f'{new:g}'); A.keyboard.press('Enter'); A.wait_for_timeout(1500)
        print(f'SETUP|Quantity {old:g} -> {new:g}' + (' (all selected rows on page)' if action == 'editall' else ' (line 1 only)'), flush=True)
        btn = A.get_by_role('button', name='Save', exact=True)
    elif action == 'sync':
        if syncing:
            action_button(A, 'Cancel Sync').click(); txt = confirm_dialog(A, 10)
            print(f'SETUP|Cancel Sync clicked; dialog: {txt}', flush=True)
            A.wait_for_timeout(8000)
            while srv['last']['jobs'] or 'true' in srv['last']['resync'].lower(): time.sleep(2)
            open_quote(A, u)
            sy = q("SELECT IsSyncing FROM Quote WHERE Id='" + qid + "'")[0]['IsSyncing']; print(f'SETUP|after cancel: IsSyncing {sy}', flush=True)
        before = dict(srv['last'])
        btn = action_button(A, 'Initiate Sync')
    elif action == 'order':
        btn = action_button(A, 'Create Order')
    else:
        btn = A.get_by_role('button', name='Reprice All').first
    probe_q = []
    t0 = now()
    proc = subprocess.Popen([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), 'ld_probe.py'), qid, OUT, action, str(t0.timestamp())],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    def rd():
        for l in proc.stdout:
            l = l.strip()
            if re.match(r'^\d+\.\d+\|', l): pt, rest = l.split('|', 1); probe_q.append((float(pt), rest))
    threading.Thread(target=rd, daemon=True).start()
    btn.click(); log('CLICKED ' + {'reprice': 'Reprice All', 'sync': 'Initiate Sync', 'order': 'Create Order'}.get(action, 'Save'))
    if action == 'sync':
        txt = confirm_dialog(A, 15); log(f'CONFIRM dialog: {txt}' if txt else 'no confirm dialog')
    if action == 'order':
        A.get_by_text('Create Single Order').wait_for(timeout=180000); log('order wizard shown')
        A.get_by_text('Create Single Order').click(); A.wait_for_timeout(300)
        A.locator('section[role=dialog]:visible, div[role=dialog]:visible').last.get_by_role('button', name='Next', exact=True).click(); log('CLICKED Next (Create Single Order)')
        end = time.time() + 120
        while time.time() < end:
            d = A.locator('section[role=dialog]:visible, div[role=dialog]:visible')
            if d.count() == 0: log('order wizard closed'); break
            for name in ('Finish', 'Done', 'Create Order', 'Submit'):
                bt = d.last.get_by_role('button', name=name, exact=True)
                if bt.count() and bt.first.is_enabled(): log(f'CLICKED {name}'); bt.first.click(); break
            time.sleep(0.2)

    seen, spin_on, shots, nextshot = set(), False, 0, [1, 2, 3, 5, 8, 12, 20, 30, 45, 60, 90, 120, 150, 180, 240, 300, 420, 600]
    bar_on = proc_on = False
    probe_editable = probe_screen_new = None; server_new = server_idle = None
    target_total = None; saw_busy = False
    while (now() - t0).total_seconds() < CAP:
        el = (now() - t0).total_seconds()
        # Tab A: every message, spinner and progress text as the user sees it
        try:
            for t in A.locator(MSG_SEL).all_inner_texts():
                t = clean(t)[:400]
                if t and t not in seen and t != 'Loading': seen.add(t); log(f'TAB A MESSAGE: "{t}"')
            sp = A.locator(SPIN_SEL).count() > 0
            if sp != spin_on: spin_on = sp; log('TAB A spinner (dots) ' + ('shown' if sp else 'gone'))
            r = A.locator('text=Refreshing prices and validating configuration').count() > 0
            if r != bar_on: bar_on = r; log('TAB A "Refreshing prices and validating configuration" ' + ('shown' if r else 'gone'))
            pr = A.locator('text=Processing your request').count() > 0
            if pr != proc_on: proc_on = pr; log('TAB A "Processing your request" ' + ('shown' if pr else 'gone'))
        except Exception as e: pass
        if shots < len(nextshot) and el >= nextshot[shots]:
            A.screenshot(path=f'{OUT}/{action}_A_{nextshot[shots]:03d}s.png'); shots += 1
        # server
        s = srv.get('last')
        busy = s and (s['jobs'] or any(w in (s['calc'] or '') for w in ('Progress', 'Pending', 'Waiting', 'Queued')) or 'true' in s['resync'].lower())
        if busy: saw_busy = True
        if s and not server_new and action in ('line1', 'editall') and (s['total'] != before['total'] or s['qty1'] != before['qty1']):
            server_new = now(); target_total = s['total']; log(f'CHECKPOINT server values changed: total £{s["total"]:,.2f}, line 1 Qty {s["qty1"]}')
        if s and not server_new and action in ('reprice', 'sync', 'order') and saw_busy and not busy and (action != 'reprice' or (s['calc'] or '').startswith('Completed')):
            server_new = now(); target_total = s['total']; log(f'CHECKPOINT server calculation complete ({s["calc"]}): total £{s["total"]:,.2f}')
        if server_new and not busy and not server_idle:
            server_idle = now(); target_total = s['total']; log(f'CHECKPOINT server idle (no running jobs, calculation complete, no re-sync): final total £{s["total"]:,.2f}, line 1 Qty {s["qty1"]}')
        if server_idle and busy: server_idle = None; log('server busy again')
        # Tab B probe (separate process): read its lines
        while probe_q:
            pt, line = probe_q.pop(0)
            d = datetime.datetime.fromtimestamp(pt, D); parts = line.split('|')
            if parts[0] == 'MSG': log(f'TAB B MESSAGE ({parts[1]}): "{parts[2]}"', d)
            elif parts[0] == 'PROBE':
                log('PROBE tab B: ' + '; '.join(parts[1:]), d)
                m = re.search(r'Grand Total (£[\d,.]+)', line); gt = m.group(1) if m else None
                editable = 'editable True' in line
                if server_idle and target_total is not None and gt and gt.replace('£', '').replace(',', '') == f'{target_total:.2f}' and not probe_screen_new:
                    probe_screen_new = d; log('CHECKPOINT new Grand Total shown after reload', d)
                if editable and 'processing banner False' in line and server_new and probe_screen_new and not probe_editable: probe_editable = d; log('CHECKPOINT line 1 Quantity editable again (new values on screen)', d)
        # Tab A: does the user's own tab show the new total without a reload?
        if server_idle and target_total is not None and 'a_new' not in srv:
            gt = grand_total(A)
            if gt and gt.replace('£', '').replace(',', '') == f'{target_total:.2f}': srv['a_new'] = now(); log('CHECKPOINT new Grand Total shown in tab A (no reload)')
        if server_idle and probe_screen_new and probe_editable and (now() - server_idle).total_seconds() > 5: break
        time.sleep(0.25)
    A.screenshot(path=f'{OUT}/{action}_A_end.png')
    srv['stop'] = True; proc.kill(); b.close()
print('END|elapsed %.2f' % (now() - t0).total_seconds())
print('T0', t0.strftime('%H:%M:%S'))
