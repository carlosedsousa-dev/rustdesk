#!/bin/bash
# The macOS deployment script of the client deployment documentation, word for word, run as an
# administrator runs it. Only the config string is filled in, as its comment asks.
#   release: the script downloads the latest release by itself (what happens today).
#   fix:     its curl gets a .dmg of the build with the fix instead.
# Variants of the script:
#   asis   word for word
#   getid  one more `RustDesk --get-id` right after the kill
#   slow   3 s before the kill, so that the race with root's --server is surely lost
#   both   slow and getid
#   fixed  --password again until it is accepted, wait for the killed processes, and the user's
#          files back to the user
# usage: doc.sh <release|fix> <RustDesk.app or -> <runs file>
set -u
MODE=$1; APPSRC=$2; PLAN=$3
HERE="$(cd "$(dirname "$0")" && pwd)"
RGATE_LIB_ONLY=1
. "$HERE/run.sh" "$APPSRC" "$MODE"
DOC_SHA=07b5a65de9202374b4a87de5d0d9b67c29da907d
DOC_URL="https://raw.githubusercontent.com/rustdesk/doc.rustdesk.com/$DOC_SHA/content/self-host/client-deployment/_index.en.md"
SHIM="$WORK/shim"; RUN="$WORK/run"
mkdir -p "$SHIM" "$RUN"

step "environment ($MODE)"
sw_vers; sysctl -n hw.ncpu
printf '127.0.0.1 admin.rustdesk.com rs-ny.rustdesk.com rs-sg.rustdesk.com rs-cn.rustdesk.com rs-na.rustdesk.com\n::1 admin.rustdesk.com rs-ny.rustdesk.com\n' | sudo tee -a /etc/hosts >/dev/null
sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder 2>/dev/null
"$PY" "$HERE/rdz.py" "$WORK/rdz.jsonl" >/dev/null 2>&1 &
RDZ=$!
: >"$WORK/rdz.jsonl"

