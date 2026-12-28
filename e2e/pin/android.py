#!/usr/bin/env python3
"""WebRTC sessions between an Android emulator and Linux peers in containers on the same runner. Only the rendezvous
server is elsewhere. Prints no ID, address or password; screenshots and logs go to <out dir>-raw, which is sealed.

  android.py <secret.txt> <dir with head.apk and base.apk> <out dir>
"""
import hashlib, json, os, re, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from ui import center, label, nodes

IP, KEY = open(sys.argv[1]).read().split()[:2]
APKS, OUT = os.path.abspath(sys.argv[2]), os.path.abspath(sys.argv[3])
RAW = OUT + '-raw'
PKG = 'com.carriez.flutter_hbb'
DATA = '/data/user/0/%s/app_flutter' % PKG
D = os.path.expanduser('~/rd-wr-clock')
PW = open(D + '/e2e/pw').read().strip()
PEERS = {n: open('%s/e2e/id-%s' % (D, n)).read().strip() for n in ('h1', 'h5', 'c1')}
for d in (OUT, RAW):
    os.makedirs(d, exist_ok=True)
T0 = time.time()
FAILS = []
MYID = ''
STEP = 0


def scrub(text):
    for secret in [IP, PW, KEY, MYID, ' '.join(re.findall('...?', MYID)) if MYID else ''] + list(PEERS.values()):
        if secret:
            text = text.replace(secret, '<redacted>')
    return text


def log(msg):
    line = scrub('%7.1f %s' % (time.time() - T0, msg))
    print(line, flush=True)
    with open(os.path.join(OUT, 'timeline.txt'), 'a') as f:
        f.write(line + '\n')


def check(name, ok, detail=''):
    log('%s %s%s' % ('PASS' if ok else 'FAIL', name, ' - ' + detail if detail else ''))
    if not ok:
        FAILS.append(name)


def adb(*args, timeout=120):
    try:
        return subprocess.run(('adb',) + args, capture_output=True, text=True, errors='replace', timeout=timeout).stdout
    except subprocess.TimeoutExpired:
        return ''


def sh(cmd, timeout=120):
    return adb('shell', cmd, timeout=timeout)


def dump():
    xml = os.path.join(RAW, 'cur.xml')
    for _ in range(3):
        if os.path.exists(xml):
            os.remove(xml)
        sh('uiautomator dump /sdcard/ui.xml', timeout=40)
        adb('pull', '/sdcard/ui.xml', xml, timeout=40)
        try:
            return nodes(xml)
        except Exception:
            time.sleep(1)
    return []


def keep(ns, tag):
    """The screen and its labels, for the sealed archive only."""
    global STEP
    STEP += 1
    base = os.path.join(RAW, '%02d-%s' % (STEP, tag))
    with open(base + '.txt', 'w') as f:
        for n in ns:
            f.write('%s click=%d en=%d %s "%s"\n' % (n['b'], n['click'], n['enabled'], n['cls'].split('.')[-1], label(n)))
    with open(base + '.png', 'wb') as f:
        f.write(subprocess.run(['adb', 'exec-out', 'screencap', '-p'], capture_output=True, timeout=60).stdout)


def find(ns, rx, lowest=False):
    hits = [n for n in ns if n['enabled'] and re.search(rx, label(n))]
    if not hits:
        return None
    return center(max(hits, key=lambda n: n['b'][1]) if lowest else hits[0])


def tap(xy):
    sh('input tap %d %d' % xy)


# What a first start of the service asks, in the order to answer when several show. A capture
# request offers "A single app" first; "Start" is there only once "Entire screen" is chosen.
ANSWERS = [r'^I Agree$', r'^Choose folder$', r'^USE THIS FOLDER$', r'^(ALLOW|Allow)$', r'^Skip$', r'^(Start now|Start)$',
           r'^Entire screen$', r'^A single app$', r'^(OK|Ok)$', r'^(Wait|Got it|Accept|Continue|While using the app)$']


