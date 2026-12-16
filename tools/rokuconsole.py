import socket, time, re

s = socket.create_connection(("192.168.1.82", 8085), timeout=6)
s.settimeout(1.0)
buf = ""
end = time.time() + 22
while time.time() < end:
    try:
        d = s.recv(16384)
        if not d:
            break
        buf += d.decode("utf-8", "replace")
    except socket.timeout:
        pass
s.close()

lines = buf.splitlines()
print("total lineas:", len(lines))
pat = re.compile(r"error|fail|unsupported|invalid|codec|exit|playback|hls|segment|buffer|stall|abr|drm", re.I)
hits = [l for l in lines if pat.search(l)]
print("--- relevantes ---")
for l in hits[-60:]:
    print(l[:230])
