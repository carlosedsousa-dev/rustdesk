#!/bin/bash
# key.sh SECRET WORK OUT: both peers in containers on this runner, only the rendezvous server is elsewhere. The controller
# sends one file to a host that is the released 1.5.5, the new build, or the new build with a larger socket receive buffer
# (buf). The controller's send path is chosen by RD_SP; the kernel's default receive buffer is 208 KiB (small) or 1 MiB (big).
set -uo pipefail
S=$1; W=$2; OUT=$3; HERE=$(cd "$(dirname "$0")" && pwd); ROUNDS=${ROUNDS:-5}; MB=${MB:-128}; MODES=${LMODES:-0 1 1s8}; PATHS=${LPATHS:-lan fast}
D=$HOME/rd-sp; mkdir -p $D/e2e $D/run $D/data $OUT; chmod 777 $D/run
cp -r $HERE/. $D/e2e/; cp -f $HERE/p.sh $D/p.sh; chmod +x $D/p.sh $D/e2e/it/*.sh $D/e2e/it/*.py $D/e2e/*.sh $D/e2e/*.py $D/e2e/loginctl
(umask 077; printf '%s:48116\n%s:48117\n' "$(sed -n 1p $S)" "$(sed -n 1p $S)" > $D/e2e/remote; sed -n 2p $S > $D/e2e/remote.key)
for a in r155 sp; do cp -a $W/app-$a $D/app-$a; done
. $D/e2e/env.sh; echo "::add-mask::$PW"
IDH=$(shuf -i 200000000-899999999 -n 1); IDC=$(shuf -i 200000000-899999999 -n 1); echo "::add-mask::$IDH"; echo "::add-mask::$IDC"
sudo modprobe sch_netem || { sudo apt-get install -y -q "linux-modules-extra-$(uname -r)" > /dev/null; sudo modprobe sch_netem; }
docker build -q -t rdwre $D/e2e > /dev/null || { echo "image build failed"; exit 1; }
docker network create --subnet $SUB.0/24 $NET > /dev/null
$D/e2e/peer.sh ha 11 $IDH; $D/e2e/peer.sh ca 12 $IDC
head -c 33554432 /dev/urandom > $D/data/f32.bin; sha256sum $D/data/f32.bin | cut -d" " -f1 > $D/data/f32.bin.sha256; head -c 1000 /dev/urandom > $D/data/f.bin; SHA=$(sha256sum $D/data/f.bin | cut -c1-16); chmod -R a+rX $D/data
for c in ha ca; do $D/e2e/lopt.sh $c enable-webrtc=Y enable-udp-punch=N enable-ipv6-punch=N enable-tcp-punch=N > /dev/null; R $c "ethtool -K eth0 tso off gso off gro off > /dev/null 2>&1; true"; done
echo "cpu=$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2 | xargs) cpus=$(nproc) rmem=$(cat /proc/sys/net/core/rmem_default) source=$SHA" | tee -a $OUT/xfer.txt

# Key and video latency of a session while a file moves between the same two peers over a slow link.
host() { X ca "pkill -9 -x rustdesk; true" 2> /dev/null; X ha "pkill -9 -x rustdesk; true" 2> /dev/null; sleep 1; . $D/e2e/it/env.sh; B=$(app $1); XD ha "cd \$HOME && exec $B --server > \$HOME/logs/server.log 2>&1"; sleep 8; rm -f $D/run/.lastend-ha; }
export RESULTS=key.jsonl
ROUNDS=${KROUNDS:-6}
for r in $(seq $ROUNDS); do for sp in "rate 20mbit delay 30ms loss 0.5% limit 20000"; do
  for c in ha ca; do R $c "tc qdisc del dev eth0 root 2>/dev/null; tc qdisc add dev eth0 root netem $sp"; done
  for cell in $([ $((r % 2)) = 1 ] && echo "r155:0:up r155:1:up m1:0:up m1:1:up m0:0:down m1:1:down" || echo "m1:1:down m0:0:down m1:1:up m1:0:up r155:1:up r155:0:up"); do
    IFS=: read -r h m dir <<< "$cell"; host $h
    NETEM_LABEL="$sp" $D/e2e/it/inter.sh k-$h-$m-$dir-$r m$m $dir 32 8 $h | python3 -c "
import json,sys
for l in sys.stdin:
    if l.startswith('{'):
        d=json.loads(l); print('key', d['tag'], d.get('transport'), 'sha', d.get('sha_ok'), 'secs', d.get('secs'), 'key ms', d.get('before_key_ms_med'), '->', d.get('during_key_ms_med'), 'p90', d.get('during_key_ms_p90'), 'n', d.get('during_key_ms_n'), 'video ms', d.get('before_video_ms_med'), '->', d.get('during_video_ms_med'), 'fps', d.get('before_fps'), '->', d.get('during_fps'))
    else: print(l.strip()[:200])" | tee -a $OUT/key.txt
  done; done; done
cp $D/run/key.jsonl $OUT/ 2> /dev/null; echo "job done: $(grep -c '^key' $OUT/key.txt)"