def start_service(tag):
    sh('monkey -p %s -c android.intent.category.LAUNCHER 1' % PKG)
    time.sleep(12)
    end = time.time() + 240
    running = 0
    while time.time() < end:
        ns = dump()
        labels = [label(n) for n in ns]
        if any("Launcher isn't responding" in l for l in labels) and find(ns, r'^Close app$'):
            log('  %s: closing the launcher, which is not responding' % tag)
            tap(find(ns, r'^Close app$'))
            time.sleep(8)
            continue
        on = any(re.search(r'^Stop service$', l) for l in labels)
        hit = next((rx for rx in ANSWERS if find(ns, rx)), None)
        if on and not hit:
            running += 1
            if running >= 2:
                keep(ns, tag + '-running')
                return True
            time.sleep(2)
            continue
        if hit:
            log('  %s: answering "%s"' % (tag, [l for l in labels if re.search(hit, l)][0]))
            keep(ns, tag + '-dialog')
            tap(find(ns, hit))
        elif find(ns, r'^Start service$'):
            log('  %s: Start service' % tag)
            keep(ns, tag + '-start')
            tap(find(ns, r'^Start service$'))
        elif find(ns, r'^Share screen', lowest=True):
            tap(find(ns, r'^Share screen', lowest=True))
        else:
            keep(ns, tag + '-unknown')
            # A Settings page the app opened: back to the app. Any other screen is left alone.
            if 'com.android.settings' in sh('dumpsys window | grep mCurrentFocus'):
                sh('input keyevent 4')
        time.sleep(3)
    keep(dump(), tag + '-timeout')
    return False


def uid():
    return sh('stat -c %%u /data/user/0/%s' % PKG).strip()


def put(name, text):
    local = os.path.join(RAW, 'push-' + name)
    with open(local, 'w', newline='\n') as f:
        f.write(text)
    adb('push', local, '/data/local/tmp/' + name)
    os.remove(local)
    u = uid()
    sh('cp /data/local/tmp/%s %s/%s && rm /data/local/tmp/%s && chown %s:%s %s/%s && chmod 600 %s/%s && restorecon %s/%s'
       % (name, DATA, name, name, u, u, DATA, name, DATA, name, DATA, name))


def configure(first=True):
    if first:
        cur = sh('cat %s/RustDesk.toml 2>/dev/null' % DATA)
        lines = [l for l in cur.splitlines() if not l.startswith('password')]
        put('RustDesk.toml', "password = '%s'\n" % PW + '\n'.join(lines) + '\n')
    opts = {'custom-rendezvous-server': IP + ':48116', 'relay-server': IP + ':48117',
            'key': KEY, 'enable-lan-discovery': 'N', 'enable-check-update': 'N', 'enable-hwcodec': 'N',
            'approve-mode': 'password', 'verification-method': 'use-permanent-password'}
    put('RustDesk2.toml', "rendezvous_server = ''\nnat_type = 0\nserial = 0\n\n[options]\n"
        + ''.join("%s = '%s'\n" % kv for kv in opts.items()))
    put('RustDesk_local.toml', "[options]\nenable-webrtc = 'Y'\nenable-udp-punch = 'N'\nenable-ipv6-punch = 'N'\nenable-tcp-punch = 'N'\n")
    log('  config: %s' % ' '.join(sh('ls -Z %s/RustDesk2.toml' % DATA).split()[:1]))


def my_id():
    m = re.search(r"^id = '(\d{6,12})'", sh('cat %s/RustDesk.toml' % DATA), re.M)
    if m:
        return m.group(1)
    for n in dump():
        m = re.search(r'^ID\n([\d ]{6,16})$', label(n), re.M)
        if m:
            return m.group(1).replace(' ', '')
    return ''


def x(name, cmd, timeout=200):
    """A command as the desktop user of a container."""
    r = subprocess.run(['bash', '-c', '. %s/e2e/env.sh; X %s "$1"' % (D, name), '-', cmd], capture_output=True, text=True,
                       errors='replace', timeout=timeout)
    return r.stdout


