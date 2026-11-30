# Marks failed steps (error toasts / rejected edits) in parsed rows and appends them to pass1_results.csv. Usage: finalise.py <parsed.csv>
import csv, sys
out = []
for x in csv.reader(open(sys.argv[1])):
    m = x[8]
    if x[3].startswith('Quote Edit') and (x[5] in ('SYS', 'TIMEOUT', '') or not x[6]):
        x[5], x[6], x[7], x[8] = 'FAILED', '', 'Nothing written', 'Save rejected: Resolve error - Too many Quote Line Items (no toast; error icon by Save)'
    elif 'Error notification' in m:
        x[8] = f'Error shown {x[5]} s: ' + m.split('Error notification.', 1)[1].strip()[:200]
        x[5], x[6], x[7] = 'FAILED', '', 'Nothing written'
    out.append(x)
csv.writer(open('pass1_results.csv', 'a')).writerows(out)
for x in out: print(x[1].rjust(5), x[3][:22].ljust(22), x[5].rjust(7), x[6].rjust(6))
