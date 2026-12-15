#!/usr/bin/env python3
"""A stand-in for the part of GitHub's REST API that packaging/publish-aarch64.sh,
packaging/publish-github.sh and packaging/release-iso.sh use: releases (list, get by tag, create,
update, delete) and their assets (list, upload, delete, download), with
GitHub's own rules that matter to them: a release created without
"make_latest" is made the latest (GitHub's default, "true"), names outside
[A-Za-z0-9._-] are renamed, a draft is only visible with a token, every
asset carries a "sha256:" digest and an "updated_at", and an asset's bytes
come through the API (GET .../releases/assets/ID with "Accept:
application/octet-stream": a 302 to /blob/ID) or through its public
download link, served here as /download/TAG/NAME (no token).

    github_releases_mock.py PORT STATE_DIR

STATE_DIR/state.json holds the releases; STATE_DIR/faults holds one fault per
line, consumed when used: "fail-upload NAME" (a 500 after a partial asset),
"rename-upload NAME" (stores the name with "_" in place of its first "."),
"corrupt-upload NAME" (stores other bytes), "fail-download NAME" (a 500
for one download of it, by either way), "swap-after-download NAME FILE"
(once a download of NAME is served, NAME becomes FILE's bytes under a new
asset id and updated_at: another publish replacing it meanwhile),
"fail-release TAG CODE" (one read of the release TAG answers HTTP CODE),
"swap-after-upload NAME FILE" (the same, right after NAME is uploaded, or
right after another asset is renamed to NAME).
An asset is renamed with PATCH .../releases/assets/ID {"name": ...}, as on
GitHub; a name another asset of the release has is refused (422).
"""
import hashlib
import json
import os
import re
import shutil
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT, STATE = int(sys.argv[1]), sys.argv[2]
STATE_FILE = os.path.join(STATE, "state.json")
FAULTS = os.path.join(STATE, "faults")
BLOBS = os.path.join(STATE, "blobs")
os.makedirs(BLOBS, exist_ok=True)


def load():
    if os.path.exists(STATE_FILE):
        with open(STATE_FILE) as f:
            return json.load(f)
    return {"next": 1, "releases": []}


def save(s):
    with open(STATE_FILE + ".new", "w") as f:
        json.dump(s, f)
    os.replace(STATE_FILE + ".new", STATE_FILE)


def fault(kind, name, arg=False):
    """True (or, with arg, the line's argument) once per matching line."""
    if not os.path.exists(FAULTS):
        return False
    with open(FAULTS) as f:
        lines = f.read().splitlines()
    want = f"{kind} {name}"
    hit = next((l for l in lines if l == want or (arg and l.startswith(want + " "))), None)
    if hit is None:
        return False
    lines.remove(hit)
    with open(FAULTS, "w") as f:
        f.write("".join(l + "\n" for l in lines))
    return hit[len(want) + 1:] if arg else True


