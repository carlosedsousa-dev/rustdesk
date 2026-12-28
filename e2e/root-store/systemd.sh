#!/bin/bash
# Linux with the real systemd, the packaged service unit and a user's desktop session: --set-id,
# --install-service and --uninstall-service under `sudo -E`, which keeps the caller's HOME, and
# under plain sudo.
#   base: the nightly .deb of master.  pr: the same .deb with the library built from the fix.
# usage, as root: systemd.sh <base|pr> <dir with rdz.py>
set -u
V=$1; HERE=$2
N=e2eu; UID_=2000; H=/home/$N
C=$H/.config; U=$C/rustdesk; R=/root/.config/rustdesk; LOGS=$H/.local/share/logs/RustDesk
W=/tmp/w; BIN=/usr/bin/rustdesk; SVC=rustdesk
CFG="host=127.0.0.1,key=,api=http://127.0.0.1:18114,relay=127.0.0.1"
mkdir -p $W; export DISPLAY=:9
say() { echo "[$V] $*" | tee -a $W/summary.txt; }
u() { sudo -u $N -H env DISPLAY=:9 XDG_RUNTIME_DIR=/run/user/$UID_ "$@"; }
# In a terminal, as an administrator types it: the child that calls systemctl needs one on stdin.
# STDIN=eof: the terminal reports the end of its input at once, as no real one does; the child then
# kills the command it started.
[ -p $W/never ] || mkfifo $W/never; exec 9<>$W/never
tty_run() {
  local c; printf -v c '%q ' "$@"
  if [ "${STDIN:-open}" = eof ]; then script -qefc "$c" /dev/null </dev/null; else script -qefc "$c" /dev/null <&9; fi | tr -d '\r\0'
  return ${PIPESTATUS[0]}
}
plain() { tty_run sudo -u $N -H env DISPLAY=:9 XDG_RUNTIME_DIR=/run/user/$UID_ sudo "$BIN" "$@"; }
keep() { tty_run sudo -u $N -H env DISPLAY=:9 XDG_RUNTIME_DIR=/run/user/$UID_ sudo -E "$BIN" "$@"; }

