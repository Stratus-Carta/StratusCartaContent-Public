# Turns run_quote.sh logs into pass1_results.csv rows (prints them). Usage: parse_log.py <log>
import sys, re, csv
out = csv.writer(sys.stdout)
blocks = re.split(r'^##### (\d+) lines (\S+)$', open(sys.argv[1]).read(), flags=re.M)
for i in range(1, len(blocks), 3):
    n, q, body = blocks[i], blocks[i + 1], blocks[i + 2]
    secs = re.split(r'^=== ', body, flags=re.M)[1:]
    for s in secs:
        head = s.splitlines()[0]
        ui = {m.group(1).strip(): (m.group(2).strip(), m.group(3).strip()) for m in re.finditer(r'^UI\s*\|\s*([^|]+)\|\s*([^|]*)\|\s*([^|\n]*)', s, re.M)}
        sysr = [l.split('|') for l in re.findall(r'^SYS \| (.*)$', s, re.M) if not l.startswith('click') and l.count('|') >= 4]
        msg = ' / '.join(m.strip()[:120] for m in re.findall(r'^MSG\s*\|\s*(.*)$', s, re.M))
        last = max((int(r[-1]) for r in sysr if r[-1].isdigit()), default='')
        detail = '; '.join(f'{r[0]} x{r[1]} @{r[3]}' for r in sysr)
        def get(k): return next((v for kk, v in ui.items() if kk.startswith(k)), ('', ''))
        if head.startswith('Lines load'): row = ('Lines load', get('Clicked')[0], get('UI: line rows')[1].replace(' s', ''), '', 'No records written (UI only)', '')
        elif head.startswith('Calculation'): row = ('Calculation (Reprice All)', get('Clicked')[0], get('UI: screen free')[1].replace(' s', ''), last, detail, msg)
        elif head.startswith('Opp sync'): row = ('Opp sync (Start Sync)', get('Clicked Start')[0], get('UI: screen free')[1].replace(' s', ''), last, detail, f'System from Continue; {msg}')
        elif head.startswith('Calc + sync'): row = ('Calc + sync (Reprice All on synced quote)', get('Clicked')[0], get('UI: screen free')[1].replace(' s', ''), last, detail, msg)
        elif head.startswith('pdf'): g = get('UI: PDF preview'); row = ('Create PDF (preview generated)', get('Clicked Create')[0], g[1], get('PDF generated')[1], 'Saved to quote (not timed): ' + detail, msg)
        elif head.startswith('clone'):
            f = get('Screen free'); row = ('Quote Clone (Deep Clone)', get('Clicked Deep Clone (confirm)')[0], f[1].split()[0] if f[1] else 'TIMEOUT', last, detail, 'UI from confirm click; ' + msg)
        elif head.startswith('edit'): row = ('Quote Edit (Select All; Qty +1; Save)', get('Clicked Save')[0], get('Screen free')[1] or 'TIMEOUT', last, detail, msg)
        elif head.startswith('order'): row = ('Create Order (Create Single Order)', get('Clicked Create')[0], get('Screen free')[1] or 'TIMEOUT', last, detail, f'System from Next; wizard {get("Wizard shown")[1]} s; ' + msg[:80])
        else: continue
        out.writerow(['Pass 1', n, q, row[0], row[1], row[2], f'{float(row[3]):.2f}' if str(row[3]).replace('.', '').isdigit() else row[3], row[4], row[5]])
