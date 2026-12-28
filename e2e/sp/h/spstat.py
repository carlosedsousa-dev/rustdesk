#!/usr/bin/env python3
# spstat.py < log: one line for the SPSTAT lines of one transfer
import re, sys, statistics as st
r = [dict((k, int(v)) for k, v in re.findall(r'(\w+)=(\d+)', l[l.index('SPSTAT'):])) for l in sys.stdin.read().splitlines() if 'SPSTAT' in l]
if not r: print('spstat=none'); sys.exit()
ms = sum(x['ms'] for x in r); l = r[-1]
print('mode=%d fr=%d t3=%d dup=%d srtt=%d rto=%d reo=%d maxbatch=%d bigs=%d meanbatch=%.1f busy=%.2f inflight_kb=%d' % (l['mode'], l['fr'], l['t3'], l['dup'], st.median(x['srtt'] for x in r), st.median(x['rto'] for x in r),
    max(x['reo'] for x in r), max(x['max'] for x in r), sum(x['big'] for x in r), sum(x['pkts'] for x in r) / max(1, sum(x['loops'] for x in r)), sum(x['busy_ms'] for x in r) / ms, st.median(x['inflight'] for x in r) / 1024))
