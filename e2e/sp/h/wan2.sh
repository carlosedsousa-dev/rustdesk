#!/bin/bash
# wan.sh SECRET WORK OUT TAG: file transfers between this runner and hosts on another machine across the internet. Uploads go
# to the released 1.5.5 and to the new build with each send path; downloads come from hosts with each send path to a 1.5.5
# controller here. Uploads are timed on the receiving machine. Prints times, transports and counts only.
set -uo pipefail
S=$1; W=$2; OUT=$3; TAG=$4; HERE=$(cd "$(dirname "$0")" && pwd)
mapfile -t L < "$S"; IP=${L[0]}; KEY=${L[1]}; PW=${L[2]}; declare -A ID=([r155]=${L[3]} [sp0]=${L[4]} [sp1]=${L[5]} [sb1]=${L[6]})
MB=128; ROUNDS=${ROUNDS:-8}; DROUNDS=${DROUNDS:-8}; MODES=${WMODES:-0 1}; M=($MODES)
mkdir -p "$OUT" "$W/run" "$W/data"; chmod 777 "$W/run"; cp "$HERE"/{xw.py,loginctl,spstat.py} "$W/run/"; chmod +x "$W/run/loginctl"
docker build -q -t rdwre "$HERE" > /dev/null || { echo "image build failed"; exit 1; }
docker run -d --name ctl --network host --shm-size=512m \
  --add-host rs-ny.rustdesk.com:127.0.0.1 --add-host rs-sg.rustdesk.com:127.0.0.1 --add-host rs-cn.rustdesk.com:127.0.0.1 --add-host rs-ph.rustdesk.com:127.0.0.1 \
  --add-host api.rustdesk.com:127.0.0.1 --add-host admin.rustdesk.com:127.0.0.1 \
  -v "$W:/work" -v "$W/run/loginctl:/usr/bin/loginctl:ro" rdwre sleep infinity > /dev/null