def xd(name, cmd):
    subprocess.run(['bash', '-c', '. %s/e2e/env.sh; XD %s "$1"' % (D, name), '-', cmd], capture_output=True, timeout=60)


def app(v):
    return '/work/app-%s/usr/share/rustdesk/rustdesk' % v


def phone_logs():
    return sh("find /data/media/0 /data/user/0/%s \\( -name '*.log' -o -name 'rustdesk-*.txt' \\) -exec cat {} + 2>/dev/null; "
              "logcat -d -v raw 2>/dev/null | grep -a -E 'establish|video frame|chunkInit'" % PKG)


HOST_LOGS = 'cat $HOME/logs/server.log $HOME/.local/share/logs/RustDesk/server/*.log 2>/dev/null'
CTL_LOGS = 'cat $HOME/.local/share/logs/RustDesk/flutter_ffi/*.log 2>/dev/null'


def count(text, rx):
    return len(re.findall(rx, text))


def transport(text):
    m = re.findall(r'used to establish (\w+) connection', text)
    return m[-1] if m else 'none'


LOST = r'Reset by the peer|Peer stopped answering|peer connection state: (?:disconnected|failed)|Connection closed'


def session_to_phone(v, build):
    """A Linux controller shows the phone's screen for 20 s."""
    x('c1', 'pkill -9 -x rustdesk; rm -rf $HOME/.local/share/logs/RustDesk $HOME/.config/rustdesk/peers; true')
    xd('c1', 'cd $HOME && exec %s --connect %s --password %s > $HOME/logs/ctl.log 2>&1' % (app(v), MYID, PW))
    text = ''
    for _ in range(45):
        time.sleep(2)
        text = x('c1', CTL_LOGS)
        if 'Received first video frame' in text:
            break
    video = 'Received first video frame' in text
    lost0 = count(text, LOST)
    keep(dump(), '%s-host-session-from-%s' % (build, v))
    time.sleep(20)
    text = x('c1', CTL_LOGS)
    lost, late = count(text, LOST) - lost0, count(text, 'chunkInit received in state')
    check('%s phone as host, Linux %s controller: session' % (build, v), video and transport(text) == 'WebRTC' and lost == 0,
          'video=%s transport=%s lost in 20 s=%d late INIT errors=%d' % (video, transport(text), lost, late))
    with open(os.path.join(RAW, '%s-host-%s-ctl.log' % (build, v)), 'w') as f:
        f.write(text)
    x('c1', 'pkill -9 -x rustdesk; true')
    time.sleep(6)


# The folder the phone shares by default, as the app names it and as root sees it.
SHARED = '/storage/emulated/0/Android/data/%s/files' % PKG
PHONE_DIR = '/data/media/0/Android/data/%s/files' % PKG


