# Turns the dg_test.py logs of one pass into a results CSV, in the same layout as the Generate PDF Document CSVs.
# Usage: dg_log_to_csv.py <Pass 1|Pass 2> <quote list> <log folder> <out.csv> [date = 12/11/2026]
import csv, os, re, sys
pas, qlist, logs, out = sys.argv[1:5]; DATE = sys.argv[5] if len(sys.argv) > 5 else '12/11/2026'
HEAD = ['Pass', 'Lines', 'Quote Id', 'Test', 'Click (Dubai)', 'Result', 'UI screen free (s)', 'System records written (s)',
        'PDF attached (s)', 'Exact error message', 'System detail', 'Notes']
rows = []
for line in open(qlist):
    if not line.strip(): continue
    qid, n = line.split()
    log = open(os.path.join(logs, f'dg_{n}.log')).read().splitlines()
    get = lambda tag: [l.split('|') for l in log if l.startswith(tag + '|')]
    click = next((l[2] for l in get('UI') if l[1] == 'Clicked Next'), '')
    ui = next((l[3] for l in get('UI') if l[1].startswith('UI: flow finished')), '')
    sysd = next((l for l in get('SYS') if l[1].startswith('Document generation')), None)
    att = next((l for l in get('SYS') if l[1].startswith('PDF file attached')), None)
    pdf = next(iter(get('PDF')), None); dgp = next(iter(get('DGP')), None); res = next(iter(get('RESULT')), None)
    msgs = [l[5:].strip() for l in log if l.startswith(('MSG|', 'BELL|'))]
    detail, note, result, err = [], [], 'Failed', ''
    if dgp: detail.append(f"{dgp[1]} {dgp[3].split()[0]}; estimated size {dgp[4].split()[-1]}; large file process {dgp[5].split()[-1]}")
    if att:
        m = re.search(r'\((.+?), (\d+) bytes', att[1]); detail.append(f'{m.group(1)}, {int(m.group(2)) / 1e6:.1f} MB')
    if pdf:
        pages, rows_ = pdf[1].split()[1], int(pdf[2].split()[-1]); exp = int(pdf[3].split()[-1])
        detail.append(f'{pages} pages; {rows_:,} product rows; total {pdf[4].split()[-1]}')
        held = 15000 if (pas == 'Pass 2' and exp == 16000) else exp      # Pass 2 "16,000" quote holds 15,000 lines (E18)
        result = 'Passed' if rows_ == held else 'Failed'
        if rows_ != held: err = f'PDF has {rows_:,} of {held:,} lines'
    if res: err = '|'.join(res[1:]); result = 'Failed'
    if msgs: note.append('messages: ' + ' / '.join(msgs))
    else: note.append('no on-screen message')
    rows.append([pas, n, qid, 'Document Generation (Word template, flow)', f'{DATE} {click[:8]}', result, ui,
                 sysd[3] if sysd else '', att[3] if att else '', err, '; '.join(detail), '; '.join(note)])
w = csv.writer(open(out, 'w', newline='')); w.writerow(HEAD); w.writerows(rows)
print('saved', out, len(rows), 'rows')
