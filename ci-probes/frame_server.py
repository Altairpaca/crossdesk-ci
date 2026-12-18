import os, socket, struct, sys, threading, time

SOCK = "/tmp/crossdesk-vcam-%d.sock" % os.getuid()
MAGIC_REQ = 0x31514552
MAGIC_FRAME = 0x31435643
W, H = 640, 480
Y_BYTES = W * H
UV_BYTES = W * H // 2
FRAME_BYTES = Y_BYTES + UV_BYTES
Y = bytes([145]) * Y_BYTES
UV = bytes([54, 34]) * (W * H // 4)
PAYLOAD = Y + UV
HEADER_FMT = "<IHH" + "I" * 8 + "QQ"
assert struct.calcsize(HEADER_FMT) == 56
try:
    os.unlink(SOCK)
except FileNotFoundError:
    pass
srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
srv.bind(SOCK)
srv.listen(8)
os.chmod(SOCK, 0o666)
print("SERVER_READY", SOCK, flush=True)
seq = 0
lock = threading.Lock()
def serve(conn):
    global seq
    try:
        done = 0
        while True:
            buf = b""
            while len(buf) < 4:
                chunk = conn.recv(4 - len(buf))
                if not chunk:
                    return
                buf += chunk
            (req,) = struct.unpack("<I", buf)
            if req != MAGIC_REQ:
                return
            with lock:
                seq += 1
                s = seq
            now_us = int(time.time_ns() // 1000)
            header = struct.pack(HEADER_FMT, MAGIC_FRAME, 1, 3, 0x3231564E, W, H, W, 30, 1,
                                 FRAME_BYTES, s, now_us, now_us)
            conn.sendall(header + PAYLOAD)
            done += 1
            if done == 1 or done % 60 == 0:
                print("SERVED", done, "seq", s, flush=True)
    except Exception as e:
        print("CLIENT_END", repr(e), flush=True)
    finally:
        try: conn.close()
        except Exception: pass
while True:
    conn, _ = srv.accept()
    print("ACCEPT", flush=True)
    threading.Thread(target=serve, args=(conn,), daemon=True).start()
