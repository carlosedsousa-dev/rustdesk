D=$HOME/rd-sp; P=$D/p.sh; NET=nsp; SUB=10.89.231
SRV=$(sed -n 1p $D/e2e/remote); RELAY=$(sed -n 2p $D/e2e/remote); KEYFILE=$D/e2e/remote.key
[ -s $D/e2e/pw ] || (umask 077; head -c 9 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 12 > $D/e2e/pw)
PW=$(cat $D/e2e/pw)
X()  { local n=$1; shift; $P exec    --user 1000 -e HOME=/home/ubuntu -e DISPLAY=:99 -e LIBGL_ALWAYS_SOFTWARE=1 $n bash -c "$*"; }
XD() { local n=$1; shift; $P exec -d --user 1000 -e HOME=/home/ubuntu -e DISPLAY=:99 -e LIBGL_ALWAYS_SOFTWARE=1 $n bash -c "$*" >/dev/null; }
R()  { local n=$1; shift; $P exec $n bash -c "$*"; }
RL="debug,reqwest=warn,hyper_util=warn,rustls=warn,webrtc=warn,webrtc_dtls=debug"
