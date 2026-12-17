#!/usr/bin/env python3
"""
XuperProxy - transcoder HEVC/H.265 -> H.264 para Roku (canal Noris/Xuper).

Garantias de diseno:
  * UNA SOLA sesion ffmpeg: cualquier proceso ffmpeg duplicado/huerfano se mata.
  * Auto-reparacion: si ffmpeg muere, la siguiente peticion lo relanza.
  * Limpieza en arranque y periodica de procesos y directorios viejos.
  * Reintentos con backoff (el CDN rechaza tokens recien emitidos).

Endpoints:
  GET /hls?src=<b64url>&h=<b64url>&vod=1   -> playlist (crea sesion)
  GET /s/<key>/<archivo>                   -> playlist o segmento
  GET /status                              -> estado de sesiones
  GET /health                              -> ok
"""
import http.server
import socketserver
import threading
import time
import os
import sys
import json
import re
import signal
import base64
import hashlib
import subprocess
import urllib.parse
import urllib.request
import urllib.error
import shutil
import traceback

PORT     = int(os.environ.get("XUPER_PORT", "8088"))
API_BASE = os.environ.get("XUPER_API_BASE",
                          "https://eajmnp.hcgv1dt8.com/api/portalCore")
BASE     = os.environ.get("XUPER_DIR", "/var/lib/xuperproxy")
IDLE_LIVE = int(os.environ.get("XUPER_IDLE", "180"))     # 3 min sin uso
IDLE_VOD  = int(os.environ.get("XUPER_IDLE_VOD", "3600"))  # 1 h (pausas largas)
MAXSESS  = int(os.environ.get("XUPER_MAX", "1"))          # UNA sesion
SESSDIR  = os.path.join(BASE, "sess")
LOGDIR   = os.path.join(BASE, "logs")

os.makedirs(SESSDIR, exist_ok=True)
os.makedirs(LOGDIR, exist_ok=True)
OUTFILE = os.path.join(BASE, "proxy.out")

LOCK       = threading.Lock()
SPAWN_LOCK = threading.Lock()
SESS       = {}      # key -> {proc, last, dir, logf, runner, dead, vod, done}


def log(msg):
    line = "%s %s\n" % (time.strftime("%H:%M:%S"), msg)
    try:
        sys.stdout.write(line)
        sys.stdout.flush()
    except Exception:
        pass
    try:
        if os.path.getsize(OUTFILE) > 5 * 1024 * 1024:
            os.replace(OUTFILE, OUTFILE + ".1")
    except Exception:
        pass
    try:
        with open(OUTFILE, "a") as f:
            f.write(line)
    except Exception:
        pass


# --------------------------------------------------------------------- encoder
def probe(args):
    try:
        p = subprocess.run(
            ["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin",
             "-f", "lavfi", "-i", "testsrc=size=320x180:rate=1", "-frames:v", "1",
             *args, "-f", "null", "-"],
            capture_output=True, timeout=25)
        return p.returncode == 0
    except Exception:
        return False


def detect_encoder():
    if probe(["-c:v", "h264_qsv", "-look_ahead", "0"]):
        return ["-c:v", "h264_qsv", "-preset", "veryfast", "-look_ahead", "0"]
    if probe(["-vaapi_device", "/dev/dri/renderD128", "-vf", "format=nv12,hwupload",
              "-c:v", "h264_vaapi"]):
        return ["-vaapi_device", "/dev/dri/renderD128", "-vf", "format=nv12,hwupload",
                "-c:v", "h264_vaapi"]
    return ["-c:v", "libx264", "-preset", "veryfast", "-tune", "zerolatency"]


ENCODER = detect_encoder()


# --------------------------------------------------------------- process watch
def ffmpeg_pids():
    """PIDs de ffmpeg que trabajan sobre nuestro directorio (propios o clones)."""
    tag = SESSDIR
    out = []
    try:
        for pid in os.listdir("/proc"):
            if not pid.isdigit():
                continue
            try:
                with open("/proc/%s/cmdline" % pid, "rb") as f:
                    cl = f.read().replace(b"\x00", b" ").decode("utf-8", "replace")
            except Exception:
                continue
            if "ffmpeg" in cl and tag in cl:
                out.append(int(pid))
    except Exception:
        pass
    return out


def kill_pid(pid, sig=signal.SIGTERM):
    try:
        os.kill(pid, sig)
        return True
    except Exception:
        return False