X()  { docker exec    --user 1000 -e HOME=/home/ubuntu -e DISPLAY=:99 -e LIBGL_ALWAYS_SOFTWARE=1 ctl bash -c "$*"; }
XD() { docker exec -d --user 1000 -e HOME=/home/ubuntu -e DISPLAY=:99 -e LIBGL_ALWAYS_SOFTWARE=1 ctl bash -c "$*"; }
RL="debug,reqwest=warn,hyper_util=warn,rustls=warn,webrtc=warn,webrtc_dtls=debug"
X "C=\$HOME/.config/rustdesk; mkdir -p \$C/peers \$HOME/logs \$HOME/recv
printf \"rendezvous_server = ''\nnat_type = 0\nserial = 0\n\n[options]\ncustom-rendezvous-server = '$IP:48116'\nrelay-server = '$IP:48117'\nkey = '$KEY'\nenable-lan-discovery = 'N'\nenable-check-update = 'N'\n\" > \$C/RustDesk2.toml
printf \"[options]\nenable-webrtc = 'Y'\nenable-udp-punch = 'N'\nenable-ipv6-punch = 'N'\nenable-tcp-punch = 'N'\n\" > \$C/RustDesk_local.toml
(Xvfb :99 -screen 0 1280x800x24 -nolisten tcp > /dev/null 2>&1 &); sleep 1; (openbox > /dev/null 2>&1 &)"
head -c $((MB * 1048576)) /dev/urandom > "$W/data/up.bin"; chmod a+r "$W/data/up.bin"
IF=$(ip -4 route get "$IP" | sed -n 's/.* dev \([^ ]*\).*/\1/p'); TX=/sys/class/net/$IF/statistics/tx_bytes
RTT=$(python3 - "$IP" <<'PY'
import socket, sys, time
b = 9e9
for _ in range(7):
    t = time.monotonic(); s = socket.create_connection((sys.argv[1], 48117), 10); b = min(b, time.monotonic() - t); s.close()
print('%.1f' % (b * 1000))
PY
)
echo "$TAG cpu=$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2 | xargs) cpus=$(nproc) tcp_connect_ms=$RTT source=$(sha256sum "$W/data/up.bin" | cut -c1-16)" | tee -a "$OUT/xfer.txt"
stop() { X "pkill -9 -x rustdesk; pkill -f xw.p[y]; true" 2> /dev/null; }
bd() { awk '/^Udp:/ && ++n==2 {print $6}' /proc/net/snmp; }
xfer() { # NAME HOST up|down MODE
  local n=$TAG-$1 h=$2 dir=$3 m=$4 id=${ID[$2]} res sha=- jobs json app=sp b0 rsp=$4 rbuf
  rbuf=; if [ $dir = down ]; then case $DAPP in r155) app=r155;; new) rsp=1;; buf) rsp=1; rbuf=RD_SP_RCVBUF=4194304;; esac; fi
  stop; X "rm -rf \$HOME/.local/share/logs/RustDesk \$HOME/recv/*; : > \$HOME/logs/ctl.log"; rm -f "$W/run/xw.txt"
  if [ $dir = down ]; then jobs=write_jobs; json="{\"id\":1,\"remote\":\"/work/data/f$MB.bin\",\"to\":\"/home/ubuntu/recv/$n.bin\",\"show_hidden\":false,\"file_num\":0,\"is_remote\":true,\"auto_start\":true}"
  else jobs=read_jobs; json="{\"id\":1,\"remote\":\"/home/ubuntu/recv/$n.bin\",\"to\":\"/work/data/up.bin\",\"show_hidden\":false,\"file_num\":0,\"is_remote\":false,\"auto_start\":true}"; fi
  printf "[info]\nusername = 'ubuntu'\nhostname = 'host'\nplatform = 'Linux'\n\n[transfer]\n%s = ['%s']\n" "$jobs" "$json" | docker exec -i --user 1000 ctl bash -c "cat > /home/ubuntu/.config/rustdesk/peers/$id.toml"
  local t0=$(date +%s) x0=$(cat $TX); b0=$(bd)
  [ $dir = down ] && XD "exec python3 /work/run/xw.py /home/ubuntu/recv/$n.bin /work/run/xw.txt 300"
  XD "cd \$HOME && RD_SP=$rsp $rbuf RUST_LOG=$RL exec /work/app-$app/usr/share/rustdesk/rustdesk --file-transfer $id --password $PW >> \$HOME/logs/ctl.log 2>&1"
  if [ $dir = down ]; then
    while [ $(( $(date +%s) - t0 )) -lt 320 ]; do [ -s "$W/run/xw.txt" ] && break; sleep 0.5; done
    res="$(cat "$W/run/xw.txt" 2> /dev/null || echo "secs=none") bufdrop_here=$(( $(bd) - b0 ))"; sha=$(X "sha256sum \$HOME/recv/$n.bin 2> /dev/null | cut -c1-16")
  else
    local q=0 a b; a=$(cat $TX)
    while [ $(( $(date +%s) - t0 )) -lt 320 ]; do sleep 1; b=$(cat $TX); if [ $((b - x0)) -gt $((MB * 1048576)) ] && [ $((b - a)) -lt 30000 ]; then q=$((q + 1)); else q=0; fi; a=$b; [ $q -ge 4 ] && break; done
    res="sent_mib=$(( (b - x0) / 1048576 ))"; [ $q -lt 4 ] && res="$res not_quiet"
  fi
  X "cat \$HOME/logs/ctl.log \$(find \$HOME/.local/share/logs/RustDesk -name '*.log')" > "$W/run/ctl.txt" 2> /dev/null
  if ! grep -a -q 'rendezvous server:' "$W/run/ctl.txt" || grep -a 'rendezvous server:' "$W/run/ctl.txt" | grep -q 'rustdesk\.com'; then echo "configuration not in effect, stopping"; stop; exit 1; fi
  local tr; tr=$(grep -a -o -E 'used to establish [A-Za-z0-9/ ]* connection' "$W/run/ctl.txt" | tail -1 | sed 's/used to establish //; s/ connection//; s/ /_/g')
  stop
  echo "xfer name=$n host=$h dir=$dir send=$m ctl=${DAPP:-sp} transport=${tr:-none} $res sha=$sha discarded_here=$(X "cat \$(find \$HOME/.local/share/logs/RustDesk -name '*.log')" 2> /dev/null | grep -a -c 'discarded duplicated packet') $(grep -a SPSTAT "$W/run/ctl.txt" | awk '!s[$0]++' | python3 "$W/run/spstat.py")" | tee -a "$OUT/xfer.txt"
}
sudo sysctl -q -w net.core.rmem_max=212992 net.core.rmem_default=212992; echo "$TAG receive buffer default here: $(cat /proc/sys/net/core/rmem_default)" | tee -a "$OUT/xfer.txt"
for r in $(seq $ROUNDS); do
  for h in $([ $((r % 2)) = 1 ] && echo r155 sp1 sb1 || echo sb1 sp1 r155); do for i in 0 1; do m=${M[$(( (i + r) % 2 ))]}; DAPP= xfer up-$h-$m-$r $h up $m; done; done
  for a in $([ $((r % 2)) = 1 ] && echo r155 new buf || echo buf new r155); do for i in 0 1; do m=${M[$(( (i + r) % 2 ))]}; DAPP=$a xfer down-$a-$m-$r sp$m down $m; done; done
done
docker rm -f ctl > /dev/null 2>&1
echo "transfers: $(grep -c '^xfer' "$OUT/xfer.txt"), over WebRTC: $(grep -c 'transport=WebRTC' "$OUT/xfer.txt")"