def transfer_with_phone(v, build, direction):
    """32 MiB between the phone (host) and a Linux controller. down = phone -> Linux."""
    u = uid()
    src, dst = SHARED + '/f32.bin', '/home/ubuntu/recv/x.bin'
    if direction == 'down':
        adb('push', D + '/data/f32.bin', '/data/local/tmp/f32.bin', timeout=300)
        sh('cp /data/local/tmp/f32.bin %s/f32.bin; rm /data/local/tmp/f32.bin; chown %s:ext_data_rw %s/f32.bin; chmod 660 %s/f32.bin; restorecon %s/f32.bin'
           % (PHONE_DIR, u, PHONE_DIR, PHONE_DIR, PHONE_DIR))
        jobs, job = 'write_jobs', {'id': 1, 'remote': src, 'to': dst, 'is_remote': True}
    else:
        src, dst = '/work/data/f32.bin', SHARED + '/up.bin'
        sh('rm -f %s/up.bin*' % PHONE_DIR)
        jobs, job = 'read_jobs', {'id': 1, 'remote': dst, 'to': src, 'is_remote': False}
    job.update(show_hidden=False, file_num=0, auto_start=True)
    toml = "[info]\nusername = 'u'\nhostname = 'phone'\nplatform = 'Android'\n\n[transfer]\n%s = ['%s']\n" % (
        jobs, json.dumps(job, separators=(',', ':')))
    with open(D + '/run/peer.toml', 'w') as f:
        f.write(toml)
    x('c1', 'pkill -9 -x rustdesk; rm -rf $HOME/.local/share/logs/RustDesk; mkdir -p $HOME/recv $HOME/.config/rustdesk/peers; '
            'rm -f $HOME/recv/*; cat /work/run/peer.toml > $HOME/.config/rustdesk/peers/%s.toml' % MYID)
    t0 = time.time()
    xd('c1', 'cd $HOME && exec %s --file-transfer %s --password %s > $HOME/logs/ctl.log 2>&1' % (app(v), MYID, PW))
    got = ''
    for _ in range(80):
        time.sleep(3)
        got = (x('c1', 'sha256sum %s 2>/dev/null' % dst) if direction == 'down' else sh('sha256sum %s/up.bin 2>/dev/null' % PHONE_DIR)).split(' ')[0]
        if got:
            break
    if got and got != SHA32:
        time.sleep(3)
        got = (x('c1', 'sha256sum %s' % dst) if direction == 'down' else sh('sha256sum %s/up.bin' % PHONE_DIR)).split(' ')[0]
    text = x('c1', CTL_LOGS)
    check('%s phone as host, Linux %s controller: 32 MiB %s the phone' % (build, v, 'from' if direction == 'down' else 'to'),
          got == SHA32 and transport(text) == 'WebRTC',
          'sha256 equal=%s transport=%s about %d s with the start' % (got == SHA32, transport(text), time.time() - t0))
    if got != SHA32:
        keep(dump(), '%s-xfer-%s-%s' % (build, v, direction))
        with open(os.path.join(RAW, '%s-xfer-%s-%s.log' % (build, v, direction)), 'w') as f:
            f.write(text)
    x('c1', 'pkill -9 -x rustdesk; rm -f $HOME/recv/*; true')
    sh('rm -f %s/up.bin*' % PHONE_DIR)
    time.sleep(6)


def session_from_phone(peer, v, build):
    """The phone shows a Linux host's screen for 20 s."""
    sh('am force-stop ' + PKG)
    time.sleep(2)
    sh('logcat -c')
    before = phone_logs()
    h0 = count(x(peer, HOST_LOGS), 'Connection opened')
    v0, t0, l0 = count(before, 'Received first video frame'), count(before, 'used to establish'), count(before, LOST)
    sh('monkey -p %s -c android.intent.category.LAUNCHER 1' % PKG)
    time.sleep(12)
    sh("am start -a android.intent.action.VIEW -d 'rustdesk://connection/new/%s?password=%s' %s" % (PEERS[peer], PW, PKG))
    text, video = '', False
    for i in range(40):
        time.sleep(3)
        text = phone_logs()
        if count(text, 'Received first video frame') > v0:
            video = True
            break
        ns = dump()
        if i % 5 == 4:
            keep(ns, '%s-ctl-%s-wait%d' % (build, v, i))
        hit = next((rx for rx in [r'^Close app$'] + ANSWERS + [r'^Retry$'] if find(ns, rx)), None)
        if hit:
            log('  phone as controller: answering "%s"' % hit)
            tap(find(ns, hit))
    lost0 = count(text, LOST)
    time.sleep(6)
    keep(dump(), '%s-ctl-%s' % (build, v))
    time.sleep(14)
    text = phone_logs()
    tr = transport(text) if count(text, 'used to establish') > t0 else 'none'
    check('%s phone as controller, Linux %s host: session' % (build, v), video and tr == 'WebRTC' and count(text, LOST) == lost0,
          'video=%s transport=%s lost in 20 s=%d; the host opened %d connection' % (
              video, tr, count(text, LOST) - lost0, count(x(peer, HOST_LOGS), 'Connection opened') - h0))
    sh('am force-stop ' + PKG)
    time.sleep(8)


