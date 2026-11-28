"""Test MQTT broker: logs what clients send, MQTT 3.1.1 and 5.

Usage: broker.py PORT [--tls DIR [--mtls]] [--v3-only] [--deny TOPIC]
                      [--no-retain] [--no-pingresp] [--server-keepalive SECONDS]
                      [--stop-reading] [--no-puback]
"""
import argparse, socket, ssl, struct, threading

ap = argparse.ArgumentParser()
ap.add_argument('port', type=int)
ap.add_argument('--tls')            # directory with server.pem, server.key, ca.pem
ap.add_argument('--mtls', action='store_true')
ap.add_argument('--v3-only', action='store_true')
ap.add_argument('--deny')           # topic refused with PUBACK 0x87 (MQTT 5)
ap.add_argument('--no-retain', action='store_true')
ap.add_argument('--no-pingresp', action='store_true')
ap.add_argument('--server-keepalive', type=int)
ap.add_argument('--no-puback', action='store_true')  # reads, never acknowledges
ap.add_argument('--stop-reading', action='store_true')  # keeps the connection, reads nothing after CONNACK
args = ap.parse_args()

def log(*a): print(*a, flush=True)

def rx(c, n):
    d = b''
    while len(d) < n:
        x = c.recv(n - len(d))
        if not x: raise EOFError
        d += x
    return d

def rlen(c):
    m, v = 1, 0
    while True:
        b = rx(c, 1)[0]; v += (b & 127) * m; m *= 128
        if not b & 128: return v

def varint(d, i):
    m, v = 1, 0
    while True:
        b = d[i]; i += 1; v += (b & 127) * m; m *= 128
        if not b & 128: return v, i

def enc_varint(n):
    out = b''
    while True:
        b = n % 128; n //= 128
        out += bytes([b | (128 if n else 0)])
        if not n: return out

def s(d, i):
    l = struct.unpack('>H', d[i:i+2])[0]; return d[i+2:i+2+l], i+2+l

def props(d, i):
    """Returns {id: raw value} for the u32 properties we check, and the new index."""
    n, i = varint(d, i); end = i + n; found = {}
    while i < end:
        pid = d[i]; i += 1
        if pid in (0x02, 0x11, 0x18, 0x27): found[pid] = struct.unpack('>I', d[i:i+4])[0]; i += 4
        elif pid in (0x21, 0x22, 0x23, 0x13): i += 2
        elif pid in (0x01, 0x17, 0x19): i += 1
        else: raise ValueError(f'unexpected property {pid:#x}')
    return found, end

def packet(header, body): return bytes([header]) + enc_varint(len(body)) + body

def handle(c):
    v = 4
    try:
        while True:
            h = c.recv(1)
            if not h: log('closed by client'); break
            t, fl = h[0] >> 4, h[0] & 15; d = rx(c, rlen(c))
            if t == 1:
                _, i = s(d, 0); v = d[i]; flags = d[i+1]; keep = struct.unpack('>H', d[i+2:i+4])[0]; i += 4
                info = [f'v={v}', f'keepalive={keep}', f'clean={bool(flags & 2)}']
                if v == 5:
                    p, i = props(d, i)
                    if 0x11 in p: info.append(f'session_expiry={p[0x11]}')
                cid, i = s(d, i); info.insert(0, f'id={cid.decode()}')
                if flags & 4:
                    wd = ''
                    if v == 5:
                        p, i = props(d, i); wd = f' delay={p.get(0x18)}'
                    wt, i = s(d, i); wm, i = s(d, i)
                    info.append(f'will={wt.decode()}={wm.decode()} qos={(flags >> 3) & 3} retain={bool(flags & 32)}{wd}')
                if flags & 128: u, i = s(d, i); info.append(f'user={u.decode()}')
                if flags & 64: pw, i = s(d, i); info.append(f'pass={pw.decode()}')
                log('CONNECT', *info)
                if v == 5 and args.v3_only:
                    log('-> refusing MQTT 5 like a 3.1.1 broker'); c.send(b'\x20\x02\x00\x01'); break
                if v == 5:
                    pr = b'\x21\x00\x14'                      # receive maximum 20
                    pr += b'\x22\x00\x00'                     # topic alias maximum 0
                    pr += b'\x26' + b'\x00\x01k' + b'\x00\x01v'  # user property
                    if args.no_retain: pr += b'\x25\x00'
                    if args.server_keepalive: pr += b'\x13' + struct.pack('>H', args.server_keepalive)
                    c.send(packet(0x20, b'\x00\x00' + enc_varint(len(pr)) + pr))
                else:
                    c.send(b'\x20\x02\x00\x00')
                if args.stop_reading:
                    log('-> not reading anymore')
                    threading.Event().wait()
            elif t == 3:
                qos = (fl >> 1) & 3; topic, i = s(d, 0); pid = b''
                if qos: pid = d[i:i+2]; i += 2
                extra = ''
                if v == 5:
                    p, i = props(d, i)
                    if 0x02 in p: extra = f' expiry={p[0x02]}'
                log('PUBLISH', f'qos={qos}', 'R' if fl & 1 else '-', 'DUP' if fl & 8 else '', topic.decode(), d[i:].decode()[:400] + extra)
                if qos and args.no_puback:
                    pass
                elif qos:
                    if v == 5 and args.deny and topic.decode() == args.deny:
                        reason = b'not allowed'
                        c.send(packet(0x40, pid + b'\x87' + enc_varint(3 + len(reason)) + b'\x1f' + struct.pack('>H', len(reason)) + reason))
                    else:
                        c.send(b'\x40\x02' + pid)
            elif t == 12:
                log('PINGREQ')
                if not args.no_pingresp: c.send(b'\xd0\x00')
            elif t == 14:
                log('DISCONNECT', d.hex()); break
            else:
                log('unexpected packet type', t)
    except Exception as e:
        log('connection error', repr(e))
    c.close()

srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
if args.stop_reading:
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4096)  # fills up quickly
srv.bind(('127.0.0.1', args.port)); srv.listen()
ctx = None
if args.tls:
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(args.tls + '/server.pem', args.tls + '/server.key')
    if args.mtls: ctx.verify_mode = ssl.CERT_REQUIRED; ctx.load_verify_locations(args.tls + '/ca.pem')
while True:
    c, _ = srv.accept()
    if ctx:
        try:
            c = ctx.wrap_socket(c, server_side=True)
            log('TLS', c.version(), 'client cert:', (c.getpeercert() or {}).get('subject'))
        except Exception as e:
            log('TLS failed', e); c.close(); continue
    threading.Thread(target=handle, args=(c,), daemon=True).start()