step "the script"
curl -fsSL "$DOC_URL" | awk '/^## macOS Bash/{p=1} p&&/^```$/&&s{exit} p&&s{print} p&&/^```sh/{s=1}' >"$WORK/doc.orig.sh"
CFGSTR=$("$PY" -c '
import base64, json
print(base64.urlsafe_b64encode(json.dumps({"key": "E2EKEY", "host": "127.0.0.1", "api": "'"$SELF_API"'", "relay": "127.0.0.1"}).encode()).decode().rstrip("=")[::-1])')
"$PY" - "$WORK" "$CFGSTR" <<'EOP' || exit 1
import sys
w, cfg = sys.argv[1:]
s = open(w + "/doc.orig.sh").read()
def sub(s, a, b):
    assert s.count(a) == 1, (a, s.count(a))
    return s.replace(a, b)
s = sub(s, 'rustdesk_cfg="configstring"', 'rustdesk_cfg="%s"' % cfg)
kill = "kill $rdpid &> /dev/null\n"
pid = "rdpid=$(pgrep RustDesk)\n"
more = "/Applications/RustDesk.app/Contents/MacOS/RustDesk --get-id &> /dev/null\n"
getid = sub(s, kill, kill + more)
slow = sub(s, pid, "sleep 3\n" + pid)
pw = "/Applications/RustDesk.app/Contents/MacOS/RustDesk --password $rustdesk_pw &> /dev/null\n"
fixed = sub(s, pw, """for i in {1..30}; do
    [ "$(/Applications/RustDesk.app/Contents/MacOS/RustDesk --password "$rustdesk_pw")" = "Done!" ] && break
    sleep 1
done
""")
fixed = sub(fixed, kill, kill + """for i in {1..20}; do
    pgrep -x RustDesk > /dev/null || break
    sleep 0.5
done

# RustDesk ran as root here: give its files back to the user
chown -R "$(/usr/bin/stat -f %u "$HOME")" "$HOME/Library/Preferences/com.carriez.RustDesk" "$HOME/Library/Logs/RustDesk"
""")
for n, t in dict(asis=s, getid=getid, slow=slow, both=sub(getid, pid, "sleep 3\n" + pid), fixed=fixed).items():
    open("%s/doc.%s.sh" % (w, n), "w").write(t)
EOP
sed -n '/^# Run the rustdesk command/,$p' "$WORK/doc.fixed.sh"

# `open` as the script calls it, after noting what is root's at that moment.
cat >"$SHIM/open" <<EOP
#!/bin/bash
find "$USER_PREFS" "$USER_LOGS" -user 0 ! -name '*.log' 2>/dev/null | sed 's|.*/||' | sort | tr '\n' ' ' >"$WORK/at-open"
pgrep -x RustDesk | wc -l | tr -d ' ' >"$WORK/procs-at-open"
exec /usr/bin/open "\$@"
EOP
# curl gives the .dmg to test for the script's download; its look at the release page stays real.
cat >"$SHIM/curl" <<EOP
#!/bin/bash
for a in "\$@"; do [ "\$p" = --output ] && out=\$a; p=\$a; done
if [ -n "\${out:-}" ] && [ -f "$WORK/test.dmg" ]; then cp "$WORK/test.dmg" "\$out"; echo shim >>"$WORK/curl-used"; exit; fi
exec /usr/bin/curl "\$@"
EOP
chmod 755 "$SHIM"/*
if [ "$MODE" = fix ]; then
  mkdir -p "$WORK/dmg"; ditto "$APPSRC" "$WORK/dmg/RustDesk.app"
  hdiutil create -quiet -volname RustDesk -srcfolder "$WORK/dmg" -format UDZO "$WORK/test.dmg"
fi

LOAD=""
load_on() { local i; for i in $(seq 1 $(($(sysctl -n hw.ncpu) * 3))); do yes >/dev/null & LOAD="$LOAD $!"; done; }
load_off() { [ -n "$LOAD" ] && kill $LOAD 2>/dev/null; wait $LOAD 2>/dev/null; LOAD=""; }

field() { local v; v=$(sudo cat "$1" 2>/dev/null | sed -n "s/^$2 = ['\"]\(.*\)['\"]$/\1/p"); [ "$v" = "$3" ] && echo yes || echo NO; }
held() { [ "$(peek1 "$1")" = "$2" ] && echo yes || echo NO; }

# one <variant> <n> <install after it: yes|no>
# Prints one line; counts go to $WORK/tally.
one() {
  local var=$1 i=$2 inst=$3 t0 t1 root ok_srv ok_pw errs out saves v2="" r
  reset_all; sudo rm -rf "$APP"
  rm -f "$WORK/at-open" "$RUN"/*
  mark
  t0=$(date +%s)
  (cd "$RUN" && PATH="$SHIM:$PATH" bash "$WORK/doc.$var.sh") >"$WORK/doc.out" 2>&1
  t1=$(date +%s)
  wait_ipc >/dev/null; sleep 5
  root=$(cat "$WORK/at-open" 2>/dev/null || echo "open-not-seen")
  ok_srv=$(held custom-rendezvous-server 127.0.0.1); ok_pw=$(has_pw "$USER_PREFS"); errs=$(load_errors)
  out="ID printed: $(grep -qE '^RustDesk ID: [0-9]+$' "$WORK/doc.out" && echo yes || echo NO)"
  if [ "$inst" = yes ]; then
    # "Please complete install on GUI": install.scpt copies the user's files over root's.
    quit_app; install_services; wait_services >/dev/null; sleep 20
    v2=" | service installed: server holds server=$(held custom-rendezvous-server 127.0.0.1) key=$(held key E2EKEY), password in root's file: $(has_pw "$ROOT_PREFS"), "
    cli --option enable-file-transfer N >/dev/null 2>&1; sleep 2; mark; restart_server; sleep 5; wait_services >/dev/null; sleep 15
    v2="$v2 one more option and a restart: server=$(held custom-rendezvous-server 127.0.0.1) enable-file-transfer N=$(held enable-file-transfer N), load errors $(load_errors), sync errors $(sync_errors)"
  fi
  r=good; [ -n "$root" ] || [ "$ok_srv" != yes ] || [ "$ok_pw" != yes ] || [ "$errs" != 0 ] && r=BAD
  say "[$MODE] $var #$i ($((t1 - t0)) s): $r | root's when the app is opened: [${root% }] ($(cat "$WORK/procs-at-open" 2>/dev/null) RustDesk running) | $out | the app holds the server: $ok_srv | password stored: $ok_pw | load errors: $errs | $(owners)$v2"
  echo "$var $LABEL $r srv=$ok_srv pw=$ok_pw root=$([ -n "$root" ] && echo yes || echo no)" >>"$WORK/tally"
}

say "[$MODE] documentation at $DOC_SHA; macOS $(sw_vers -productVersion) $(uname -m)"
FIRST=1
# Plan lines: <label idle|load> <variant> <runs> <how many of them go on with the install>
while read -r LABEL var n ni; do
  [ -n "$LABEL" ] || continue
  step "$MODE $LABEL $var x $n"
  [ "$LABEL" = load ] && load_on
  for i in $(seq 1 "$n"); do
    one "$var" "$i" "$([ "$i" -le "$ni" ] && echo yes || echo no)" </dev/null
    if [ "$FIRST" = 1 ]; then
      FIRST=0
      say "[$MODE] build: version $("$BIN" --version 2>/dev/null | tail -1), build date $("$BIN" --build-date 2>/dev/null | tail -1), files the script downloaded: $(ls "$RUN" | tr '\n' ' '), given by the shim: $([ -f "$WORK/curl-used" ] && echo yes || echo no)"
      # The first run downloaded by itself; the others reuse that file.
      [ "$MODE" = release ] && cp "$RUN"/rustdesk-*.dmg "$WORK/test.dmg"
    fi
  done
  load_off
done <"$PLAN"
say "[$MODE] == totals (variant, load, result) =="
sort "$WORK/tally" | uniq -c | while read -r l; do say "[$MODE] $l"; done
kill "$RDZ"
reset_all
cat "$SUMMARY"
