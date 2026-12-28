D=$HOME/rd-sp; P=$D/p.sh
[ -s $D/e2e/pw ] || (umask 077; head -c 9 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 12 > $D/e2e/pw)
PW=$(cat $D/e2e/pw)
# app VARIANT: r155 | m0 | m1 (new build, send path 0 or 1, larger socket receive buffer)
app() { case $1 in r155) echo /work/app-r155/usr/share/rustdesk/rustdesk;; m*) echo env RD_SP=${1#m} RD_SP_RCVBUF=4194304 /work/app-sp/usr/share/rustdesk/rustdesk;; esac; }
# X NAME 'cmd'  : run as the desktop user of container NAME; XD: detached
disp() { cat $D/e2e/disp-$1 2>/dev/null || echo :99; }
X()  { local n=$1; shift; $P exec    --user 1000 -e HOME=/home/ubuntu -e DISPLAY=$(disp $n) -e LIBGL_ALWAYS_SOFTWARE=1 $n bash -c "$*"; }
XD() { local n=$1; shift; $P exec -d --user 1000 -e HOME=/home/ubuntu -e DISPLAY=$(disp $n) -e LIBGL_ALWAYS_SOFTWARE=1 $n bash -c "$*" >/dev/null; }
R()  { local n=$1; shift; $P exec $n bash -c "$*"; }
redact() { sed -E "s/$PW/<pw>/g"; }
# ask the window manager to close every RustDesk window, as a user's click on the close button does
# (xdotool windowclose destroys the X window behind the application's back, and the session goes on)
CLOSEW='for w in $(xdotool search --onlyvisible --class rustdesk 2>/dev/null); do wmctrl -i -c $w 2>/dev/null; done'
# Old log files are deleted as new ones appear, so nothing is counted "before and after": lines are selected by time.
now() { date -u '+%Y-%m-%d %H:%M:%S'; }
# since NAME PATTERN SINCE: log lines of NAME matching PATTERN stamped at or after SINCE (as printed by now), oldest first
since() { $D/e2e/it/clog.sh "$1" "$2" | awk -v s="[$3" 'substr($0, 1, 1) == "[" && substr($0, 1, 20) >= s' | sort; }
# live NAME: number of RustDesk processes of NAME that are running (an exited one whose parent has not collected it is not)
live() { X $1 "ps -eo stat,comm | awk '\$2 == \"rustdesk\" && \$1 !~ /^Z/' | wc -l"; }