def enforce_single(keeper_pid=None):
    """Mata todo ffmpeg que no sea el keeper. Devuelve cuantos mato."""
    killed = 0
    for pid in ffmpeg_pids():
        if keeper_pid is not None and pid == keeper_pid:
            continue
        if kill_pid(pid):
            killed += 1
    if killed:
        log("[limpieza] %d ffmpeg duplicado(s)/huerfano(s) terminado(s)" % killed)
    return killed


def cleanup_orphans():
    killed = enforce_single(None)
    # directorios de sesiones de corridas anteriores
    try:
        for d in os.listdir(SESSDIR):
            shutil.rmtree(os.path.join(SESSDIR, d), ignore_errors=True)
    except Exception:
        pass
    return killed


# ------------------------------------------------------------------- ffmpeg cmd
def build_cmd(src, headers, workdir, vod=False, start_num=None, start=0):
    hlines = "".join("%s: %s\r\n" % (k, v) for k, v in (headers or {}).items() if v is not None)
    cmd = ["ffmpeg", "-hide_banner", "-loglevel", "warning", "-nostdin", "-stats"]
    if hlines:
        cmd += ["-headers", hlines]
    cmd += ["-reconnect", "1", "-reconnect_streamed", "1", "-reconnect_delay_max", "5"]
    if src.lower().rstrip("/").endswith(".m3u8"):
        cmd += ["-http_persistent", "0"]
    # arranque mas rapido: no analizar mas de 3s / 3MB del origen
    cmd += ["-analyzeduration", "3000000", "-probesize", "3000000"]
    if start and start > 0:
        cmd += ["-ss", str(int(start))]
    cmd += ["-i", src,
            "-map", "0:v:0", "-map", "0:a:0?",
            *ENCODER,
            "-b:v", "2500k", "-maxrate", "3200k", "-bufsize", "5000k",
            "-g", "60",
            "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2",
            "-c:a", "aac", "-b:a", "128k", "-ac", "2",
            "-f", "hls",
            "-hls_time", "2",
            "-hls_list_size", "0" if vod else "10",
            "-hls_flags", "omit_endlist" if vod else "delete_segments+append_list+omit_endlist"]
    if start_num is not None:
        cmd += ["-start_number", str(start_num)]
    cmd += ["-hls_segment_filename", os.path.join(workdir, "seg_%05d.ts"),
            os.path.join(workdir, "out.m3u8")]
    return cmd


def max_seg_number(workdir):
    n = -1
    try:
        for f in os.listdir(workdir):
            if f.startswith("seg_") and f.endswith(".ts"):
                try:
                    n = max(n, int(f[4:-3]))
                except Exception:
                    pass
    except Exception:
        pass
    return n


def has_segments(workdir):
    try:
        return any(f.startswith("seg_") and f.endswith(".ts") for f in os.listdir(workdir))
    except Exception:
        return False


def clear_dir(workdir):
    try:
        for f in os.listdir(workdir):
            try:
                os.remove(os.path.join(workdir, f))
            except Exception:
                pass
    except Exception:
        pass


def run_with_retry(key, src, headers, workdir, vod=False, resume=False, start=0):
    delay = 0.0
    with SPAWN_LOCK:
        for attempt in range(8):
            if attempt:
                time.sleep(delay)
            clears = (attempt == 0 and not resume) or vod
            start_num = None
            if not clears:
                last = max_seg_number(workdir)
                if last >= 0:
                    start_num = last + 1
            try:
                # una sola sesion: matar cualquier otro ffmpeg
                enforce_single(None)
                if clears:
                    clear_dir(workdir)
                cmd = build_cmd(src, headers, workdir, vod, start_num, start)
                logf = open(os.path.join(LOGDIR, key + ".log"), "ab")
                logf.write(("\n=== INTENTO %d  %s ===\n"
                            % (attempt + 1, time.strftime("%H:%M:%S"))).encode())
                logf.flush()
                proc = subprocess.Popen(cmd, stdout=logf, stderr=subprocess.STDOUT,
                                        stdin=subprocess.DEVNULL)
            except Exception as e:
                log("[error] no pude lanzar ffmpeg: %s" % e)
                break

            with LOCK:
                s = SESS.get(key)
                if s is None:
                    try:
                        proc.terminate()
                    except Exception:
                        pass
                    try:
                        logf.close()
                    except Exception:
                        pass
                    return
                s["proc"] = proc
                if s["logf"]:
                    try:
                        s["logf"].close()
                    except Exception:
                        pass
                s["logf"] = logf

            t0 = time.time()
            while time.time() - t0 < 4.0:
                if proc.poll() is not None:
                    break
                time.sleep(0.25)

            if proc.poll() is None:
                log("[sesion %s] ffmpeg arriba (pid %d)" % (key, proc.pid))
                break

            rc = proc.returncode
            if vod and rc == 0 and has_segments(workdir):
                with LOCK:
                    s = SESS.get(key)
                    if s:
                        s["done"] = True
                        s["proc"] = None
                log("[sesion %s] VOD completo" % key)
                break

            delay = min(15.0, 2.0 + 3.0 * attempt)
            log("[sesion %s] intento %d fallo (rc=%s), reintento en %.0fs"
                % (key, attempt + 1, rc, delay))

    with LOCK:
        s = SESS.get(key)
        if s is not None and s["proc"] is not None and s["proc"].poll() is not None:
            s["dead"] = True
        if s is not None:
            s["runner"] = False