def stamp(s):
    """A new updated_at, later than every earlier one."""
    s["clock"] = s.get("clock", 0) + 1
    return "2026-01-01T00:%02d:%02dZ" % divmod(s["clock"], 60)


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code, body=None):
        data = b"" if body is None else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        return self.rfile.read(int(self.headers.get("Content-Length", 0)))

    def serve(self, s, r, a):
        """An asset's bytes, then any swap that was waiting for it."""
        if fault("fail-download", a["name"]):
            return self.reply(500, {"message": "storage error"})
        with open(os.path.join(BLOBS, str(a["id"])), "rb") as f:
            data = f.read()
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
        src = fault("swap-after-download", a["name"], arg=True)
        if src:
            na = dict(a, id=s["next"], updated_at=stamp(s))
            s["next"] += 1
            shutil.copyfile(src, os.path.join(BLOBS, str(na["id"])))
            with open(src, "rb") as f:
                data = f.read()
            na.update(size=len(data), digest="sha256:" + hashlib.sha256(data).hexdigest())
            r["assets"][r["assets"].index(a)] = na
            save(s)

    def route(self, method):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        s = load()
        rels = s["releases"]
        m = re.fullmatch(r"/blob/(\d+)", u.path)
        if m and method == "GET":
            for r in rels:
                for a in r["assets"]:
                    if a["id"] == int(m[1]):
                        return self.serve(s, r, a)
            return self.reply(404, {"message": "Not Found"})
        m = re.fullmatch(r"/download/([^/]+)/([^/]+)", u.path)
        if m and method == "GET":
            r = next((r for r in rels if r["tag_name"] == m[1] and not r["draft"]), None)
            a = r and next((a for a in r["assets"] if a["name"] == m[2]), None)
            if not a:
                return self.reply(404, {"message": "Not Found"})
            return self.serve(s, r, a)
        if self.headers.get("Authorization") != "Bearer test-token":
            return self.reply(401, {"message": "Bad credentials"})
        m = re.fullmatch(r"/repos/[^/]+/[^/]+/releases", u.path)
        if m and method == "GET":
            page, per = int(q.get("page", ["1"])[0]), int(q.get("per_page", ["30"])[0])
            out = [{k: r[k] for k in ("id", "tag_name", "name", "draft")} for r in rels]
            return self.reply(200, out[(page - 1) * per: page * per])
        if m and method == "POST":
            d = json.loads(self.body())
            if any(r["tag_name"] == d["tag_name"] and not r["draft"] for r in rels):
                return self.reply(422, {"message": "tag exists"})
            r = {"id": s["next"], "tag_name": d["tag_name"], "name": d["name"],
                 "draft": d.get("draft", False), "make_latest": d.get("make_latest", "true"),
                 "prerelease": d.get("prerelease", False), "body": d.get("body", ""),
                 "assets": []}
            s["next"] += 1
            rels.append(r)
            save(s)
            return self.reply(201, r)
        m = re.fullmatch(r"/repos/[^/]+/[^/]+/releases/tags/([^/]+)", u.path)
        if m and method == "GET":
            code = fault("fail-release", m[1], arg=True)
            if code:
                return self.reply(int(code), {"message": "release read failed"})
            r = next((r for r in rels if r["tag_name"] == m[1] and not r["draft"]), None)
            if r is None:
                return self.reply(404, {"message": "Not Found"})
            return self.reply(200, r)
        m = re.fullmatch(r"/repos/[^/]+/[^/]+/releases/(\d+)", u.path)
        if m:
            r = next((r for r in rels if r["id"] == int(m[1])), None)
            if r is None:
                return self.reply(404, {"message": "Not Found"})
            if method == "DELETE":
                rels.remove(r)
                save(s)
                return self.reply(204)
            if method == "PATCH":
                d = json.loads(self.body())
                r.update({k: d[k] for k in ("draft", "make_latest", "body") if k in d})
                save(s)
                return self.reply(200, r)
        m = re.fullmatch(r"/repos/[^/]+/[^/]+/releases/(\d+)/assets", u.path)
        if m:
            r = next((r for r in rels if r["id"] == int(m[1])), None)
            if r is None:
                return self.reply(404, {"message": "Not Found"})
            if method == "GET":
                page, per = int(q.get("page", ["1"])[0]), int(q.get("per_page", ["30"])[0])
                out = [{k: a[k] for k in ("id", "name", "size", "state", "digest", "updated_at")} for a in r["assets"]]
                return self.reply(200, out[(page - 1) * per: page * per])
            if method == "POST":
                name = q["name"][0]
                data = self.body()
                if any(a["name"] == name for a in r["assets"]):
                    return self.reply(422, {"message": "already_exists"})
                stored = re.sub(r"[^A-Za-z0-9._-]", "_", name)
                if fault("rename-upload", name):
                    stored = name.replace(".", "_", 1)
                if fault("corrupt-upload", name):
                    data = data + b"x"
                a = {"id": s["next"], "name": stored, "size": len(data), "state": "uploaded",
                     "digest": "sha256:" + hashlib.sha256(data).hexdigest(), "updated_at": stamp(s)}
                s["next"] += 1
                with open(os.path.join(BLOBS, str(a["id"])), "wb") as f:
                    f.write(data)
                if fault("fail-upload", name):
                    a["state"] = "starter"
                    a["size"] = len(data) // 2
                    r["assets"].append(a)
                    save(s)
                    return self.reply(500, {"message": "upload failed"})
                r["assets"].append(a)
                src = fault("swap-after-upload", name, arg=True)
                if src:
                    na = dict(a, id=s["next"], updated_at=stamp(s))
                    s["next"] += 1
                    shutil.copyfile(src, os.path.join(BLOBS, str(na["id"])))
                    r["assets"][r["assets"].index(a)] = na
                save(s)
                return self.reply(201, a)
        m = re.fullmatch(r"/repos/[^/]+/[^/]+/releases/assets/(\d+)", u.path)
        if m and method == "GET":
            for r in rels:
                for a in r["assets"]:
                    if a["id"] == int(m[1]):
                        if self.headers.get("Accept") != "application/octet-stream":
                            return self.reply(200, a)
                        self.send_response(302)
                        self.send_header("Location", f"http://127.0.0.1:{PORT}/blob/{a['id']}")
                        self.send_header("Content-Length", "0")
                        self.end_headers()
                        return
            return self.reply(404, {"message": "Not Found"})
        if m and method == "PATCH":
            d = json.loads(self.body())
            for r in rels:
                for a in r["assets"]:
                    if a["id"] == int(m[1]):
                        name = re.sub(r"[^A-Za-z0-9._-]", "_", d.get("name", a["name"]))
                        if any(o["name"] == name and o is not a for o in r["assets"]):
                            return self.reply(422, {"message": "already_exists"})
                        a.update(name=name, updated_at=stamp(s))
                        src = fault("swap-after-upload", name, arg=True)
                        if src:
                            na = dict(a, id=s["next"], updated_at=stamp(s))
                            s["next"] += 1
                            shutil.copyfile(src, os.path.join(BLOBS, str(na["id"])))
                            r["assets"][r["assets"].index(a)] = na
                        save(s)
                        return self.reply(200, a)
            return self.reply(404, {"message": "Not Found"})
        if m and method == "DELETE":
            for r in rels:
                for a in r["assets"]:
                    if a["id"] == int(m[1]):
                        r["assets"].remove(a)
                        save(s)
                        return self.reply(204)
            return self.reply(404, {"message": "Not Found"})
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
