# Runs UI tests on one quote and records UI and system timings for each step.
# Usage: run_tests.py <quoteId> <lines> <step> [<step> ...]
# Steps: load, calc, sync, calcsync, pdf, edit, clone, order
# UI times to 0.01 s (Dubai clock); system times from record timestamps (whole seconds).
# Every step has a hard cap, so nothing can hang. Results are appended to results.csv.
import sys, subprocess, json, time, datetime, zoneinfo, os, re
from playwright.sync_api import sync_playwright
from wait_idle import wait_idle

DUBAI = zoneinfo.ZoneInfo('Asia/Dubai')
HERE = os.path.dirname(os.path.abspath(__file__))
def now(): return datetime.datetime.now(DUBAI)
def ts(d): return d.strftime('%H:%M:%S.%f')[:-4] if d else '-'
def out(s): print(s, flush=True)
def secs(a, b): return f'{(b - a).total_seconds():.2f}' if (a and b) else ''

qid, lines, steps = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
login = json.loads(subprocess.run(['sf', 'org', 'open', '--url-only', '--json', '-o', os.environ.get('SF_ORG', 'CommsCloudOrg'),
                                   '--path', f'/lightning/r/Quote/{qid}/view'], capture_output=True, text=True).stdout)['result']['url']
TOAST = '.forceToastMessage, .slds-notify_toast'
DIALOG = 'section[role=dialog]:visible, div[role=dialog]:visible'
REFRESH = 'text=Refreshing prices and validating configuration'
CAP = int(os.environ.get('CAP', 240))

def system_since(t0):
    out('WAIT | ' + wait_idle(qid))   # Large Deals: wait for background jobs on the quote to finish
    u = t0.astimezone(datetime.timezone.utc)
    apex = open(os.path.join(HERE, 'system_window.apex')).read().replace('<QID>', qid).replace(
        '<T0>', f'DateTime.newInstanceGmt({u.year},{u.month},{u.day},{u.hour},{u.minute},{u.second})').replace('<T1>', 'System.now()')
    tmp = os.path.join(HERE, '_run.apex'); open(tmp, 'w').write(apex)
    res = subprocess.run(['sf', 'apex', 'run', '--file', tmp, '-o', os.environ.get('SF_ORG', 'CommsCloudOrg')], capture_output=True, text=True).stdout
    rows = [l.split('|###', 1)[1].replace('&#124;', '|').strip() for l in res.splitlines() if 'USER_DEBUG' in l and '|###' in l]
    if 'Executed successfully' not in res: rows.append('SYSTEM QUERY FAILED|' + ' '.join(res.split())[-300:])
    return rows

class Watch:
    """Polls the page: toasts, dialogs, pricing progress bar. Stops when done() holds for `settle` s or at the cap."""
    def __init__(self, pg): self.pg, self.toasts, self.first_toast = pg, [], None
    def poll(self):
        for t in self.pg.locator(TOAST).all_inner_texts():
            t = ' '.join(t.replace('Press Command + F6 to navigate to the next toast notification or focusable region.', '').replace('Close', '').split())
            if t and not t.startswith('Loading') and t not in self.toasts: self.toasts.append(t); self.first_toast = self.first_toast or now()
        return {'dialog': self.pg.locator(DIALOG).count() > 0, 'refresh': self.pg.locator(REFRESH).count() > 0}
    def until(self, t0, done, settle=1.0, cap=CAP):
        ok = None
        while (now() - t0).total_seconds() < cap:
            s = self.poll()
            if done(s): ok = ok or now()
            else: ok = None
            if ok and (now() - ok).total_seconds() >= settle: return ok
            if any(w in ' '.join(self.toasts).lower() for w in ("couldn", "error", "too many", "not updated", "went wrong")):
                return now()
            time.sleep(0.05)
        return None

def failed(toasts): return any(w in ' '.join(toasts).lower() for w in ("couldn", "error", "too many", "not updated", "went wrong"))

def more_menu(pg, item):
    pg.locator('runtime_platform_actions-actions-ribbon button[title*="more actions" i], button:has-text("Show more actions")').locator('visible=true').first.click()
    mi = pg.get_by_role('menuitem', name=item).locator('visible=true').first
    mi.wait_for(timeout=20000); pg.wait_for_timeout(1500)   # menu items finish loading/shifting
    return mi

def fresh(pg):
    pg.goto(pg.url.split('?')[0]); pg.get_by_role('button', name='Reprice All').wait_for(timeout=120000); pg.wait_for_timeout(6000)