# --------------------------------------------------------------------- sesiones
def ensure_session(key, src, headers, vod=False, start=0):
    with LOCK:
        s = SESS.get(key)
        zombie = s is not None and s.get("dead")
    if zombie:
        kill_session(key)

    workdir = os.path.join(SESSDIR, key)
    os.makedirs(workdir, exist_ok=True)

    with LOCK:
        s = SESS.get(key)
        if s is None:
            s = {"proc": None, "last": time.time(), "dir": workdir, "logf": None,
                 "runner": False, "dead": False, "vod": vod, "done": False,
                 "start": start,
                 "src": src, "headers": headers}
            SESS[key] = s
        if src:
            s["src"] = src
            s["headers"] = headers
        alive = s["proc"] is not None and s["proc"].poll() is None
        need = not alive and not s["runner"] and not s.get("done")
        if need:
            s["runner"] = True
        s["last"] = time.time()
        workdir = s["dir"]
    if need:
        threading.Thread(target=run_with_retry, args=(key, src, headers, workdir, vod),
                         kwargs={"start": start}, daemon=True).start()
    return workdir


def kill_session(key):
    with LOCK:
        s = SESS.pop(key, None)
    if not s:
        return
    p = s.get("proc")
    if p is not None:
        try:
            p.terminate()
            for _ in range(20):
                if p.poll() is not None:
                    break
                time.sleep(0.2)
            if p.poll() is None:
                p.kill()
        except Exception:
            pass
    if s.get("logf"):
        try:
            s["logf"].close()
        except Exception:
            pass
    shutil.rmtree(s.get("dir", ""), ignore_errors=True)


def janitor():
    """Cada 10s: un solo ffmpeg vivo, sin sesiones zombie ni basura en disco."""
    while True:
        time.sleep(10)
        try:
            keep_pid = None
            victims = []
            with LOCK:
                alive = [s for s in SESS.values()
                         if s["proc"] is not None and s["proc"].poll() is None]
                if alive:
                    keep_pid = max(alive, key=lambda s: s["last"])["proc"].pid
                known = {s["dir"] for s in SESS.values()}
                if not alive and len(SESS) > 8:
                    old = sorted(SESS, key=lambda k: SESS[k]["last"])
                    victims = old[:len(SESS) - 4]
            for k in victims:
                kill_session(k)
            enforce_single(keep_pid)

            # basura: dirs de sesiones inexistentes y logs de mas de 3 dias
            now = time.time()
            try:
                for d in os.listdir(SESSDIR):
                    p = os.path.join(SESSDIR, d)
                    if p not in known and now - os.path.getmtime(p) > 120:
                        shutil.rmtree(p, ignore_errors=True)
            except Exception:
                pass
            try:
                for f in os.listdir(LOGDIR):
                    p = os.path.join(LOGDIR, f)
                    if now - os.path.getmtime(p) > 3 * 86400:
                        os.remove(p)
            except Exception:
                pass
        except Exception:
            pass


def reaper():
    while True:
        time.sleep(30)
        now = time.time()
        with LOCK:
            dead = [k for k, s in SESS.items()
                    if now - s["last"] > (IDLE_VOD if s.get("vod") else IDLE_LIVE)]
        for k in dead:
            log("[reaper] cierro sesion %s por inactividad" % k)
            kill_session(k)


