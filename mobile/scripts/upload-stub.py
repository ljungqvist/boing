#!/usr/bin/env python3
"""A stand-in for the upload server, for testing the app's uploads on this computer (never the real server).

Takes PUT /upload?session=…&name=… (saved to <out>/<session>/<name>) and POST /done?session=…, checks the
X-Boing-Key header (--key; without it the header must be absent) and logs each request to <out>/log.txt:
  BEGIN <session> <name> <bytes> (a PUT started) / PUT <session> <name> <bytes> <folder> (received) /
  DONE <session> <folder> / ABORT <session> <name> (connection dropped) / KEY <path> (wrong key)
where <folder> says whether the phone's folder still existed at that moment (--folders: the app's
Documents/debug, its folder is the session minus "_<phone>"). --slow N reads uploads at N bytes/s.

  scripts/upload-stub.py <out dir> [--port 8766] [--key K] [--slow N] [--folders DIR]
"""
import argparse, os, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

a = argparse.ArgumentParser()
a.add_argument("out"); a.add_argument("--port", type=int, default=8766); a.add_argument("--key", default="")
a.add_argument("--slow", type=int, default=0); a.add_argument("--folders", default="")
args = a.parse_args()
os.makedirs(args.out, exist_ok=True)

def log(*words):
    with open(os.path.join(args.out, "log.txt"), "a") as f:
        f.write(" ".join(str(w) for w in words) + "\n")

class Handler(BaseHTTPRequestHandler):
    def reply(self, code):
        self.send_response(code); self.send_header("Content-Length", "0"); self.end_headers()

    def request_ok(self, path):
        url = urllib.parse.urlparse(self.path)
        q = {k: v[0] for k, v in urllib.parse.parse_qs(url.query).items()}
        if url.path != path or "/" in q.get("session", "/") or "/" in q.get("name", "") or q.get("name", "").startswith("."):
            self.reply(400); return None
        if self.headers.get("X-Boing-Key") != (args.key or None):
            log("KEY", self.path); self.reply(403); return None
        return q

    def folder(self, session):
        if not args.folders: return "-"
        return "folder-present" if os.path.isdir(os.path.join(args.folders, session.rsplit("_", 1)[0])) else "folder-gone"

    def do_PUT(self):
        q = self.request_ok("/upload")
        if q is None: return
        if "name" not in q: return self.reply(400)
        left, data = int(self.headers.get("Content-Length", 0)), bytearray()
        log("BEGIN", q["session"], q["name"], left)
        try:
            while left > 0:
                chunk = self.rfile.read(min(left, args.slow or 1 << 20))
                if not chunk: raise ConnectionError
                data += chunk; left -= len(chunk)
                if args.slow: time.sleep(1)
        except (ConnectionError, OSError):
            log("ABORT", q["session"], q["name"]); return
        os.makedirs(os.path.join(args.out, q["session"]), exist_ok=True)
        with open(os.path.join(args.out, q["session"], q["name"]), "wb") as f: f.write(data)
        log("PUT", q["session"], q["name"], len(data), self.folder(q["session"])); self.reply(200)

    def do_POST(self):
        q = self.request_ok("/done")
        if q is None: return
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        log("DONE", q["session"], self.folder(q["session"])); self.reply(200)

    def log_message(self, *_): pass

ThreadingHTTPServer(("127.0.0.1", args.port), Handler).serve_forever()
