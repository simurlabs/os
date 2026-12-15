#!/usr/bin/env python3
"""A stand-in for the part of archive.org that packaging/release-iso.sh uses
(ADR 0174): the S3-like upload (PUT /ITEM/FILE with "authorization: LOW
KEY:SECRET", "x-archive-auto-make-bucket: 1" to make a new item, and a
hex "Content-MD5" that must be the body's), the metadata API (GET
/metadata/ITEM: {} for no item, else its files with size as a string, md5
and sha1) and downloads (GET or HEAD /download/ITEM/FILE: a 302 to the
server that holds it, /serve/ITEM/FILE, as archive.org answers).

    archive_org_mock.py PORT STATE_DIR

The keys it takes are testaccess and testsecret. STATE_DIR/state.json holds
the items, every PUT's headers (puts) and the number of PUTs; STATE_DIR/faults
holds one fault per line, consumed when used: "put CODE" (one PUT answers
CODE and stores nothing), "put-lands CODE" (one PUT stores the file but
answers CODE), "corrupt" (one PUT stores other bytes), "lag N" (the next
upload is missing from the next N-1 metadata reads, then listed once
without hashes), "metadata CODE" (one metadata read answers CODE),
"download-corrupt" (one download serves other bytes of the same size).
"""
import hashlib
import json
import os
import re
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT, STATE = int(sys.argv[1]), sys.argv[2]
STATE_FILE = os.path.join(STATE, "state.json")
FAULTS = os.path.join(STATE, "faults")
BLOBS = os.path.join(STATE, "ia-blobs")
os.makedirs(BLOBS, exist_ok=True)
AUTH = "LOW testaccess:testsecret"


def load():
    if os.path.exists(STATE_FILE):
        with open(STATE_FILE) as f:
            return json.load(f)
    return {"items": {}, "puts": [], "lag": 0}


def save(s):
    with open(STATE_FILE + ".new", "w") as f:
        json.dump(s, f)
    os.replace(STATE_FILE + ".new", STATE_FILE)


def fault(kind):
    """The argument of the first line of this kind ("" if none), once; None if no such line."""
    if not os.path.exists(FAULTS):
        return None
    with open(FAULTS) as f:
        lines = f.read().splitlines()
    hit = next((l for l in lines if l == kind or l.startswith(kind + " ")), None)
    if hit is None:
        return None
    lines.remove(hit)
    with open(FAULTS, "w") as f:
        f.write("".join(l + "\n" for l in lines))
    return hit[len(kind) + 1:]


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code, body=b"", ctype="application/json", headers=()):
        if isinstance(body, (dict, list)):
            body = json.dumps(body).encode()
        elif isinstance(body, str):
            body = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in headers:
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def s3err(self, code, name, msg):
        self.reply(code, f"<?xml version='1.0'?><Error><Code>{name}</Code><Message>{msg}</Message></Error>", "application/xml")

    def do_PUT(self):
        data = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        m = re.fullmatch(r"/([A-Za-z0-9][A-Za-z0-9._-]*)/([^/]+)", urllib.parse.urlparse(self.path).path)
        if not m:
            return self.s3err(400, "InvalidURI", "no item and file")
        s = load()
        s["puts"].append({k.lower(): (v if k.lower() != "authorization" else "<redacted>") for k, v in self.headers.items()})
        save(s)
        if self.headers.get("Authorization") != AUTH:
            return self.s3err(403, "AccessDenied", "bad keys")
        code = fault("put")
        if code:
            return self.s3err(int(code), "SlowDown", "please slow down")
        item, name = m[1], m[2]
        if item not in s["items"]:
            if self.headers.get("x-archive-auto-make-bucket") != "1":
                return self.s3err(404, "NoSuchBucket", "no such item")
            s["items"][item] = {"metadata": {k[len("x-archive-meta-"):]: v for k, v in self.headers.items()
                                             if k.lower().startswith("x-archive-meta-")}, "files": {}}
        if self.headers.get("Content-MD5") != hashlib.md5(data).hexdigest():
            return self.s3err(400, "BadDigest", "Content-MD5 is not the body's")
        if fault("corrupt") is not None:
            data = bytes([data[0] ^ 1]) + data[1:]
        with open(os.path.join(BLOBS, f"{item}__{name}"), "wb") as f:
            f.write(data)
        s["items"][item]["files"][name] = {"name": name, "size": str(len(data)),
                                           "md5": hashlib.md5(data).hexdigest(),
                                           "sha1": hashlib.sha1(data).hexdigest()}
        lag = fault("lag")
        s["lag"] = int(lag) if lag else 0
        s["lagged"] = name if lag else None
        save(s)
        code = fault("put-lands")
        if code:
            return self.s3err(int(code), "InternalError", "stored, but the answer failed")
        return self.reply(200, b"")

    def get(self):
        u = urllib.parse.urlparse(self.path)
        s = load()
        m = re.fullmatch(r"/metadata/([^/]+)", u.path)
        if m:
            code = fault("metadata")
            if code:
                return self.reply(int(code), {"error": "metadata read failed"})
            it = s["items"].get(m[1])
            if it is None:
                return self.reply(200, {})
            files = []
            for f in it["files"].values():
                if s.get("lagged") == f["name"] and s["lag"] > 0:
                    s["lag"] -= 1
                    save(s)
                    if s["lag"] == 0:  # the last lagging read: listed, not yet hashed
                        files.append({"name": f["name"], "size": f["size"]})
                    continue
                files.append(f)
            return self.reply(200, {"metadata": dict(it["metadata"], identifier=m[1]), "files": files})
        m = re.fullmatch(r"/download/([^/]+)/([^/]+)", u.path)
        if m:
            if m[2] not in s["items"].get(m[1], {}).get("files", {}):
                return self.reply(404, "not found", "text/plain")
            return self.reply(302, b"", headers=[("Location", f"http://127.0.0.1:{PORT}/serve/{m[1]}/{m[2]}")])
        m = re.fullmatch(r"/serve/([^/]+)/([^/]+)", u.path)
        if m:
            p = os.path.join(BLOBS, f"{m[1]}__{m[2]}")
            if not os.path.exists(p):
                return self.reply(404, "not found", "text/plain")
            with open(p, "rb") as f:
                data = f.read()
            if self.command == "GET" and fault("download-corrupt") is not None:
                data = bytes([data[0] ^ 1]) + data[1:]
            return self.reply(200, data, "application/octet-stream")
        return self.reply(404, {"error": f"no route {u.path}"})

    def do_GET(self):
        self.get()

    def do_HEAD(self):
        self.get()


HTTPServer(("127.0.0.1", PORT), H).serve_forever()
