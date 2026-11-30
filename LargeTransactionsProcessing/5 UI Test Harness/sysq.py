# Usage: sysq.py <quoteId> <start HH:MM:SS Dubai> <end HH:MM:SS Dubai>  (today)
import sys, subprocess, datetime, zoneinfo, os
HERE = os.path.dirname(os.path.abspath(__file__)); D = zoneinfo.ZoneInfo('Asia/Dubai')
def gmt(hms):
    d = datetime.datetime.combine(datetime.date.today(), datetime.time.fromisoformat(hms), D).astimezone(datetime.timezone.utc)
    return f'DateTime.newInstanceGmt({d.year},{d.month},{d.day},{d.hour},{d.minute},{d.second})'
qid, a, b = sys.argv[1:4]
apex = open(os.path.join(HERE, 'system_window.apex')).read().replace('<QID>', qid).replace('<T0>', gmt(a)).replace('<T1>', gmt(b))
tmp = os.path.join(HERE, '_win.apex'); open(tmp, 'w').write(apex)
res = subprocess.run(['sf', 'apex', 'run', '--file', tmp, '-o', os.environ.get('SF_ORG', 'CommsCloudOrg')], capture_output=True, text=True).stdout
if 'Executed successfully' not in res: print('FAILED', ' '.join(res.split())[:600])
for l in res.splitlines():
    if 'USER_DEBUG' in l and '|###' in l: print('SYS |', l.split('|###', 1)[1].replace('&#124;', '|'))