results = []
def record(step, ui_rows, sys_rows, toasts, note=''):
    results.append((step, ui_rows, sys_rows, toasts, note))
    out(f'\n=== {step} ({lines} lines) {note}')
    for r in ui_rows: out(f'UI  | {r[0]:<45} | {r[1]:<12} | {r[2]:>7} s')
    for t in toasts: out(f'MSG | {t}')
    for r in sys_rows: out(f'SYS | {r}')
    with open(os.path.join(HERE, 'results.csv'), 'a') as f:
        for r in ui_rows: f.write(f'{lines},{step},UI,"{r[0]}",{r[1]},{r[2]}\n')
        for r in sys_rows:
            p = r.split('|'); f.write(f'{lines},{step},SYS,"{p[0]}",{"|".join(p[1:])}\n')
        for t in toasts: f.write(f'{lines},{step},MSG,"{t}",,\n')

with sync_playwright() as p:
    b = p.chromium.launch(channel='chrome', headless=False)
    ctx = b.new_context(viewport={'width': 1600, 'height': 1000}); pg = ctx.new_page()
    pg.goto(login); pg.wait_for_url('**/lightning/r/Quote/**', timeout=60000)
    pg.get_by_role('button', name='Reprice All').wait_for(timeout=120000); pg.wait_for_timeout(6000)

    for step in steps:
        try:
            w = Watch(pg)
            if step == 'load':
                t0 = now(); pg.goto(pg.url.split('?')[0])
                rows_at = None
                while (now() - t0).total_seconds() < 120 and not rows_at:
                    if pg.locator('a:visible:has-text("Simple Test One Time Product")').count() >= min(lines, 5): rows_at = now()
                    time.sleep(0.05)
                record('Lines load', [('Clicked / page requested', ts(t0), '0.00'), ('UI: line rows on screen', ts(rows_at), secs(t0, rows_at) or 'TIMEOUT')], [], [])
                pg.wait_for_timeout(5000)

            elif step in ('calc', 'calcsync'):
                fresh(pg)
                t0 = now(); pg.get_by_role('button', name='Reprice All').click()
                bar_on = w.until(t0, lambda s: s['refresh'], settle=0, cap=20)
                done = w.until(t0, lambda s: not s['refresh'], settle=1.0) if bar_on else None
                name = 'Calculation (Reprice All)' if step == 'calc' else 'Calc + sync (Reprice All on synced quote)'
                record(name, [('Clicked Reprice All', ts(t0), '0.00'), ('Progress bar shown', ts(bar_on), secs(t0, bar_on)),
                              ('UI: screen free (progress bar gone)', ts(done), secs(t0, done) or 'TIMEOUT')], system_since(t0), w.toasts)

            elif step == 'sync':
                fresh(pg)
                # Large Deals / Async Opp Sync: the button is Initiate Sync (Start Sync is hidden)
                btn = pg.get_by_role('button', name='Initiate Sync')
                if not btn.count(): btn = pg.get_by_role('button', name='Start Sync')
                try:   # 26 Nov: Initiate Sync sits in the overflow (more actions) menu on this layout
                    btn = more_menu(pg, 'Initiate Sync')
                except Exception as e: out(f'DEBUG menu failed: {e}'); pg.keyboard.press('Escape')
                t0 = now(); btn.first.click()
                confirm = pg.get_by_role('button', name=re.compile(r'^(Continue|Sync|Confirm|Yes|OK)$')).locator('visible=true')
                dlg = None
                while (now() - t0).total_seconds() < 20 and not dlg and not w.toasts:
                    w.poll()
                    if confirm.count(): dlg = now()
                    time.sleep(0.05)

                if dlg:
                    pg.screenshot(path=os.path.join(HERE, f'sync_dialog_{lines}.png'))
                    out('MSG | Dialog: ' + ' '.join(pg.locator(DIALOG).first.inner_text().split())[:400])
                t1 = now()
                if dlg: confirm.first.click()
                done = w.until(t1, lambda s: not s['dialog'] and w.first_toast is not None, settle=1.0)
                record('Opp sync (Initiate Sync)', [('Clicked Initiate Sync', ts(t0), '0.00'), ('Confirm dialog shown', ts(dlg), secs(t0, dlg) or 'none'),
                                                 ('Clicked Continue', ts(t1), secs(t0, t1)),
                                                 ('UI: screen free (dialog closed, toast)', ts(done), secs(t0, done) or 'TIMEOUT'),
                                                 ('  of which after Continue', '', secs(t1, done))], system_since(t1), w.toasts)

            elif step == 'pdf':
                fresh(pg)
                ready = {}
                pg.on('requestfinished', lambda r: ready.setdefault('at', now()) if 'quoteTemplateDataViewer' in r.url else None)
                item = more_menu(pg, 'Create PDF')
                t0 = now(); item.click()
                while (now() - t0).total_seconds() < CAP and 'at' not in ready:
                    if any(f.url.startswith('chrome-extension://') for f in pg.frames): ready['at'] = now()
                    time.sleep(0.05)
                save = pg.get_by_role('button', name='Save to Quote'); save.wait_for(timeout=60000)
                prev = ready.get('at')
                pg.wait_for_timeout(1000); pg.screenshot(path=os.path.join(HERE, f'pdf_preview_{lines}.png'))
                t1 = now(); save.click()
                done = w.until(t1, lambda s: not s['dialog'] and w.first_toast is not None, settle=1.0)
                record('Create PDF', [('Clicked Create PDF', ts(t0), '0.00'), ('UI: PDF preview loaded', ts(prev), secs(t0, prev) or 'TIMEOUT'),
                                      ('Clicked Save to Quote', ts(t1), secs(t0, t1)),
                                      ('UI: saved (dialog closed, toast)', ts(done), secs(t1, done) or 'TIMEOUT')], system_since(t1), w.toasts,
                       note='(save time measured from the Save to Quote click)')

            elif step == 'clone':
                fresh(pg)
                item = more_menu(pg, 'Deep Clone')
                t0 = now(); item.click()
                pg.get_by_text('Deep Clone Quote?').wait_for(timeout=60000); dlg = now(); pg.wait_for_timeout(800)
                btn = pg.locator('section[role=dialog]:has-text("Deep Clone Quote?")').get_by_role('button', name='Deep Clone', exact=True)
                t1 = now(); btn.click()
                done = w.until(t1, lambda s: not s['dialog'] and w.first_toast is not None, settle=1.0)
                record('Quote Clone (Deep Clone)', [('Clicked Deep Clone (menu)', ts(t0), '0.00'), ('Confirm dialog shown', ts(dlg), secs(t0, dlg) or 'none'),
                                                    ('Clicked Deep Clone (confirm)', ts(t1), secs(t0, t1)),
                                                    ('UI: screen free (dialog closed, toast)', ts(done), secs(t1, done) or 'TIMEOUT')],
                       system_since(t1), w.toasts, note='(UI time measured from the confirm click)')
                pg.screenshot(path=os.path.join(HERE, f'after_clone_{lines}.png'))
                pg.goto(os.environ.get('SF_LIGHTNING', 'https://stratuscarta18.lightning.force.com') + f'/lightning/r/Quote/{qid}/view')

            elif step == 'order':
                fresh(pg)
                t0 = now(); pg.get_by_role('button', name='Create Order').click()
                # Some orgs show a confirm dialog: click its primary button if one appears
                confirm_at = None
                end = time.time() + 8
                while time.time() < end and not w.first_toast:
                    w.poll()
                    d = pg.locator(DIALOG)
                    if d.count():
                        for name in ('Create Order', 'Create', 'Continue', 'Confirm', 'Save', 'Next'):
                            bt = d.last.get_by_role('button', name=name, exact=True)
                            if bt.count(): confirm_at = now(); bt.first.click(); break
                        if confirm_at: break
                    time.sleep(0.1)
                done = w.until(t0, lambda s: not s['dialog'] and w.first_toast is not None, settle=1.0)
                ui = [('Clicked Create Order', ts(t0), '0.00')]
                if confirm_at: ui.append(('Confirmed dialog', ts(confirm_at), secs(t0, confirm_at)))
                ui.append(('UI: screen free (toast)', ts(done), secs(t0, done) or 'TIMEOUT'))
                pg.screenshot(path=os.path.join(HERE, f'after_order_{lines}.png'))
                record('Create Order', ui, system_since(t0), w.toasts)

            elif step == 'edit':
                fresh(pg)
                # Inline edit: quantity on line 1 from 1 to 2, then Save
                cell = pg.locator('[role=gridcell]:has-text("1.00"), td:has-text("1.00")').first
                cell.dblclick(); pg.wait_for_timeout(1500)
                inp = pg.locator('input:visible').last
                inp.fill('2')
                t0 = now(); inp.press('Enter')
                save = pg.get_by_role('button', name='Save')
                if save.count(): t0 = now(); save.first.click()
                done = w.until(t0, lambda s: not s['refresh'] and w.first_toast is not None, settle=1.0)
                pg.screenshot(path=os.path.join(HERE, f'after_edit_{lines}.png'))
                record('Quote Edit (line 1 quantity 1 → 2)', [('Saved edit', ts(t0), '0.00'),
                                                               ('UI: screen free (toast, no progress bar)', ts(done), secs(t0, done) or 'TIMEOUT')],
                       system_since(t0), w.toasts)
        except Exception as e:
            pg.screenshot(path=os.path.join(HERE, f'error_{step}_{lines}.png'))
            record(step, [], [], [], note=f'SCRIPT ERROR: {str(e).splitlines()[0][:200]}')
    b.close()
