#!/bin/bash
# android-peers.sh SECRET WORK: Linux peers for the emulator, in containers on this runner. h1 = host of the head build,
# h5 = host of 1.5.5, c1 = controller.
set -uo pipefail
S=$1; W=$2; HERE=$(cd "$(dirname "$0")" && pwd)
D=$HOME/rd-wr-clock; mkdir -p $D/e2e $D/run $D/data; chmod 777 $D/run
cp -r $HERE/. $D/e2e/; chmod +x $D/e2e/*.sh $D/e2e/*.py $D/e2e/loginctl
cp -f $HERE/p.sh $D/p.sh; chmod +x $D/p.sh
(umask 077; printf '%s:48116\n%s:48117\n' "$(sed -n 1p $S)" "$(sed -n 1p $S)" > $D/e2e/remote; sed -n 2p $S > $D/e2e/remote.key)
for a in r155 head; do cp -a $W/app-$a $D/app-$a; done
. $D/e2e/env.sh
echo "::add-mask::$PW"
head -c $((32 * 1048576)) /dev/urandom > $D/data/f32.bin; chmod -R a+rX $D/data
docker build -q -t rdwre $D/e2e > /dev/null || { echo "image build failed"; exit 1; }
docker network create --subnet $SUB.0/24 $NET > /dev/null
n=11
for c in h1 h5 c1; do
  ID=$(shuf -i 200000000-899999999 -n 1); echo "::add-mask::$ID"
  $D/e2e/peer.sh $c $n $ID; n=$((n + 1))
  $D/e2e/lopt.sh $c webrtc > /dev/null
done
XD h1 "cd \$HOME && exec $(app head) --server > \$HOME/logs/server.log 2>&1"
XD h5 "cd \$HOME && exec $(app r155) --server > \$HOME/logs/server.log 2>&1"
for c in h1 h5; do
  ok=0; for i in $(seq 60); do X $c "grep -q '^key_confirmed = true' \$HOME/.config/rustdesk/RustDesk.toml" 2>/dev/null && { ok=1; break; }; sleep 1; done
  echo "$c registered: $ok"; [ $ok = 1 ] || exit 1
done
