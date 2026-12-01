# Turns the Pass 2 run logs into Pass2_W27_Settings_On_results.csv (same columns as Pass 1, plus background jobs and re-sync).
# Usage: parse2.py <out.csv> <log>...   later logs replace earlier results for the same lines + test
import sys, re, csv
ORDER = ['Lines load', 'Calculation (Reprice All)', 'Opp sync (Initiate Sync)', 'Calc + sync (synced quote: line 1 Qty +1, Save, until synced message)',
         'Create PDF (preview generated)', 'Quote Clone (Deep Clone)', 'Quote Edit (Select All; Qty +1; Save)', 'Create Order (Create Single Order)']
FAIL = ("couldn", "not updated", "too many", "went wrong", "error notification", "combines more", "can't clone")
SYNC_ROWS = ('Opp products', 'Opportunity updated', 'Background job QuoteToOpportunitySync')
E4_FROM = 3000   # PDFs from 3,000 lines are ~75 KB, smaller than the 10-line PDF: no quote lines (checked after the run)

def clean(m):
    m = re.sub(r'^(Error|Success) notification\.\s*', '', m.strip())
    return re.sub(r'\s*Press Co(mmand.*)?$', '', m).strip()

rows = {}
for path in sys.argv[2:]:
    blocks = re.split(r'^##### (\d+) lines (\S+)$', open(path).read(), flags=re.M)
    for i in range(1, len(blocks), 3):
        n, q, body = int(blocks[i]), blocks[i + 1], blocks[i + 2]
        for s in re.split(r'^=== ', body, flags=re.M)[1:]:
            head = s.splitlines()[0]
            ui = {m.group(1).strip(): (m.group(2).strip(), m.group(3).strip()) for m in re.finditer(r'^UI\s*\|\s*([^|]+)\|\s*([^|]*)\|\s*([^|\n]*)', s, re.M)}
            sysr = [l.split('|') for l in re.findall(r'^SYS \| (.*)$', s, re.M) if not l.startswith('click') and l.count('|') >= 4]
            msgs = [clean(m) for m in re.findall(r'^MSG\s*\|\s*(.*)$', s, re.M) if not m.strip().startswith('Dialog:')]
            def get(k): return next((v for kk, v in ui.items() if kk.startswith(k)), ('', ''))
            def mx(rs): return max((int(r[-1]) for r in rs if r[-1].strip().isdigit()), default=None)
            jobs = [r for r in sysr if r[0].startswith('Background job') and 'QuoteToOpportunitySync' not in r[0]]
            sync = [r for r in sysr if r[0].startswith(SYNC_ROWS)]
            products = [r for r in sync if r[0].startswith('Opp products')]   # when the re-sync actually finished
            own = [r for r in sysr if not r[0].startswith(SYNC_ROWS) and not r[0].startswith('Quote header updated')]
            if head.startswith('Lines load'): t, click, uis = ORDER[0], get('Clicked')[0], get('UI: line rows')[1].replace(' s', '')
            elif head.startswith('Calculation'): t, click, uis = ORDER[1], get('Clicked')[0], get('UI: screen free')[1].replace(' s', '')
            elif head.startswith('Opp sync'): t, click, uis = ORDER[2], get('Clicked')[0], get('UI: screen free')[1].replace(' s', '')
            elif head.startswith('Calc + sync'): t, click, uis = ORDER[3], get('Clicked')[0], get('UI: screen free')[1].replace(' s', '')
            elif head.startswith('pdf'): t, click, uis = ORDER[4], get('Clicked Create')[0], get('UI: PDF preview')[1]
            elif head.startswith('clone'):
                f = get('Screen free'); t, click, uis = ORDER[5], get('Clicked Deep Clone (confirm)')[0], f[1].split()[0] if f[1] else ''
            elif head.startswith('calcsync'): t, click, uis = ORDER[3], get('Clicked Save')[0], get('Sync done')[1]
            elif head.startswith('edit'): t, click, uis = ORDER[6], get('Clicked Save')[0], get('Screen free')[1]
            elif head.startswith('order'): t, click, uis = ORDER[7], get('Clicked Create')[0], get('Screen free')[1]
            else: continue
            err = next((m for m in msgs if any(w in m.lower() for w in FAIL)), '')
            ok_msgs = [m for m in msgs if m != err]
            failed = bool(err) or not uis or 'TIMEOUT' in uis or 'Traceback' in s
            if t == ORDER[2]: system = mx(sync)
            elif t == ORDER[3] and head.startswith('calcsync'): system = mx(products)
            elif t == ORDER[4]: system = get('PDF generated')[1]
            else: system = mx(own)
            resync = mx(products) if t not in (ORDER[2], ORDER[3]) else None
            final = mx(sync)   # v7 syncs once more after its 1-minute check: the Opportunity's last update
            notes = []
            if t == ORDER[2]: notes.append('System = background QuoteToOpportunitySync job')
            if t == ORDER[4]: notes.append('System = PDF returned; Save to Quote not timed')
            if t == ORDER[4] and n >= E4_FROM: notes.append('E4: PDF saved (~75 KB, 1 page) but contains no quote lines')
            if t == ORDER[5]: notes.append('UI from Deep Clone confirm click')
            if t == ORDER[7]: notes.append(f'UI includes wizard ({get("Wizard shown")[1]} s); system from Next')
            if resync is not None: notes.append(f'Triggered re-sync: Opportunity products rewritten by {resync} s; v7 final sync done by {final} s')
            if head.startswith('calcsync'): notes.append(f'Calculation done (Processing your request gone) at {get("Calculation done")[1]} s; '
                                                         f'UI = synced message; system = Opportunity products rewritten; v7 final sync done by {final} s')
            if ok_msgs: notes.append('Messages: ' + ' / '.join(ok_msgs))
            if n == 16000: notes.append('16,000 requested, 15,000 accepted (lines above 15,000 rejected on load)')
            if 'Traceback' in s: notes.append('Script error, step re-run separately')
            if 'calcsync_' in path: notes.append('Run 05/11/2026 with re-sync v7, timed as in the manual test (replaces the Reprice All on a synced quote run, where no re-sync ran)')
            if 'v7_' in path: notes.append('Re-run 04/11/2026 with re-sync v7' + (' (first run with v6: E16)' if t == ORDER[7] else ''))
            rows[(n, t)] = ['Pass 2', n, q, t, click, 'Failed' if (failed and not (t == ORDER[4] and not err)) else 'Success',
                            '' if failed else uis, '' if system is None else f'{float(system):.2f}',
                            uis if err else '', err,
                            '; '.join(f'{r[0]} x{r[1]} @{r[3]} ({r[-1]} s)' for r in sysr),
                            '; '.join(f'{r[0].replace("Background job ", "")} {r[-1]} s' for r in jobs),
                            '' if resync is None else resync, ' | '.join(notes)]
with open(sys.argv[1], 'w', newline='') as f:
    w = csv.writer(f)
    w.writerow(['Pass', 'Lines', 'Quote Id', 'Test', 'Click (Dubai)', 'Result', 'UI screen free (s)', 'System records written (s)',
                'Error shown at (s)', 'Exact error message', 'System detail', 'Background jobs (s, click to job end)', 'Re-sync triggered (s)', 'Notes'])
    for k in sorted(rows, key=lambda k: (k[0], ORDER.index(k[1]))): w.writerow(rows[k])
print(len(rows), 'rows,', sum(r[5] == 'Failed' for r in rows.values()), 'failed')
