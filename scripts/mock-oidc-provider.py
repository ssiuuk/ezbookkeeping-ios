#!/usr/bin/env python3
"""A stand-in OpenID Connect provider (like Pocket ID) for the emulator test.

It signs everyone in as one user at once, with no page to fill in. Needs only Python 3 and openssl.

  ISSUER        the address the ezBookkeeping server uses (default http://localhost:9000)
  BROWSER_BASE  the same provider as the phone's browser reaches it (default http://10.0.2.2:9000, the
                Android emulator's name for the computer; the iOS simulator uses localhost)
  OIDC_EMAIL / OIDC_USERNAME   the signed-in user (default demo@example.com / demo)
  CLIENT_ID     the server's oauth2_client_id (default ezbookkeeping)
"""
import base64
import json
import os
import subprocess
import tempfile
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(os.environ.get("PORT", "9000"))
ISSUER = os.environ.get("ISSUER", f"http://localhost:{PORT}")
BROWSER_BASE = os.environ.get("BROWSER_BASE", f"http://10.0.2.2:{PORT}")
EMAIL = os.environ.get("OIDC_EMAIL", "demo@example.com")
USERNAME = os.environ.get("OIDC_USERNAME", "demo")
CLIENT_ID = os.environ.get("CLIENT_ID", "ezbookkeeping")

KEY_FILE = os.path.join(tempfile.mkdtemp(), "key.pem")
subprocess.run(["openssl", "genrsa", "-out", KEY_FILE, "2048"], check=True, capture_output=True)
MODULUS = subprocess.run(["openssl", "rsa", "-in", KEY_FILE, "-noout", "-modulus"], check=True, capture_output=True, text=True).stdout.strip().split("=", 1)[1]


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def sign(claims):
    signing_input = b64(json.dumps({"alg": "RS256", "kid": "test", "typ": "JWT"}).encode()) + "." + b64(json.dumps(claims).encode())
    signature = subprocess.run(["openssl", "dgst", "-sha256", "-sign", KEY_FILE], input=signing_input.encode(), check=True, capture_output=True).stdout
    return signing_input + "." + b64(signature)


nonces = {}


class Handler(BaseHTTPRequestHandler):
    def send_json(self, value):
        body = json.dumps(value).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        url = urllib.parse.urlparse(self.path)
        query = dict(urllib.parse.parse_qsl(url.query))

        if url.path == "/.well-known/openid-configuration":
            self.send_json({
                "issuer": ISSUER,
                "authorization_endpoint": BROWSER_BASE + "/authorize",
                "token_endpoint": ISSUER + "/token",
                "jwks_uri": ISSUER + "/jwks",
                "userinfo_endpoint": ISSUER + "/userinfo",
                "id_token_signing_alg_values_supported": ["RS256"],
                "response_types_supported": ["code"],
                "subject_types_supported": ["public"],
            })
        elif url.path == "/jwks":
            self.send_json({"keys": [{"kty": "RSA", "kid": "test", "alg": "RS256", "use": "sig",
                                      "n": b64(bytes.fromhex(MODULUS)), "e": "AQAB"}]})
        elif url.path == "/authorize":
            code = "code-" + str(time.time_ns())
            nonces[code] = query.get("nonce")
            self.send_response(302)
            self.send_header("Location", query["redirect_uri"] + "?" + urllib.parse.urlencode({"code": code, "state": query["state"]}))
            self.end_headers()
        elif url.path == "/userinfo":
            self.send_json({"sub": "test-user", "email": EMAIL, "preferred_username": USERNAME})
        else:
            self.send_response(404)
            self.end_headers()

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        form = dict(urllib.parse.parse_qsl(self.rfile.read(length).decode()))
        now = int(time.time())
        claims = {"iss": ISSUER, "sub": "test-user", "aud": CLIENT_ID, "iat": now, "exp": now + 600,
                  "email": EMAIL, "email_verified": True, "preferred_username": USERNAME, "name": USERNAME}

        if nonces.get(form.get("code")):
            claims["nonce"] = nonces.pop(form["code"])

        self.send_json({"access_token": "test", "token_type": "Bearer", "expires_in": 600, "id_token": sign(claims)})


ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