def variant(build):
    global MYID
    log('--- the %s APK' % build)
    adb('uninstall', PKG)
    log('install: %s' % adb('install', '-r', os.path.join(APKS, build + '.apk'), timeout=300).strip().splitlines()[-1:])
    for grant in ('pm grant %s android.permission.POST_NOTIFICATIONS', 'appops set %s SYSTEM_ALERT_WINDOW allow',
                  'appops set %s PROJECT_MEDIA allow'):
        sh(grant % PKG)
    sh('monkey -p %s -c android.intent.category.LAUNCHER 1' % PKG)
    time.sleep(20)
    ns = dump()
    keep(ns, build + '-first-launch')
    if find(ns, r'^Close app$'):
        tap(find(ns, r'^Close app$'))
        time.sleep(8)
    sh('am force-stop ' + PKG)
    time.sleep(2)
    configure()
    check('%s phone: the service started' % build, start_service(build))
    time.sleep(30)
    MYID = my_id()
    check('%s phone: has an ID' % build, bool(MYID))
    if MYID:
        for v in ('head', 'r155'):
            session_to_phone(v, build)
            transfer_with_phone(v, build, 'down')
            transfer_with_phone(v, build, 'up')
        for _ in range(3):
            session_to_phone('head', build)
    for peer, v in (('h1', 'head'), ('h5', 'r155'), ('h1', 'head'), ('h5', 'r155')):
        session_from_phone(peer, v, build)
    text = phone_logs()
    with open(os.path.join(RAW, build + '-phone.log'), 'w') as f:
        f.write(text)
    servers = set(re.findall(r'rendezvous server: ?(\S+)', text))
    check('%s phone: only the temporary server is in the log' % build, not any('rustdesk.com' in s for s in servers), '%d names' % len(servers))
    log('  late INIT errors on the phone: %d' % count(text, 'chunkInit received in state'))


def timed(v, direction):
    """Seconds from the first data to the finished file for 32 MiB between the phone (host) and a Linux controller."""
    if direction == 'down':
        jobs, job = 'write_jobs', {'id': 1, 'remote': SHARED + '/f32.bin', 'to': '/home/ubuntu/recv/x.bin', 'is_remote': True}
    else:
        jobs, job = 'read_jobs', {'id': 1, 'remote': SHARED + '/up.bin', 'to': '/work/data/f32.bin', 'is_remote': False}
    job.update(show_hidden=False, file_num=0, auto_start=True)
    with open(D + '/run/peer.toml', 'w') as f:
        f.write("[info]\nusername = 'u'\nhostname = 'phone'\nplatform = 'Android'\n\n[transfer]\n%s = ['%s']\n" % (
            jobs, json.dumps(job, separators=(',', ':'))))
    sh('rm -f %s/up.bin*' % PHONE_DIR)
    x('c1', 'pkill -9 -x rustdesk; rm -rf $HOME/.local/share/logs/RustDesk; mkdir -p $HOME/recv $HOME/.config/rustdesk/peers; '
            'rm -f $HOME/recv/* /work/run/xw.txt; cat /work/run/peer.toml > $HOME/.config/rustdesk/peers/%s.toml' % MYID)
    start = 'cd $HOME && exec %s --file-transfer %s --password %s > $HOME/logs/ctl.log 2>&1' % (app(v), MYID, PW)
    if direction == 'down':
        xd('c1', 'exec python3 /work/e2e/xw.py /home/ubuntu/recv/x.bin /work/run/xw.txt 200')
        xd('c1', start)
        secs = ''
        for _ in range(420):
            time.sleep(0.5)
            secs = (re.findall(r'secs=(\S+)', x('c1', 'cat /work/run/xw.txt 2>/dev/null')) or [''])[0]
            if secs:
                break
        got = x('c1', 'sha256sum $HOME/recv/x.bin 2>/dev/null').split(' ')[0]
    else:
        # The phone's own clock: the first moment a part file is there, and the moment the finished one is.
        p = subprocess.Popen(['adb', 'shell', 'cd %s; n=0; while [ $n -lt 4000 ]; do ls up.bin* >/dev/null 2>&1 && break; n=$((n+1)); sleep 0.05; done; '
                              'date +%%s.%%N; n=0; while [ $n -lt 4000 ]; do [ -e up.bin ] && break; n=$((n+1)); sleep 0.05; done; date +%%s.%%N' % PHONE_DIR],
                             stdout=subprocess.PIPE, text=True)
        xd('c1', start)
        try:
            t = p.communicate(timeout=430)[0].split()
        except subprocess.TimeoutExpired:
            p.kill()
            t = []
        secs = '%.2f' % (float(t[1]) - float(t[0])) if len(t) == 2 else 'none'
        got = sh('sha256sum %s/up.bin' % PHONE_DIR).split(' ')[0]
    tr = transport(x('c1', CTL_LOGS))
    x('c1', 'pkill -9 -x rustdesk; true')
    time.sleep(3)
    return secs, got == SHA32, tr


