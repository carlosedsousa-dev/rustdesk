#!/bin/bash
# inter.sh TAG VARIANT DIR MB [BASE_SECS=10] [HOSTVARIANT=VARIANT]
#   Interactivity while a file transfer runs: a remote-desktop session ctl -> host-<HOSTVARIANT> (frame counter
#   animation and key/click sink on the host, probe on the controller), then a file-transfer session between the
#   same two for one file of MB MiB (DIR = down: host -> controller, up: controller -> host). One JSON line to
#   run/inter.jsonl with the transfer figures and the latencies before and during the transfer.
. $(dirname $0)/env.sh
TAG=$1; V=$2; DIR=$3; MB=$4; BASE=${5:-10}; HV=${6:-$V}
CTL=ca; HOST=ha; ID=$(cat $D/e2e/id-$HOST)
SRC=/work/data/f$MB.bin; DST=/home/ubuntu/recv/$TAG.bin
RUN=$D/run/$TAG; rm -rf $RUN; mkdir -p $RUN; chmod 777 $RUN
if [ $DIR = down ]; then DC=$CTL; JOBS=write_jobs; JSON="{\"id\":1,\"remote\":\"$SRC\",\"to\":\"$DST\",\"show_hidden\":false,\"file_num\":0,\"is_remote\":true,\"auto_start\":true}"
else DC=$HOST; JOBS=read_jobs; JSON="{\"id\":1,\"remote\":\"$DST\",\"to\":\"$SRC\",\"show_hidden\":false,\"file_num\":0,\"is_remote\":false,\"auto_start\":true}"; fi
for c in $CTL $HOST; do R $c "pkill -f samp.p[y]; pkill -f probe.p[y]; pkill -f anim.p[y]; true"; done
X $CTL "pkill -9 -x rustdesk; true"
# A host notices a controller that went away only after about 30 s and shows 5 frames/s until then: wait that out.
if [ -f $D/run/.lastend-$HOST ]; then w=$(( 36 - ($(date +%s) - $(cat $D/run/.lastend-$HOST)) )); [ $w -gt 0 ] && sleep $w; fi
X $DC "rm -f $DST $DST.download"
X $CTL "rm -f \$HOME/.config/rustdesk/peers/$ID.toml"
XD $HOST "exec python3 /work/e2e/it/anim.py /work/run/$TAG/anim.log 50 1"
for c in $CTL $HOST; do XD $c "exec python3 /work/e2e/it/samp.py /work/run/$TAG/$c.samp $DST.download $DST"; done
sleep 1
udp() { R $1 "awk '/^Udp:/{n++; if (n==2) print \$6}' /proc/net/snmp"; }
UC0=$(udp $CTL); UH0=$(udp $HOST)
S0=$(now)
LOG=$($D/e2e/it/ctl.sh $CTL $V connect $ID)
for i in $(seq 40); do [ "$(since $CTL 'Received first video frame' "$S0" | wc -l)" -gt 0 ] && break; sleep 0.5; done
sleep 2
XD $CTL "exec python3 /work/e2e/it/probe.py /work/run/$TAG/probe.log 400 4"
for i in $(seq 40); do grep -q "^M .* start" $RUN/probe.log 2>/dev/null && break; sleep 0.5; done
sleep $BASE
printf "[info]\nusername = 'ubuntu'\nhostname = 'host'\nplatform = 'Linux'\n\n[transfer]\n%s = ['%s']\n" "$JOBS" "$JSON" | $P exec -i --user 1000 -e HOME=/home/ubuntu $CTL bash -c "cat > \$HOME/.config/rustdesk/peers/$ID.toml"
LOG2=$($D/e2e/it/ctl.sh $CTL $V file-transfer $ID)
done=0; raised=0
for i in $(seq 1500); do
  if X $DC "test -f $DST"; then done=1; break; fi
  # the transfer window opens over the remote view: bring the remote view back to the front once data flows
  if [ $raised = 0 ] && X $DC "test -f $DST.download"; then
    X $CTL "xdotool search --name 'Remote Desktop' | head -n 1 | xargs -r xdotool windowactivate" 2>/dev/null; raised=1
  fi
  sleep 0.2
done
sleep 3
R $CTL "pkill -f probe.p[y]; true"
SHA=$(X $DC "sha256sum $DST 2>/dev/null | cut -d' ' -f1")
# close the windows so that the host sees both sessions end now; a killed controller would leave it a dead
# connection that holds the next run's frame rate down until it times out
X $CTL "$CLOSEW; sleep 4; pkill -9 -x rustdesk; true"
date +%s > $D/run/.lastend-$HOST
for c in $CTL $HOST; do R $c "pkill -f samp.p[y]; pkill -f anim.p[y]; true"; done
TR=$(since $CTL 'used to establish [A-Za-z]* connection' "$S0" | tail -n 2 | grep -o 'establish [A-Za-z]*' | cut -d' ' -f2 | tr '\n' '+' | sed 's/+$//')
X $DC "rm -f $DST $DST.download"
python3 $D/e2e/it/xfer-analyze.py $TAG $CTL $HOST $DC $V $DIR $MB "$done" "$SHA" "$(cat $D/data/f$MB.bin.sha256)" "${TR:-none}" 0 > $RUN/xfer.json
T0=$(python3 -c "import json;d=json.load(open('$RUN/xfer.json'));print(d.get('t0',0))"); T1=$(python3 -c "import json;d=json.load(open('$RUN/xfer.json'));print(d.get('t1',0))")
PS=$(awk '/^M .* start/{print $2}' $RUN/probe.log)
python3 $D/e2e/it/inter-analyze.py $RUN/anim.log $RUN/probe.log ${PS:-0} $T0 before $T0 $T1 during > $RUN/inter.json
python3 - $RUN "${NETEM_LABEL:-clean}" "$HV" $(( $(udp $CTL) - UC0 )) $(( $(udp $HOST) - UH0 )) $(cut -d' ' -f1 /proc/loadavg) <<'PY' | tee -a $D/run/${RESULTS:-inter.jsonl}
import json, sys
x = json.load(open(sys.argv[1] + '/xfer.json')); i = json.load(open(sys.argv[1] + '/inter.json'))
x['net'] = sys.argv[2]; x['host_variant'] = sys.argv[3]; x['rcvbuf_errs_ctl'] = int(sys.argv[4]); x['rcvbuf_errs_host'] = int(sys.argv[5]); x['load'] = float(sys.argv[6])
for k in ('before', 'during'):
    w = i.get(k, {})
    x[k + '_fps'] = w.get('fps')
    for m in ('video_ms', 'key_ms', 'click_ms'):
        s = w.get(m, {})
        x['%s_%s_med' % (k, m)] = s.get('med'); x['%s_%s_p90' % (k, m)] = s.get('p90'); x['%s_%s_max' % (k, m)] = s.get('max'); x['%s_%s_n' % (k, m)] = s.get('n')
for k in ('keys_sent', 'keys_seen', 'clicks_sent', 'clicks_seen', 'bad_decodes', 'error'):
    if k in i: x[k] = i[k]
print(json.dumps(x))
PY
