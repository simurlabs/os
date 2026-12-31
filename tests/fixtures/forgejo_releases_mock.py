#!/usr/bin/env python3
"""A stand-in for the part of Forgejo's API (codeberg.org) that
packaging/mirror-sync.sh uses, with the Forgejo rules that matter to it: a
release needs a commit to tag, so an empty repository refuses releases until
a file is added; assets are uploaded as multipart "attachment"; downloads
are at /<owner>/<repo>/releases/download/<tag>/<name>.

    forgejo_releases_mock.py PORT STATE_DIR

STATE_DIR/state.json holds the repository; STATE_DIR/blobs the files;
STATE_DIR/faults one fault per line, consumed when used: "corrupt-upload NAME"
(stores other bytes), "fail-upload NAME" (a 500, nothing stored),
"too-large NAME" (a 413, as Codeberg answers a file over its size or the
owner's quota, nothing stored). An
attachment is renamed with PATCH .../releases/ID/assets/ATTACHMENT_ID
{"name": ...}, as on Forgejo.
"""
import email.parser
import email.policy
import json
import os
import re
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT, STATE = int(sys.argv[1]), sys.argv[2]
STATE_FILE = os.path.join(STATE, "state.json")
BLOBS = os.path.join(STATE, "blobs")
FAULTS = os.path.join(STATE, "faults")
os.makedirs(BLOBS, exist_ok=True)


def load():
    if os.path.exists(STATE_FILE):
        with open(STATE_FILE) as f:
            return json.load(f)
    return {"next": 1, "empty": True, "files": [], "releases": []}


def save(s):
    with open(STATE_FILE + ".new", "w") as f:
        json.dump(s, f)
    os.replace(STATE_FILE + ".new", STATE_FILE)


def fault(kind, name):
    if not os.path.exists(FAULTS):
        return False
    with open(FAULTS) as f:
        lines = f.read().splitlines()
    want = f"{kind} {name}"
    if want not in lines:
        return False
    lines.remove(want)
    with open(FAULTS, "w") as f:
        f.write("".join(l + "\n" for l in lines))
    return True


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code, body=None, raw=None):
        data = raw if raw is not None else (b"" if body is None else json.dumps(body).encode())
        self.send_response(code)
        self.send_header("Content-Type", "application/octet-stream" if raw is not None else "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        return self.rfile.read(int(self.headers.get("Content-Length", 0)))

    def route(self, method):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        s = load()
        rels = s["releases"]
        m = re.fullmatch(r"/[^/]+/[^/]+/releases/download/([^/]+)/([^/]+)", u.path)
        if m and method == "GET":
            r = next((r for r in rels if r["tag_name"] == m[1]), None)
            a = r and next((a for a in r["assets"] if a["name"] == m[2]), None)
            if not a:
                return self.reply(404, {"message": "Not Found"})
            with open(os.path.join(BLOBS, str(a["id"])), "rb") as f:
                return self.reply(200, raw=f.read())
        if self.headers.get("Authorization") != "token test-token":
            return self.reply(401, {"message": "token is required"})
        base = r"/api/v1/repos/[^/]+/[^/]+"
        if re.fullmatch(base, u.path) and method == "GET":
            return self.reply(200, {"empty": s["empty"], "name": "pkgs", "has_releases": s.get("has_releases", True)})
        m = re.fullmatch(base + r"/contents/(.+)", u.path)
        if m and method == "POST":
            json.loads(self.body())
            s["files"].append(m[1])
            s["empty"] = False
            save(s)
            return self.reply(201, {"content": {"path": m[1]}})
        if re.fullmatch(base + r"/releases", u.path) and method == "POST":
            if s["empty"]:
                return self.reply(409, {"message": "repository is empty"})
            d = json.loads(self.body())
            if any(r["tag_name"] == d["tag_name"] for r in rels):
                return self.reply(409, {"message": "release exists"})
            r = {"id": s["next"], "tag_name": d["tag_name"], "name": d["name"], "assets": []}
            s["next"] += 1
            rels.append(r)
            save(s)
            return self.reply(201, r)
        m = re.fullmatch(base + r"/releases/tags/([^/]+)", u.path)
        if m and method == "GET":
            r = next((r for r in rels if r["tag_name"] == m[1]), None)
            return self.reply(200, r) if r else self.reply(404, {"message": "Not Found"})
        m = re.fullmatch(base + r"/releases/(\d+)", u.path)
        if m and method == "GET":
            r = next((r for r in rels if r["id"] == int(m[1])), None)
            return self.reply(200, r) if r else self.reply(404, {"message": "Not Found"})
        m = re.fullmatch(base + r"/releases/(\d+)/assets", u.path)
        if m and method == "POST":
            r = next((r for r in rels if r["id"] == int(m[1])), None)
            if r is None:
                return self.reply(404, {"message": "Not Found"})
            raw = self.body()
            msg = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(
                b"Content-Type: " + self.headers["Content-Type"].encode() + b"\r\n\r\n" + raw)
            part = next((p for p in msg.iter_parts() if p.get_param("name", header="content-disposition") == "attachment"), None)
            if part is None:
                return self.reply(400, {"message": "no attachment field"})
            data = part.get_payload(decode=True)
            name = q.get("name", [part.get_filename()])[0]
            if fault("fail-upload", name):
                return self.reply(500, {"message": "upload failed"})
            if fault("too-large", name):
                return self.reply(413, {"message": "Request Entity Too Large"})
            if fault("corrupt-upload", name):
                data = data + b"x"
            a = {"id": s["next"], "name": name, "size": len(data)}
            s["next"] += 1
            with open(os.path.join(BLOBS, str(a["id"])), "wb") as f:
                f.write(data)
            r["assets"].append(a)
            save(s)
            return self.reply(201, a)
        m = re.fullmatch(base + r"/releases/(\d+)/assets/(\d+)", u.path)
        if m and method == "PATCH":
            r = next((r for r in rels if r["id"] == int(m[1])), None)
            a = r and next((a for a in r["assets"] if a["id"] == int(m[2])), None)
            if not a:
                return self.reply(404, {"message": "Not Found"})
            a["name"] = json.loads(self.body()).get("name") or a["name"]
            save(s)
            return self.reply(201, a)
        if m and method == "DELETE":
            r = next((r for r in rels if r["id"] == int(m[1])), None)
            a = r and next((a for a in r["assets"] if a["id"] == int(m[2])), None)
            if not a:
                return self.reply(404, {"message": "Not Found"})
            r["assets"].remove(a)
            save(s)
            return self.reply(204)
        return self.reply(404, {"message": f"no route {method} {u.path}"})

    def do_GET(self):
        self.route("GET")

    def do_POST(self):
        self.route("POST")

    def do_PATCH(self):
        self.route("PATCH")

    def do_DELETE(self):
        self.route("DELETE")


HTTPServer(("127.0.0.1", PORT), H).serve_forever()
