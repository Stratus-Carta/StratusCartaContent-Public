# gp_test.py run log → results CSV (same columns as the Pass 1/2 results CSVs).
# Usage: gp_log_to_csv.py <run log> <out.csv> <pass label, e.g. "Pass 2">
import csv, re, sys, datetime
logf, out, label = sys.argv[1:4]
MSG = ("PDF creation incomplete: We couldn't generate the PDF for Quote … One of the pages has too many web elements. "
       "Open the document in PDF Preview to identify the page, remove unnecessary content, and then try again.")
rows, cur = [], None
for l in open(logf):
    l = l.rstrip('\n')
    if m := re.match(r'##### (\d+) lines (\S+)', l): cur = {'n': int(m.group(1)), 'q': m.group(2)}; rows.append(cur)
    elif l.startswith('UI|Clicked Generate PDF Document'): cur['click'] = l.split('|')[2][:8]
    elif l.startswith('UI|UI: Document Editor preview shown'): cur['ui'] = l.split('|')[3]
    elif l.startswith('SYS|PDF file saved'): cur['sys'] = l.split('|')[3]
    elif l.startswith('PDF|'): cur['pdf'] = l
    elif l.startswith('RESULT|PDF failed'): cur['fail'] = l.split('|')[3]
    elif l.startswith('RESULT|'): cur['other'] = l.split('|', 1)[1]
    elif l.startswith('ROWS|'): cur['rows'] = int(l.split('|')[1]) - 1
today = datetime.date.today().strftime('%d/%m/%Y')
with open(out, 'w', newline='') as f:
    w = csv.writer(f)
    w.writerow(['Pass', 'Lines', 'Quote Id', 'Test', 'Click (Dubai)', 'Result', 'UI screen free (s)', 'System records written (s)',
                'Error shown at (s)', 'Exact error message', 'System detail', 'Notes'])
    for r in rows:
        if 'pdf' in r:
            m = re.search(r'pages (\d+)\|product rows (\d+)', r['pdf']); pages, got = int(m.group(1)), int(m.group(2))
            full = got >= min(r['n'], 15000)
            w.writerow([label, r['n'], r['q'], 'Generate PDF Document (Document Builder)', f"{today} {r.get('click', '')}",
                        'Passed' if full else 'Failed', r.get('ui', ''), r.get('sys', ''), '', '' if full else 'PDF missing lines (no error)',
                        f"PDF Completed; {pages} pages; {got} of {r['n']} lines", f"editor preview {r.get('rows')} lines"])
        elif 'fail' in r:
            w.writerow([label, r['n'], r['q'], 'Generate PDF Document (Document Builder)', f"{today} {r.get('click', '')}", 'Failed',
                        r.get('ui', ''), '', '', MSG, f"QuoteDocument Status Failed {r['fail']} s after Create PDF; no file",
                        f"E23; editor preview {r.get('rows')} lines"])
        else:
            w.writerow([label, r['n'], r['q'], 'Generate PDF Document (Document Builder)', f"{today} {r.get('click', '')}", 'Failed',
                        r.get('ui', ''), '', '', r.get('other', 'see log'), '', 'check the log'])
print('saved', out)
