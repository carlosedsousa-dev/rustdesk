#!/bin/bash
# jobe.sh SECRET WORK OUT: one master commit unchanged (base) and with two revisions moved (head), both peers in containers
# on this runner, only the rendezvous server is elsewhere. Transfers over several paths, builds in turn.
set -uo pipefail
S=$1; W=$2; OUT=$3; HERE=$(cd "$(dirname "$0")" && pwd)
D=$HOME/rd-wr-clock; mkdir -p $D/e2e $D/run $D/ft $D/data $OUT; chmod 777 $D/run
cp -r $HERE/. $D/e2e/; chmod +x $D/e2e/*.sh $D/e2e/*.py $D/e2e/loginctl
cp -f $HERE/p.sh $D/p.sh; chmod +x $D/p.sh
(umask 077; printf '%s:48116\n%s:48117\n' "$(sed -n 1p $S)" "$(sed -n 1p $S)" > $D/e2e/remote; sed -n 2p $S > $D/e2e/remote.key)
for a in base head; do cp -a $W/app-$a $D/app-$a; done
. $D/e2e/env.sh
echo "::add-mask::$PW"
IDH=$(shuf -i 200000000-899999999 -n 1); IDC=$(shuf -i 200000000-899999999 -n 1); echo "::add-mask::$IDH"; echo "::add-mask::$IDC"
sudo modprobe sch_netem || { sudo apt-get install -y -q "linux-modules-extra-$(uname -r)" > /dev/null; sudo modprobe sch_netem; }
docker build -q -t rdwre $D/e2e > /dev/null || { echo "image build failed"; exit 1; }
docker network create --subnet $SUB.0/24 $NET > /dev/null
$D/e2e/peer.sh ha 11 $IDH; $D/e2e/peer.sh ca 12 $IDC
for m in 32 256; do head -c $((m * 1048576)) /dev/urandom > $D/data/f$m.bin; sha256sum $D/data/f$m.bin | cut -d' ' -f1 > $D/data/f$m.bin.sha256; done; chmod -R a+rX $D/data
for c in ha ca; do $D/e2e/lopt.sh $c enable-webrtc=Y enable-udp-punch=N enable-ipv6-punch=N enable-tcp-punch=N > /dev/null; done
host() { for c in ca ha; do X $c "pkill -9 -x rustdesk; true" 2> /dev/null; R $c "tc qdisc del dev eth0 root 2>/dev/null; true"; done; sleep 1; XD ha "cd \$HOME && exec $(app $1) --server >> \$HOME/logs/server.log 2>&1"; sleep 8; }
x() { MAXWAIT=${MAXWAIT:-240} $D/e2e/xfer.sh "$@" | cut -c1-220; }
host head; NETEM= x first-head-down a head down 32
if X ca "/work/e2e/lg.sh new none 'rendezvous server:'" | grep -q 'rustdesk\.com'; then echo "configuration not in effect, stopping"; exit 1; fi
for r in 1 2 3 4 5; do
  for v in $([ $((r % 2)) = 1 ] && echo base head || echo head base); do
    host $v
    NETEM= x lan-$v-down-$r a $v down 256; NETEM= x lan-$v-up-$r a $v up 256
    for p in "delay 20ms" "delay 20ms 5ms" "delay 20ms 5ms loss 1%" "delay 50ms 10ms loss 3%" "delay 50ms loss 1%"; do
      t=$(echo "$p" | tr -d ' %' | sed 's/delay//; s/loss/L/')
      NETEM="$p" x p$t-$v-down-$r a $v down 32; NETEM="$p" x p$t-$v-up-$r a $v up 32
    done
  done
done
for c in ha ca; do X $c "/work/e2e/lg.sh new none 'chunkInit received in state'" | wc -l; done | tr '\n' ' '; echo "late INIT lines (host, controller)"
cp -r $D/run/. $OUT/ 2> /dev/null; rm -f $OUT/.lock
echo "job done: $(grep -c '^xfer' $OUT/xfer.txt) transfers"
