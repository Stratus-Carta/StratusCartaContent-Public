# Usage: wait_idle.py <quoteId> [cap seconds]. Polls until no background work is left on the quote; prints waited seconds.
import sys, subprocess, time, os
HERE = os.path.dirname(os.path.abspath(__file__))
def wait_idle(qid, cap=1500, first=10):
    time.sleep(first); t = time.time(); last = ''
    apex = open(os.path.join(HERE, 'idle.apex')).read().replace('<QID>', qid)
    tmp = os.path.join(HERE, f'_idle_{qid}.apex'); open(tmp, 'w').write(apex)
    while time.time() - t < cap:
        res = subprocess.run(['sf', 'apex', 'run', '--file', tmp, '-o', os.environ.get('SF_ORG', 'CommsCloudOrg')], capture_output=True, text=True).stdout
        line = next((l.split('|###', 1)[1].replace('&#124;', '|') for l in res.splitlines() if 'USER_DEBUG' in l and '|###IDLE' in l), '')
        last = line or last
        if line.startswith('IDLE|true'): return f'idle after {time.time() - t + first:.0f} s'
        time.sleep(10)
    return f'STILL BUSY after {cap} s: {last}'
if __name__ == '__main__':
    print('WAIT |', wait_idle(sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 1500))