def rounds(order):
    """Both APKs in turn, installed over each other with the settings kept."""
    global MYID
    fresh = True
    for n, build in enumerate(order):
        sh('am force-stop ' + PKG)
        log('--- round %d: %s, %s' % (n + 1, build, adb('install', '-r', os.path.join(APKS, build + '.apk'), timeout=300).strip().splitlines()[-1:]))
        if fresh:
            for grant in ('pm grant %s android.permission.POST_NOTIFICATIONS', 'appops set %s SYSTEM_ALERT_WINDOW allow', 'appops set %s PROJECT_MEDIA allow'):
                sh(grant % PKG)
            sh('monkey -p %s -c android.intent.category.LAUNCHER 1' % PKG)
            time.sleep(20)
            sh('am force-stop ' + PKG)
            time.sleep(2)
            configure()
        up_ = start_service('%s-%d' % (build, n + 1))
        time.sleep(20)
        MYID = my_id()
        check('round %d: %s serves' % (n + 1, build), up_ and bool(MYID))
        if fresh:
            u = uid()
            adb('push', D + '/data/f32.bin', '/data/local/tmp/f32.bin', timeout=300)
            sh('mv /data/local/tmp/f32.bin %s/f32.bin; chown %s:ext_data_rw %s/f32.bin; chmod 660 %s/f32.bin; restorecon %s/f32.bin'
               % (PHONE_DIR, u, PHONE_DIR, PHONE_DIR, PHONE_DIR))
            fresh = False
        timed('head', 'down')  # not counted: the first transfer after a start
        for r in range(3):
            for v in ('head', 'r155'):
                for direction in ('down', 'up'):
                    secs, same, tr = timed(v, direction)
                    log('XFER round=%d phone=%s linux=%s dir=%s secs=%s sha=%s transport=%s load=%.1f' % (
                        n + 1, build, v, direction, secs, same, tr, os.getloadavg()[0]))
                    if not same or tr != 'WebRTC':
                        FAILS.append('transfer in round %d' % (n + 1))


for h in ('h1', 'h5'):
    xd(h, 'exec python3 /work/e2e/anim.py /work/run/anim-%s.log 50 1' % h)
SHA32 = hashlib.sha256(open(D + '/data/f32.bin', 'rb').read()).hexdigest()
adb('wait-for-device')
log('Android %s, API %s, %s' % (sh('getprop ro.build.version.release').strip(), sh('getprop ro.build.version.sdk').strip(),
                                sh('getprop ro.product.cpu.abi').strip()))
sh('settings put secure immersive_mode_confirmations confirmed')
adb('root')
time.sleep(3)
adb('wait-for-device')
time.sleep(45)
if len(sys.argv) > 4 and sys.argv[4] == 'rounds':
    rounds(sys.argv[5:])
else:
    for b in (sys.argv[4:] or ['head', 'base']):
        variant(b)
log('%d checks failed%s' % (len(FAILS), ': ' + '; '.join(FAILS) if FAILS else ''))
sys.exit(1 if FAILS else 0)
