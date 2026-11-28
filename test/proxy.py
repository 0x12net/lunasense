"""TCP proxy used to cut a connection: killing it closes both sides.

Usage: proxy.py LISTEN_PORT TARGET_PORT
"""
import socket, sys, threading
src, dst = int(sys.argv[1]), int(sys.argv[2])
def pipe(a, b):
    try:
        while (d := a.recv(4096)): b.sendall(d)
    except OSError: pass
    for s in (a, b):
        try: s.shutdown(socket.SHUT_RDWR)
        except OSError: pass
srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(('127.0.0.1', src)); srv.listen()
while True:
    c, _ = srv.accept(); u = socket.create_connection(('127.0.0.1', dst))
    threading.Thread(target=pipe, args=(c, u), daemon=True).start()
    threading.Thread(target=pipe, args=(u, c), daemon=True).start()