threading.Thread(target=janitor, daemon=True).start()
threading.Thread(target=reaper, daemon=True).start()


# ------------------------------------------------------------------------ HTTP
def b64u(s):
    try:
        return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4)).decode("utf-8", "replace")
    except Exception:
        return s


SEGRE = re.compile(r"(?m)^(seg_\d+\.ts)$")


class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def send_response(self, code, message=None):
        if not getattr(self, "_silent", False):
            try:
                log("%s %s %s -> %d" % (self.client_address[0], self.command,
                                        self.path.split("?")[0], code))
            except Exception:
                pass
        super().send_response(code, message)

    def send_error(self, code, message=None, explain=None):
        self._silent = True
        try:
            log("%s %s %s -> %d%s" % (self.client_address[0], self.command,
                                      self.path.split("?")[0], code,
                                      (" (" + str(message) + ")") if message else ""))
        except Exception:
            pass
        super().send_error(code, message, explain)
        self._silent = False

    def do_GET(self):
        try:
            self._get()
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as e:
            log("[error] %s" % e)
            try:
                traceback.print_exc()
            except Exception:
                pass
            try:
                self.send_error(500, str(e))
            except Exception:
                pass

    def do_POST(self):
        try:
            self._post()
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as e:
            log("[error] %s" % e)
            try:
                traceback.print_exc()
            except Exception:
                pass
            try:
                self.send_error(500, str(e))
            except Exception:
                pass

    def _post(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        if path.startswith("/api"):
            self._api(path, "POST")
            return
        self.send_error(404)
        return

    def _api(self, path, method):
        length = 0
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except Exception:
            length = 0
        body = b""
        if method == "POST" and length > 0:
            body = self.rfile.read(length)
        target = API_BASE + path[4:]
        hdrs = {}
        for k in self.headers.keys():
            lk = k.lower()
            if lk in ("host", "connection", "content-length",
                      "accept-encoding", "accept"):
                continue
            hdrs[k] = self.headers[k]
        hdrs.setdefault("User-Agent", "XuperProxy/1.0")
        req = urllib.request.Request(target, data=body, headers=hdrs,
                                     method=method)
        try:
            with urllib.request.urlopen(req, timeout=45) as r:
                data = r.read()
                ctype = r.headers.get("Content-Type") or "application/json"
                self._send(r.status, ctype, data)
        except urllib.error.HTTPError as e:
            data = e.read()
            ctype = "text/plain"
            if e.headers is not None:
                ctype = e.headers.get("Content-Type") or "text/plain"
            self._send(e.code, ctype, data)
        except Exception as e:
            log("[api] error reenviando %s: %s" % (path, e))
            self._send(502, "text/plain",
                       ("proxy error: %s" % e).encode())

    def _send(self, code, ctype, body, extra=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-cache")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def _get(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        qs = urllib.parse.parse_qs(parsed.query)

        if path.startswith("/api"):
            self._api(path, "GET")
            return

        if path == "/health":
            self._send(200, "application/json",
                       json.dumps({"ok": True, "encoder": ENCODER[1]}).encode())
            return

        if path == "/status":
            with LOCK:
                rows = [[k, int(time.time() - s["last"]),
                         (s["proc"] is not None and s["proc"].poll() is None),
                         bool(s.get("dead")), bool(s.get("runner")),
                         bool(s.get("vod")), bool(s.get("done")),
                         (s["proc"].pid if s["proc"] is not None else None)]
                        for k, s in SESS.items()]
            self._send(200, "application/json", json.dumps(rows).encode())
            return

        if path == "/hls":
            src = b64u((qs.get("src") or [""])[0])
            raw_h = (qs.get("h") or [""])[0]
            try:
                headers = json.loads(b64u(raw_h)) if raw_h and raw_h != "{}" else {}
            except Exception:
                headers = {}
            if not src.startswith("http"):
                self.send_error(400, "src invalido")
                return
            vod = (qs.get("vod") or [""])[0] == "1"
            start = 0
            if vod:
                try:
                    start = max(0, int(float((qs.get("start") or ["0"])[0])))
                except Exception:
                    start = 0
            keyseed = src + ("|vod" if vod else "")
            if start > 0:
                keyseed += "|s%d" % start
            key = hashlib.md5(keyseed.encode()).hexdigest()[:12]
            workdir = ensure_session(key, src, headers, vod, start)
            playlist = os.path.join(workdir, "out.m3u8")
            deadline = time.time() + 25
            while time.time() < deadline:
                if os.path.isfile(playlist) and has_segments(workdir):
                    break
                with LOCK:
                    s = SESS.get(key)
                    gone = (s is None or s.get("dead")
                            or (s["proc"] is None and not s.get("runner")))
                if gone:
                    break
                time.sleep(0.2)
            if not os.path.isfile(playlist):
                self._send(503, "text/plain", b"transcodificando",
                           {"Retry-After": "2"})
                return
            with open(playlist, "rb") as f:
                body = f.read().decode("utf-8", "replace")
            host = self.headers.get("Host") or "127.0.0.1:%d" % PORT
            body = SEGRE.sub(lambda m: "http://%s/s/%s/%s" % (host, key, m.group(1)), body)
            with LOCK:
                sdone = SESS.get(key)
                vod_done = bool(sdone and sdone.get("vod") and sdone.get("done"))
            if vod_done and "#EXT-X-ENDLIST" not in body:
                body = body.rstrip("\n") + "\n#EXT-X-ENDLIST\n"
            self._send(200, "application/vnd.apple.mpegurl", body.encode())
            return

        if path.startswith("/s/"):
            parts = path.split("/")
            if len(parts) < 4:
                self.send_error(404)
                return
            key, fname = parts[2], parts[3]
            if ".." in fname or "/" in fname or "\\" in fname:
                self.send_error(403)
                return
            with LOCK:
                s = SESS.get(key)
                if s is not None:
                    s["last"] = time.time()
                    workdir = s["dir"]
                else:
                    workdir = None
            if workdir is None:
                # resistencia a reinicios: si la sesion no esta en memoria pero
                # sus segmentos siguen en disco, servirlos igualmente para no
                # cortar la reproduccion mientras el Roku recarga la playlist.
                diskdir = os.path.join(SESSDIR, key)
                if os.path.isdir(diskdir):
                    workdir = diskdir
                else:
                    self.send_error(404, "sesion no activa")
                    return

            # auto-reparacion: si es la playlist y ffmpeg murio, relanzar
            if fname.endswith(".m3u8"):
                revive = False
                with LOCK:
                    s = SESS.get(key)
                    if (s is not None and not s.get("done") and not s.get("runner")
                            and (s["proc"] is None or s["proc"].poll() is not None)):
                        s["runner"] = True
                        revive = True
                        src2 = s.get("src")
                        hdr2 = s.get("headers")
                        vod2 = bool(s.get("vod"))
                        start2 = int(s.get("start") or 0)
                if revive:
                    log("[sesion %s] ffmpeg caido, relanzando" % key)
                    if src2:
                        threading.Thread(target=run_with_retry,
                                         args=(key, src2, hdr2, workdir, vod2, not vod2),
                                         kwargs={"start": start2}, daemon=True).start()
                    else:
                        with LOCK:
                            s = SESS.get(key)
                            if s:
                                s["runner"] = False
                        self.send_error(503, "sesion sin origen")
                        return

            fp = os.path.join(workdir, fname)
            if not os.path.isfile(fp):
                self.send_error(404)
                return
            ctype = ("application/vnd.apple.mpegurl" if fname.endswith("m3u8")
                     else "video/mp2t")
            with open(fp, "rb") as f:
                data = f.read()
            if fname.endswith("m3u8"):
                with LOCK:
                    sd2 = SESS.get(key)
                    vod_done2 = bool(sd2 and sd2.get("vod") and sd2.get("done"))
                if vod_done2 and b"#EXT-X-ENDLIST" not in data:
                    data = data.rstrip() + b"\n#EXT-X-ENDLIST\n"
            self._send(200, ctype, data)
            return

        self.send_error(404)


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    allow_reuse_address = True
    daemon_threads = True


if __name__ == "__main__":
    cleanup_orphans()
    log("[xuper] encoder: %s" % (ENCODER,))
    log("[xuper] base: %s | max sesiones: %d | puerto: %d" % (BASE, MAXSESS, PORT))
    log("[xuper] escuchando en 0.0.0.0:%d" % PORT)
    Server(("0.0.0.0", PORT), H).serve_forever()