ipc_up() { python3 -c '
import socket,sys
s=socket.socket(socket.AF_UNIX); s.settimeout(1)
try: s.connect(sys.argv[1])
except Exception: sys.exit(1)' /tmp/RustDesk-$UID_/ipc; }
wait_ipc() { local i; for i in $(seq 1 60); do ipc_up && return 0; sleep 1; done; say "main IPC does not answer after 60 s"; return 1; }
gone() { local i; for i in $(seq 1 40); do pgrep -x rustdesk >/dev/null || return 0; sleep 0.5; done; pkill -9 -x rustdesk; sleep 1; }
svc_on() { systemctl enable -q $SVC; systemctl start $SVC; wait_ipc; sleep 8; }
svc_off() { systemctl disable -q $SVC 2>/dev/null; systemctl stop $SVC 2>/dev/null; pkill -x rustdesk; gone; }
app_on() { (cd /; u "$BIN" --server >/dev/null 2>&1 &); wait_ipc; sleep 6; }
app_off() { pkill -x rustdesk; gone; }
reset() { svc_off; systemctl reset-failed $SVC 2>/dev/null; rm -rf $C $R $H/.local /root/.local /tmp/RustDesk*; u mkdir -p $C $H/.local/share; }
# A profile RustDesk wrote itself, with a server, a password and two options; root's copy synced.
seed() {
  reset; svc_on
  plain --config "$CFG" >/dev/null 2>&1
  plain --option whitelist 127.0.0.1 >/dev/null 2>&1
  plain --password "e2e$(openssl rand -hex 8)" >/dev/null 2>&1
  sleep 4
}

peek() { local d v; d=$(mktemp -d); v=$(env HOME=$d "$BIN" "$@" 2>/dev/null | tail -1); rm -rf $d; echo "$v"; }
holds() { local k o=""; for k in whitelist custom-rendezvous-server enable-file-transfer; do o="$o $k=[$(peek --option $k)]"; done; echo "$o"; }
srv_id() { peek --get-id; }
# The ID in the user's file: a copy of the file read by a process that finds no RustDesk to ask.
file_id() {
  local d v; d=$(mktemp -d); mkdir -p $d/.config/rustdesk; cp $U/RustDesk.toml $d/.config/rustdesk/ 2>/dev/null; chown -R nobody $d
  v=$(sudo -u nobody env HOME=$d "$BIN" --get-id 2>/dev/null | tail -1); rm -rf $d; echo "$v"
}
eq() { [ -n "$1" ] && [ "$1" = "$2" ] && echo yes || echo NO; }
has() { grep -qE "^$2 = ['\"].+['\"]" "$U/$1" 2>/dev/null && echo yes || echo no; }
opt() { sed -n "s/^$1 = ['\"]\(.*\)['\"]$/\1/p" $U/RustDesk2.toml 2>/dev/null; }
files() { (cd ${1:-$U} 2>/dev/null && stat -c '%n=%U:%a' *.toml 2>/dev/null | tr '\n' ' '); }
rooted() { find $C $H/.local -user 0 ! -name '*.log' 2>/dev/null; }
left() { echo "root's in the user's directories: [$(rooted | sed "s|$H/||" | sort | tr '\n' ' ')]"; }
mark() { sleep 1; date '+%Y-%m-%d %H:%M:%S' >$W/mark; }
errs() { cat $LOGS/server/*.log 2>/dev/null | awk -v m="$(cat $W/mark)" '/^\[/ { k = substr($0, 2, 19) >= m } k' | grep -cE "${1:-Failed to load config}"; }
unit() { echo "unit: $(systemctl is-enabled $SVC 2>/dev/null), $(systemctl is-active $SVC 2>/dev/null)"; }
out1() { tail -1 | cut -c1-120; }
# use <the ID to expect>: one more option and a password through the running RustDesk, then the
# start command again.
use() {
  local want=$1 on=$2 off=$3 o
  keep --option enable-file-transfer N >/dev/null 2>&1; o=$(keep --password "e2e$(openssl rand -hex 8)" 2>&1 | out1); sleep 3
  $off; mark; $on
  say "    one more option and --password output=[$o], restarted: holds$(holds) | the wanted ID: $([ -z "$want" ] && echo n/a || eq "$(srv_id)" "$want") | password stored: $(has RustDesk.toml password) | files: $(files) | $(left) | load errors: $(errs), skipped saves: $(errs 'skipping save')"
}

say "version $($BIN --version 2>/dev/null | tail -1), built $($BIN --build-date 2>/dev/null | tail -1), library $(sha256sum /usr/share/rustdesk/lib/librustdesk.so | cut -c1-12), $(systemctl --version | head -1), PID 1 $(cat /proc/1/comm)"
say "the user's environment under sudo -E: HOME and XDG: $(u sudo -E env | grep -E '^(HOME|XDG_)' | sort | tr '\n' ' ')"
say "ExecStop: $(grep ^ExecStop= /usr/lib/systemd/system/rustdesk.service)"

set_id() {
  local m id o
  for m in keep plain; do
    say "== --set-id, the service runs, $([ $m = keep ] && echo 'sudo -E' || echo 'plain sudo') =="
    seed; mark; id=e2enew$m; o=$($m --set-id $id 2>&1 | out1); sleep 3
    say "--set-id: output=[$o] | RustDesk holds it: $(eq "$(srv_id)" $id) | files: $(files) | $(left) | load errors: $(errs)"
    use $id svc_on svc_off
  done
  say "== --set-id, no service, the user's RustDesk runs, sudo -E =="
  seed; svc_off; app_on; mark; id=e2enewapp; o=$(keep --set-id $id 2>&1 | out1); sleep 3
  say "--set-id: output=[$o] | RustDesk holds it: $(eq "$(srv_id)" $id) | files: $(files) | $(left) | load errors: $(errs)"
  use $id app_on app_off
  say "== --set-id, nothing running, a profile of the user, sudo -E =="
  seed; svc_off; id=e2enewidle; o=$(keep --set-id $id 2>&1 | out1)
  say "--set-id: output=[$o] | files: $(files) | $(left)"
  mark; app_on; say "    RustDesk started: holds$(holds) | the new ID: $(eq "$(srv_id)" $id) | load errors: $(errs)"; use "" app_on app_off
  say "== --set-id, never started, nothing running, sudo -E =="
  reset; id=e2enewnever; o=$(keep --set-id $id 2>&1 | out1)
  say "--set-id: output=[$o] | files: $(files) | $(left)"
  mark; app_on; say "    RustDesk started: the new ID: $(eq "$(srv_id)" $id) | load errors: $(errs)"; use "" app_on app_off
}

install_service() {
  local m i o rc n=0 e=0
  for m in keep plain; do
    say "== --install-service after the service was removed, $([ $m = keep ] && echo 'sudo -E' || echo 'plain sudo') =="
    seed; svc_off
    # What the app stores when the user stops the service.
    sudo -u $N sed -i "s/^\[options\]$/[options]\nstop-service = 'Y'/" $U/RustDesk2.toml
    say "before: $(unit) | stop-service=[$(opt stop-service)] | files: $(files)"
    mark; o=$($m --install-service 2>&1; echo "exit $?"); o=$(echo "$o" | tail -1)
    say "--install-service: $o | $(unit) | stop-service=[$(opt stop-service)] | files: $(files) | $(left)"
    wait_ipc; sleep 8
    say "    RustDesk started by it: holds$(holds) | files: $(files) | $(left) | load errors: $(errs), skipped saves: $(errs 'skipping save')"
    use "" svc_on svc_off
  done
  say "== --install-service, never started, sudo -E =="
  reset; mark; keep --install-service >/dev/null 2>&1
  say "--install-service: $(unit) | files: $(files) | $(left)"
  wait_ipc; sleep 8; say "    RustDesk started by it: files: $(files) | $(left) | load errors: $(errs), skipped saves: $(errs 'skipping save')"
  use "" svc_on svc_off
  say "== --install-service ten times, sudo -E: does the server it starts read the file while it is root's? =="
  seed; svc_off
  for i in $(seq 1 10); do
    sudo -u $N sed -i "/^stop-service/d; s/^\[options\]$/[options]\nstop-service = 'Y'/" $U/RustDesk2.toml
    mark; keep --install-service >/dev/null 2>&1; [ -n "$(rooted)" ] && n=$((n + 1))
    wait_ipc; sleep 4; e=$((e + $(errs))); svc_off
  done
  say "runs that left something of root's: $n of 10 | load errors in all: $e"
}

uninstall_service() {
  local m i o n=0 s=0
  for m in keep plain; do
    say "== --uninstall-service, the service runs, $([ $m = keep ] && echo 'sudo -E' || echo 'plain sudo') =="
    seed; mark
    $m --uninstall-service >$W/un.out 2>&1; o=$?
    sleep 4
    say "--uninstall-service: exit $o | $(unit) | stop-service in the user's file: [$(opt stop-service)] | RustDesk processes left: $(pgrep -x rustdesk | wc -l) | files: $(files) | $(left)"
    app_off; mark; app_on
    say "    the user starts RustDesk: holds$(holds) | password stored: $(has RustDesk.toml password) | load errors: $(errs), skipped saves: $(errs 'skipping save')"
    use "" app_on app_off
  done
  say "== --uninstall-service ten times, sudo -E =="
  seed
  for i in $(seq 1 10); do
    svc_on; keep --uninstall-service >/dev/null 2>&1; o=$?; [ $o = 0 ] || s=$((s + 1)); sleep 1
    [ -n "$(rooted)" ] && n=$((n + 1)); gone; chown -R $N:$N $C $H/.local
  done
  say "runs that ended by a signal or an error: $s of 10 | runs that left something of root's: $n of 10"
}

# Does --install-service always start the service, and --uninstall-service always remove it?
many() {
  local STDIN i on off n
  for STDIN in open eof; do
    say "== 20 x --uninstall-service, --install-service, sudo -E, terminal input: $STDIN =="
    seed; on=0; off=0; n=0; rm -rf $LOGS
    for i in $(seq 1 20); do
      keep --uninstall-service >/dev/null 2>&1; sleep 1
      [ "$(unit)" = "unit: disabled, inactive" ] && off=$((off + 1)); [ -n "$(rooted)" ] && n=$((n + 1))
      systemctl disable -q $SVC; systemctl stop $SVC; gone; systemctl reset-failed $SVC 2>/dev/null
      keep --install-service >/dev/null 2>&1; sleep 1
      [ "$(unit)" = "unit: enabled, active" ] && on=$((on + 1)); [ -n "$(rooted)" ] && n=$((n + 1))
      systemctl enable -q $SVC; systemctl start $SVC; wait_ipc; sleep 2
      [ $V = base ] && chown -R $N:$N $C $H/.local
    done
    say "removed: $off of 20 | started: $on of 20 | commands that left something of root's: $n of 40 | how the privileged child ended: $(find $H/.local /root/.local -name '*.log' -exec cat {} + 2>/dev/null | grep -oE 'waitpid status: Ok\((Exited\(Pid\([0-9]+\), -?[0-9]+|Signaled\(Pid\([0-9]+\), [A-Z]+)' | sed -E 's/Pid\([0-9]+\), //; s/waitpid status: Ok\(//' | sort | uniq -c | tr '\n' ';')"
  done
}

# --install-service alone, with every core busy.
loaded() {
  local STDIN i on n l
  seed; svc_off
  for STDIN in open eof open eof; do
    say "== 60 x --install-service, sudo -E, all cores busy, terminal input: $STDIN =="
    on=0; n=0; rm -rf $H/.local/share/logs; l=""
    for i in $(seq 1 $(($(nproc) * 4))); do yes >/dev/null & l="$l $!"; done
    for i in $(seq 1 60); do
      systemctl disable -q $SVC; systemctl stop $SVC; pkill -9 -x rustdesk; systemctl reset-failed $SVC 2>/dev/null
      keep --install-service >/dev/null 2>&1
      [ "$(systemctl is-enabled $SVC)" = enabled ] && on=$((on + 1)); [ -n "$(rooted)" ] && n=$((n + 1))
      chown -R $N:$N $C $H/.local
    done
    kill $l; wait $l 2>/dev/null
    say "service enabled: $on of 60 | commands that left something of root's: $n of 60 | how the privileged child ended: $(find $H/.local /root/.local -name '*.log' -newer $W/never -exec cat {} + 2>/dev/null | grep -oE 'waitpid status: Ok\((Exited\(Pid\([0-9]+\), -?[0-9]+|Signaled\(Pid\([0-9]+\), [A-Z]+)' | sed -E 's/Pid\([0-9]+\), //; s/waitpid status: Ok\(//' | sort | uniq -c | tr '\n' ';')"
  done
}

# --option allow-websocket starts a network test in the background, which stores its result itself,
# maybe while the command exits. The result differs from the stored one only the first time.
nat_store() {
  local i n how
  for how in idle app; do
    say "== 20 x the first --option allow-websocket Y, $([ $how = idle ] && echo 'nothing running' || echo "the user's RustDesk runs"), sudo -E =="
    seed; svc_off; rm -rf $W/prof; cp -a $U $W/prof; n=0
    for i in $(seq 1 20); do
      app_off; rm -rf $U; cp -a $W/prof $U
      [ $how = app ] && app_on
      keep --option allow-websocket Y >/dev/null 2>&1; sleep 1
      [ -n "$(rooted)" ] && { n=$((n + 1)); [ $n -le 2 ] && say "    run $i: $(left)"; }
      chown -R $N:$N $C $H/.local
    done
    say "runs that left something of root's: $n of 20"
  done
}

for s in ${ONLY:-loaded}; do echo "=========== $(date +%T) $s"; ($s); done
svc_off
