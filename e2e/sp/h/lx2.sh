#!/bin/bash
# lx.sh SECRET WORK OUT: both peers in containers on this runner, only the rendezvous server is elsewhere. The controller
# sends one file to a host that is the released 1.5.5, the new build, or the new build with a larger socket receive buffer
# (buf). The controller's send path is chosen by RD_SP; the kernel's default receive buffer is 208 KiB (small) or 1 MiB (big).
set -uo pipefail
S=$1; W=$2; OUT=$3; HERE=$(cd "$(dirname "$0")" && pwd); ROUNDS=${ROUNDS:-5}; MB=${MB:-128}; MODES=${LMODES:-0 1 1s8}; PATHS=${LPATHS:-lan fast}
D=$HOME/rd-sp; mkdir -p $D/e2e $D/run $D/data $OUT; chmod 777 $D/run
cp -r $HERE/. $D/e2e/; cp -f $HERE/p.sh $D/p.sh; chmod +x $D/p.sh $D/e2e/*.sh $D/e2e/*.py $D/e2e/loginctl
(umask 077; printf '%s:48116\n%s:48117\n' "$(sed -n 1p $S)" "$(sed -n 1p $S)" > $D/e2e/remote; sed -n 2p $S > $D/e2e/remote.key)
for a in r155 sp; do cp -a $W/app-$a $D/app-$a; done
. $D/e2e/env.sh; echo "::add-mask::$PW"
IDH=$(shuf -i 200000000-899999999 -n 1); IDC=$(shuf -i 200000000-899999999 -n 1); echo "::add-mask::$IDH"; echo "::add-mask::$IDC"
sudo modprobe sch_netem || { sudo apt-get install -y -q "linux-modules-extra-$(uname -r)" > /dev/null; sudo modprobe sch_netem; }
docker build -q -t rdwre $D/e2e > /dev/null || { echo "image build failed"; exit 1; }
docker network create --subnet $SUB.0/24 $NET > /dev/null
$D/e2e/peer.sh ha 11 $IDH; $D/e2e/peer.sh ca 12 $IDC
head -c $((MB * 1048576)) /dev/urandom > $D/data/f.bin; SHA=$(sha256sum $D/data/f.bin | cut -c1-16); chmod -R a+rX $D/data
for c in ha ca; do $D/e2e/lopt.sh $c enable-webrtc=Y enable-udp-punch=N enable-ipv6-punch=N enable-tcp-punch=N > /dev/null; R $c "ethtool -K eth0 tso off gso off gro off > /dev/null 2>&1; true"; done
echo "cpu=$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2 | xargs) cpus=$(nproc) rmem=$(cat /proc/sys/net/core/rmem_default) source=$SHA" | tee -a $OUT/xfer.txt
host() { for c in ca ha; do X $c "pkill -9 -x rustdesk; true" 2> /dev/null; done; sleep 1
  X ha "rm -rf \$HOME/.local/share/logs/RustDesk; true"
  local e=; [ $1 = buf ] && e="RD_SP_RCVBUF=4194304"
  if [ $1 = r155 ]; then XD ha "cd \$HOME && RUST_LOG=$RL exec /work/app-r155/usr/share/rustdesk/rustdesk --server > \$HOME/logs/server.log 2>&1"
  else XD ha "cd \$HOME && RD_SP=1 $e RUST_LOG=$RL exec /work/app-sp/usr/share/rustdesk/rustdesk --server > \$HOME/logs/server.log 2>&1"; fi; sleep 8; HB=$1; }
path() { for c in ha ca; do R $c "tc qdisc del dev eth0 root 2>/dev/null; true"; done; docker update --cpu-period 5000 --cpu-quota 20000 ha > /dev/null
  case $1 in
  lan) ;;
  jit) for c in ha ca; do R $c "tc qdisc add dev eth0 root netem delay 20ms 5ms limit 20000"; done;;
  jitmild) for c in ha ca; do R $c "tc qdisc add dev eth0 root netem delay 20ms 0.3ms limit 20000"; done;;
  jitloss) for c in ha ca; do R $c "tc qdisc add dev eth0 root netem delay 50ms 10ms loss 3% limit 20000"; done;;
  loss) for c in ha ca; do R $c "tc qdisc add dev eth0 root netem delay 50ms loss 1% limit 20000"; done;;
  fast) for c in ha ca; do R $c "tc qdisc add dev eth0 root netem delay 15ms limit 20000"; done;;
  slow) for c in ha ca; do R $c "tc qdisc add dev eth0 root netem delay 15ms limit 20000"; done; docker update --cpu-period 5000 --cpu-quota ${QUOTA:-3500} ha > /dev/null;;
  bott) R ha "tc qdisc add dev eth0 root netem delay 15ms limit 20000"
        R ca "tc qdisc add dev eth0 root handle 1: netem delay 15ms limit 20000 && tc qdisc add dev eth0 parent 1:1 handle 10: tbf rate 100mbit burst 32kb latency 20ms";;
  esac; PA=$1; }
udp() { R $1 "awk '/^Udp:/ && ++n==2 {print \$2, \$5, \$6}' /proc/net/snmp"; }   # in, out, rcvbuf errors
cpu() { R $1 "awk '/^usage_usec/ {print \$2}' /sys/fs/cgroup/cpu.stat"; }
disc() { X ha "cat \$(find \$HOME/.local/share/logs/RustDesk -name '*.log') 2> /dev/null | grep -a -c 'discarded duplicated packet'"; }
send() { # MODE ROUND
  local n=$PA-$HB-$1-$2 dst=/home/ubuntu/recv/x.bin json u0 u1 o0 o1 c0 c1 s0 s1 d0 res sha tr
  X ca "pkill -9 -x rustdesk; true" 2> /dev/null; X ha "pkill -f xw.p[y]; mkdir -p \$HOME/recv; rm -f \$HOME/recv/*; true"; rm -f $D/run/xw.txt
  X ca "rm -rf \$HOME/.local/share/logs/RustDesk; : > \$HOME/logs/ctl.log"
  json="{\"id\":1,\"remote\":\"$dst\",\"to\":\"/work/data/f.bin\",\"show_hidden\":false,\"file_num\":0,\"is_remote\":false,\"auto_start\":true}"
  printf "[info]\nusername = 'ubuntu'\nhostname = 'host'\nplatform = 'Linux'\n\n[transfer]\nread_jobs = ['%s']\n" "$json" | $P exec -i --user 1000 -e HOME=/home/ubuntu ca bash -c "mkdir -p \$HOME/.config/rustdesk/peers; cat > \$HOME/.config/rustdesk/peers/$IDH.toml"
  u0=($(udp ha)); o0=($(udp ca)); c0=$(cpu ha); s0=$(cpu ca); d0=$(disc)
  XD ha "exec python3 /work/e2e/xw.py $dst /work/run/xw.txt 240"
  XD ca "cd \$HOME && RD_SP=${1%%s*} RD_SP_SUB=$(case $1 in *s*) echo ${1##*s};; *) echo 0;; esac) RUST_LOG=$RL exec /work/app-sp/usr/share/rustdesk/rustdesk --file-transfer $IDH --password $PW >> \$HOME/logs/ctl.log 2>&1"
  for i in $(seq 500); do [ -s $D/run/xw.txt ] && break; sleep 0.5; done
  res=$(cat $D/run/xw.txt 2> /dev/null || echo "secs=none"); u1=($(udp ha)); o1=($(udp ca)); c1=$(cpu ha); s1=$(cpu ca)
  sha=$(X ha "sha256sum $dst 2> /dev/null | cut -c1-16"); sleep 1
  X ca "cat \$HOME/logs/ctl.log \$(find \$HOME/.local/share/logs/RustDesk -name '*.log')" > $D/run/ctl.txt 2> /dev/null
  grep -a 'rendezvous server:' $D/run/ctl.txt | grep -q 'rustdesk\.com' && { echo "configuration not in effect, stopping"; exit 1; }
  tr=$(grep -a -o -E 'used to establish [A-Za-z0-9/ ]* connection' $D/run/ctl.txt | tail -1 | sed 's/used to establish //; s/ connection//; s/ /_/g')
  echo "xfer rmem=$RM path=$PA recv=$HB send=$1 round=$2 $res sha_ok=$([ "$sha" = $SHA ] && echo 1 || echo 0) transport=${tr:-none} sent=$((o1[1] - o0[1])) got=$((u1[0] - u0[0])) bufdrop=$((u1[2] - u0[2])) discarded=$(( $(disc) - d0 )) cpu_recv=$(( (c1 - c0) / 1000 )) cpu_send=$(( (s1 - s0) / 1000 )) $(grep -a SPSTAT $D/run/ctl.txt | awk '!s[$0]++' | python3 $D/e2e/spstat.py) load=$(cut -d' ' -f1 /proc/loadavg)" | tee -a $OUT/xfer.txt
}
if [ "${1:-}" = never ]; then exit; fi
rmem() { RM=$1; case $1 in small) n=212992;; big) n=1048576;; esac; sudo sysctl -q -w net.core.rmem_max=$n net.core.rmem_default=$n; echo "rmem $1: $(cat /proc/sys/net/core/rmem_default) in the host container: $(R ha 'cat /proc/sys/net/core/rmem_default 2>/dev/null || echo not-shown')"; }
uname -r
for r in $(seq $ROUNDS); do
  for w in ${RMEMS:-$([ $((r % 2)) = 1 ] && echo small big || echo big small)}; do rmem $w
    for h in ${RECVS:-$([ $((r % 2)) = 1 ] && echo r155 new buf || echo buf new r155)}; do
      host $h
      for p in $PATHS; do path $p; M=($MODES); for i in $(seq 0 $((${#M[@]} - 1))); do send ${M[$(( (i + r) % ${#M[@]} ))]} $r; done; done
      [ $r = 1 ] && [ $h != r155 ] && X ha "cat \$(find \$HOME/.local/share/logs/RustDesk -name '*.log') | grep -a -o 'SPBUF.*' | sort | uniq -c"
    done
  done
done
echo "job done: $(grep -c '^xfer' $OUT/xfer.txt) transfers"
