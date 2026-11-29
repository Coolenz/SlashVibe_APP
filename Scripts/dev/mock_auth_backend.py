#!/usr/bin/env python3
"""Local mock of the SlashVibe auth + user backend for browser sign-in.

Serves the contract in docs/modules/Auth/browser-sign-in.md and
docs/modules/Auth/backend-auth.md against an app built with
`build_app.sh --env local` (Config/Environments/local.xcconfig):

  auth origin  http://localhost:8890
    GET  /v1/auth/authorize   validate client_id / redirect_uri / PKCE, show a mock sign-in page;
                              Sign in -> 302 back with code + state, Decline -> error=access_denied
    POST /v1/auth/token       authorization_code grant, verifies SHA256(code_verifier)
    POST /v1/auth/refresh     refresh_token -> new access token
  user origin  http://localhost:8888
    GET  /v1/user/me          Bearer access token -> fake account

Tokens are unsigned fake JWTs minted per run; they are test values only.

Modes (--mode) exercise the app's failure surfaces:
  normal        happy path
  state-tamper  authorize redirects with a state the app did not send
  token-error   /v1/auth/token answers an error (--token-error-code / --token-error-status)
  no-redirect   authorize shows a page and never redirects (app times out)

`--auto-approve` skips the mock sign-in page and redirects at once, like a
browser that is already signed in. Pages follow the browser's Accept-Language
(Chinese or English).

`--self-test` starts the servers on ephemeral ports, runs the contract checks
with urllib, and exits non-zero on the first failure.
"""

# Note: the Chinese (zh) page text in this file is written as \uXXXX escapes so the source has no Chinese characters.
from __future__ import annotations

import argparse
import base64
import hashlib
import html
import json
import secrets
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CLIENT_ID = "slashvibe-desktop"
REDIRECT_URI = "http://127.0.0.1:38617/auth/callback"
CODE_TTL_SECONDS = 60
ACCESS_TTL_SECONDS = 3600
INVALID_GRANT = "AUTH_GRANT_INVALID"

ACCOUNT = {
    "id": "mock-user-0001",
    "email": "mock.user@example.test",
    "displayName": "Mock Tester",
}


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def s256(verifier: str) -> str:
    return b64url(hashlib.sha256(verifier.encode("ascii")).digest())


def log(message: str) -> None:
    print(f"[mock-auth {time.strftime('%H:%M:%S')}] {message}", flush=True)


class Store:
    """In-memory grant / token state shared by both origins."""

    def __init__(self, args: argparse.Namespace) -> None:
        self.args = args
        self.lock = threading.Lock()
        self.codes: dict[str, dict] = {}
        self.access_tokens: set[str] = set()
        self.refresh_tokens: set[str] = set()

    def issue_code(self, challenge: str, redirect_uri: str) -> str:
        code = b64url(secrets.token_bytes(24))
        with self.lock:
            self.codes[code] = {
                "challenge": challenge,
                "redirect_uri": redirect_uri,
                "expires": time.time() + CODE_TTL_SECONDS,
            }
        return code

    def consume_code(self, code: str) -> dict | None:
        with self.lock:
            grant = self.codes.pop(code, None)  # single use, even when the rest fails
        if grant is None or grant["expires"] < time.time():
            return None
        return grant

    def mint_access(self) -> str:
        now = int(time.time())
        header = b64url(json.dumps({"alg": "none", "typ": "JWT"}).encode())
        payload = b64url(json.dumps({
            "sub": ACCOUNT["id"], "iat": now, "exp": now + self.args.access_ttl, "mock": True,
        }).encode())
        token = f"{header}.{payload}.{b64url(secrets.token_bytes(16))}"
        with self.lock:
            self.access_tokens.add(token)
        return token

    def mint_pair(self) -> dict:
        refresh = "mock-refresh-" + b64url(secrets.token_bytes(24))
        with self.lock:
            self.refresh_tokens.add(refresh)
        return {
            "access_token": self.mint_access(),
            "refresh_token": refresh,
            "token_type": "Bearer",
            "expires_in": self.args.access_ttl,
        }


class Handler(BaseHTTPRequestHandler):
    server_version = "SlashVibeMockAuth/1"
    store: Store
    origin: str

    def log_message(self, fmt: str, *args) -> None:  # route through log() instead of stderr
        log(f"{self.origin} {self.command} {self.path.split('?')[0]} -> " + (args[1] if len(args) > 1 else ""))

    # --- helpers ---------------------------------------------------------

    def send_json(self, status: int, body: dict) -> None:
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def send_error_json(self, status: int, code: str, message: str) -> None:
        self.send_json(status, {"code": code, "message": message})

    def chinese(self) -> bool:
        first = (self.headers.get("Accept-Language") or "").split(",")[0].strip().lower()
        return first.startswith("zh")

    def send_html(self, status: int, title: str, lines: list[str], actions: list[tuple[str, str, bool]] = ()) -> None:
        """A plain page that says it is the local mock. `actions` are (label, href, primary) links."""
        badge = "\u672c\u5730\u6a21\u62df\u767b\u5f55\u670d\u52a1\uff08\u4ec5\u4f9b\u6d4b\u8bd5\uff09" if self.chinese() else "Local mock sign-in service (testing only)"
        mode = f"mode: {self.store.args.mode}" + (" · auto-approve" if self.store.args.auto_approve else "")
        paragraphs = "".join(f"<p>{html.escape(line)}</p>" for line in lines)
        buttons = "".join(
            f'<a class="{"pri" if primary else ""}" href="{html.escape(href)}">{html.escape(label)}</a>'
            for label, href, primary in actions)
        data = (
            "<!doctype html><html><head><meta charset=utf-8>"
            '<meta name="viewport" content="width=device-width,initial-scale=1">'
            '<meta name="color-scheme" content="light dark">'
            f"<title>{html.escape(title)} · SlashVibe mock</title><style>"
            ":root{--bg:#F8F8F6;--tx:#151515;--mut:#6B6B6B;--bd:#DADAD5}"
            "@media (prefers-color-scheme:dark){:root{--bg:#111;--tx:#FCFCFB;--mut:#8E8E8E;--bd:#2E2E2E}}"
            "body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:var(--bg);"
            'color:var(--tx);font-family:-apple-system,BlinkMacSystemFont,"PingFang SC",system-ui,sans-serif}'
            "main{max-width:440px;padding:32px}"
            ".badge{display:inline-block;font-size:12px;color:var(--mut);border:1px dashed var(--bd);border-radius:6px;padding:2px 8px}"
            "h1{font-size:28px;font-weight:600;margin:16px 0 8px}p{margin:6px 0;color:var(--mut);line-height:1.5}"
            ".acts{display:flex;gap:8px;margin-top:20px}"
            "a{padding:8px 16px;border-radius:8px;border:1px solid var(--bd);color:var(--tx);text-decoration:none;font-weight:500}"
            "a.pri{background:#72FF47;border-color:#72FF47;color:#111}"
            "code{font-size:12px;color:var(--mut)}"
            f'</style></head><body><main><span class="badge">{badge}</span><h1>{html.escape(title)}</h1>'
            f'{paragraphs}<div class="acts">{buttons}</div><p><code>{html.escape(mode)}</code></p></main></body></html>'
        ).encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def redirect(self, redirect_uri: str, params: dict) -> None:
        location = redirect_uri + "?" + urllib.parse.urlencode(params)
        self.send_response(302)
        self.send_header("Location", location)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def read_json(self) -> dict | None:
        if self.headers.get("Content-Type", "").split(";")[0].strip() != "application/json":
            return None
        length = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(length) or b"null")
        except json.JSONDecodeError:
            return None
        return body if isinstance(body, dict) else None

    # --- routing ---------------------------------------------------------

    def do_GET(self) -> None:
        path, _, query = self.path.partition("?")
        if self.origin == "auth" and path == "/v1/auth/authorize":
            return self.authorize(urllib.parse.parse_qs(query))
        if self.origin == "user" and path == "/v1/user/me":
            return self.me()
        self.send_error_json(404, "NOT_FOUND", f"No route for GET {path}")

    def do_POST(self) -> None:
        path = self.path.partition("?")[0]
        if self.origin == "auth" and path == "/v1/auth/token":
            return self.token()
        if self.origin == "auth" and path == "/v1/auth/refresh":
            return self.refresh()
        self.send_error_json(404, "NOT_FOUND", f"No route for POST {path}")

    # --- endpoints -------------------------------------------------------

    def authorize(self, query: dict) -> None:
        params = {k: v[0] for k, v in query.items() if len(v) == 1}
        dupes = [k for k, v in query.items() if len(v) != 1]
        # client_id / redirect_uri are checked before anything is sent to redirect_uri (RFC 6749 4.1.2.1).
        zh = self.chinese()
        rejected = "\u8bf7\u6c42\u88ab\u62d2\u7edd" if zh else "Request rejected"
        not_back = ("\u4e0d\u4f1a\u8df3\u56de SlashVibe\uff0cApp \u4f1a\u5728\u7b49\u5f85\u8d85\u65f6\u540e\u663e\u793a\u201c\u767b\u5f55\u8d85\u65f6\u201d\u3002" if zh
                    else "Nothing is sent back to SlashVibe; the app will show “Sign-in timed out”.")
        if dupes or params.get("client_id") != CLIENT_ID:
            return self.send_html(400, rejected, [f"invalid_client: client_id must be {CLIENT_ID}", not_back])
        if params.get("redirect_uri") != REDIRECT_URI:
            return self.send_html(400, rejected, [f"invalid_redirect_uri: redirect_uri must be exactly {REDIRECT_URI}", not_back])
        redirect_uri = params["redirect_uri"]
        state = params.get("state")
        if not state:
            return self.send_html(400, rejected, ["invalid_request: state is required", not_back])
        if params.get("response_type") != "code":
            return self.redirect(redirect_uri, {"error": "unsupported_response_type", "state": state})
        challenge = params.get("code_challenge", "")
        if params.get("code_challenge_method") != "S256" or len(challenge) != 43:
            return self.redirect(redirect_uri, {"error": "invalid_request", "state": state})

        mode = self.store.args.mode
        if mode == "no-redirect":
            log("authorize: no-redirect mode, holding the browser on this page")
            return self.send_html(200, "\u8fd9\u4e00\u9875\u4e0d\u4f1a\u8df3\u56de" if zh else "This page won\u2019t return", [
                "no-redirect \u6a21\u5f0f\uff1a\u7528\u6765\u6d4b\u8bd5 App \u7b49\u4e0d\u5230\u7ed3\u679c\u65f6\u7684\u6837\u5b50\u3002" if zh
                else "no-redirect mode: tests what the app shows when no result arrives.",
                not_back])
        decision = params.get("decision")
        if decision is None and not self.store.args.auto_approve:
            log("authorize: showing the mock sign-in page")
            here = "/v1/auth/authorize?" + urllib.parse.urlencode(params)
            next_step = {
                "normal": "\u70b9\u201c\u767b\u5f55\u201d\u540e\u6d4f\u89c8\u5668\u8df3\u56de SlashVibe\uff0cApp \u4f1a\u767b\u5f55\u6210\u529f\u3002" if zh
                          else "Sign in returns to SlashVibe and the app signs in.",
                "state-tamper": "state-tamper \u6a21\u5f0f\uff1a\u70b9\u201c\u767b\u5f55\u201d\u540e\u5e26\u56de\u4e00\u4e2a\u4f2a\u9020\u7684 state\uff0cApp \u4f1a\u663e\u793a\u201c\u767b\u5f55\u6ca1\u6709\u5b8c\u6210\u201d\u3002" if zh
                                else "state-tamper mode: Sign in returns a forged state; the app shows “Sign-in didn’t finish”.",
                "token-error": f"token-error \u6a21\u5f0f\uff1a\u70b9\u201c\u767b\u5f55\u201d\u540e\u6362\u4ee4\u724c\u4f1a\u5931\u8d25\uff08{self.store.args.token_error_status} "
                               f"{self.store.args.token_error_code}\uff09\uff0cApp \u4f1a\u663e\u793a\u5bf9\u5e94\u7684\u5931\u8d25\u3002" if zh
                               else f"token-error mode: Sign in fails at token exchange ({self.store.args.token_error_status} "
                                    f"{self.store.args.token_error_code}); the app shows the failure.",
            }[mode]
            return self.send_html(200, "\u767b\u5f55 SlashVibe" if zh else "Sign in to SlashVibe", [
                (f"\u5c06\u4ee5\u6d4b\u8bd5\u8d26\u6237 {ACCOUNT['displayName']}\uff08{ACCOUNT['email']}\uff09\u767b\u5f55\u3002" if zh
                 else f"You’ll sign in as the test account {ACCOUNT['displayName']} ({ACCOUNT['email']})."),
                next_step,
                "\u70b9\u201c\u62d2\u7edd\u201d\u76f8\u5f53\u4e8e\u5728\u6d4f\u89c8\u5668\u91cc\u53d6\u6d88\uff0cApp \u4f1a\u56de\u5230\u6ca1\u767b\u5f55\u7684\u6837\u5b50\u3002" if zh
                else "Decline acts like cancelling in the browser; the app goes back to signed out.",
            ], [("\u767b\u5f55" if zh else "Sign in", here + "&decision=approve", True),
                ("\u62d2\u7edd" if zh else "Decline", here + "&decision=deny", False)])
        if decision == "deny":
            log("authorize: declined on the mock sign-in page")
            return self.redirect(redirect_uri, {"error": "access_denied", "state": state})
        code = self.store.issue_code(challenge, redirect_uri)
        if mode == "state-tamper":
            log("authorize: state-tamper mode, returning a forged state")
            state = b64url(secrets.token_bytes(16))
        self.redirect(redirect_uri, {"code": code, "state": state})

    def token(self) -> None:
        body = self.read_json()
        if body is None:
            return self.send_error_json(400, "AUTH_REQUEST_INVALID", "Expected a JSON object body")
        if self.store.args.mode == "token-error":
            args = self.store.args
            return self.send_error_json(args.token_error_status, args.token_error_code, "mock token-error mode")
        if body.get("grant_type") != "authorization_code":
            return self.send_error_json(400, "AUTH_REQUEST_INVALID", "grant_type must be authorization_code")
        if body.get("client_id") != CLIENT_ID:
            return self.send_error_json(401, "AUTH_CLIENT_INVALID", "Unknown client_id")
        for field in ("code", "code_verifier", "redirect_uri"):
            if not isinstance(body.get(field), str) or not body[field]:
                return self.send_error_json(400, "AUTH_REQUEST_INVALID", f"{field} is required")
        grant = self.store.consume_code(body["code"])
        if grant is None:
            return self.send_error_json(400, INVALID_GRANT, "Authorization code is invalid, expired or used")
        if grant["redirect_uri"] != body["redirect_uri"]:
            return self.send_error_json(400, INVALID_GRANT, "redirect_uri differs from the authorize request")
        if s256(body["code_verifier"]) != grant["challenge"]:
            return self.send_error_json(400, INVALID_GRANT, "code_verifier does not match code_challenge")
        self.send_json(200, self.store.mint_pair())

    def refresh(self) -> None:
        body = self.read_json()
        token = body.get("refresh_token") if body else None
        if not isinstance(token, str) or not token:
            return self.send_error_json(400, "AUTH_REQUEST_INVALID", "refresh_token is required")
        if token not in self.store.refresh_tokens:
            return self.send_error_json(401, "AUTH_REFRESH_INVALID", "Unknown refresh token")
        pair = self.store.mint_pair()
        pair["refresh_token"] = token  # this mock keeps the refresh token stable
        self.send_json(200, pair)

    def me(self) -> None:
        auth = self.headers.get("Authorization", "")
        token = auth[len("Bearer "):] if auth.startswith("Bearer ") else ""
        if token not in self.store.access_tokens:
            return self.send_error_json(401, "AUTH_TOKEN_INVALID", "Unknown access token")
        try:
            payload = json.loads(base64.urlsafe_b64decode(token.split(".")[1] + "=="))
        except (ValueError, IndexError):
            return self.send_error_json(401, "AUTH_TOKEN_INVALID", "Malformed access token")
        if payload["exp"] < time.time():
            return self.send_error_json(401, "AUTH_TOKEN_EXPIRED", "Access token expired")
        self.send_json(200, {"user": ACCOUNT})


def serve(store: Store, origin: str, host: str, port: int) -> ThreadingHTTPServer:
    handler = type(f"{origin.title()}Handler", (Handler,), {"store": store, "origin": origin})
    try:
        server = ThreadingHTTPServer((host, port), handler)
    except OSError as error:
        sys.exit(f"mock-auth: cannot bind {host}:{port} for {origin} origin: {error}")
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


# --- self test -------------------------------------------------------------

class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def self_test(args: argparse.Namespace) -> int:
    store = Store(args)
    auth = serve(store, "auth", "127.0.0.1", 0)
    user = serve(store, "user", "127.0.0.1", 0)
    auth_url = f"http://127.0.0.1:{auth.server_address[1]}"
    user_url = f"http://127.0.0.1:{user.server_address[1]}"
    opener = urllib.request.build_opener(_NoRedirect)

    def call(method: str, url: str, body: dict | None = None, headers: dict | None = None):
        data = json.dumps(body).encode() if body is not None else None
        request = urllib.request.Request(url, data=data, method=method, headers=headers or {})
        if data is not None:
            request.add_header("Content-Type", "application/json")
        try:
            response = opener.open(request)
        except urllib.error.HTTPError as error:
            response = error
        raw = response.read()
        try:
            parsed = json.loads(raw) if raw else None
        except json.JSONDecodeError:
            parsed = None
        return response.status, response.headers, parsed

    def authorize(verifier: str, state: str, **overrides):
        params = {
            "response_type": "code", "client_id": CLIENT_ID, "redirect_uri": REDIRECT_URI,
            "code_challenge": s256(verifier), "code_challenge_method": "S256", "state": state,
            "decision": "approve",
        }
        params.update(overrides)
        return call("GET", f"{auth_url}/v1/auth/authorize?" + urllib.parse.urlencode(params))

    def callback_params(headers) -> dict:
        location = headers["Location"]
        assert location.startswith(REDIRECT_URI + "?"), location
        return dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(location).query))

    def token(code: str, verifier: str, **overrides):
        body = {"grant_type": "authorization_code", "code": code, "code_verifier": verifier,
                "redirect_uri": REDIRECT_URI, "client_id": CLIENT_ID}
        body.update(overrides)
        return call("POST", f"{auth_url}/v1/auth/token", body)

    checks = 0

    def check(name: str, condition: bool, detail: object = "") -> None:
        nonlocal checks
        if not condition:
            raise AssertionError(f"{name}: {detail}")
        checks += 1
        print(f"ok  {name}")

    try:
        verifier = b64url(secrets.token_bytes(32))
        status, headers, _ = authorize(verifier, "s1")
        params = callback_params(headers)
        check("authorize 302 carries code and the same state", status == 302 and params["state"] == "s1" and params["code"])

        status, _, body = token(params["code"], "wrong-" + verifier)
        check("token rejects a wrong verifier", status == 400 and body["code"] == INVALID_GRANT, body)
        status, _, body = token(params["code"], verifier)
        check("token code is single use (burned by the failed attempt)", status == 400 and body["code"] == INVALID_GRANT, body)

        _, headers, _ = authorize(verifier, "s2")
        code = callback_params(headers)["code"]
        status, _, pair = token(code, verifier)
        check("token returns the access and refresh tokens",
              status == 200 and set(pair) == {"access_token", "refresh_token", "token_type", "expires_in"}, pair)
        status, _, body = token(code, verifier)
        check("token rejects a reused code", status == 400 and body["code"] == INVALID_GRANT, body)

        status, _, body = call("GET", f"{user_url}/v1/user/me", headers={"Authorization": "Bearer " + pair["access_token"]})
        check("me returns the account", status == 200 and body["user"] == ACCOUNT, body)
        status, _, body = call("GET", f"{user_url}/v1/user/me", headers={"Authorization": "Bearer nope"})
        check("me rejects an unknown token", status == 401 and body["code"] == "AUTH_TOKEN_INVALID", body)

        status, _, body = call("POST", f"{auth_url}/v1/auth/refresh", {"refresh_token": pair["refresh_token"]})
        check("refresh returns a new access token", status == 200 and body["access_token"] != pair["access_token"], body)
        status, _, body = call("POST", f"{auth_url}/v1/auth/refresh", {"refresh_token": "nope"})
        check("refresh rejects an unknown token", status == 401 and body["code"] == "AUTH_REFRESH_INVALID", body)

        status, headers, _ = authorize(verifier, "s3", client_id="other")
        check("authorize does not redirect for an unknown client", status == 400 and "Location" not in headers)
        status, headers, _ = authorize(verifier, "s3", redirect_uri="http://localhost:38617/auth/callback")
        check("authorize does not redirect for an unregistered redirect_uri", status == 400 and "Location" not in headers)
        status, headers, _ = authorize(verifier, "s3", code_challenge_method="plain")
        check("authorize redirects error=invalid_request for non-S256", status == 302 and callback_params(headers) == {"error": "invalid_request", "state": "s3"})

        status, headers, _ = authorize(verifier, "s6", decision="deny")
        check("declining on the mock page redirects error=access_denied",
              status == 302 and callback_params(headers) == {"error": "access_denied", "state": "s6"})
        params = {k: v for k, v in {"response_type": "code", "client_id": CLIENT_ID, "redirect_uri": REDIRECT_URI,
                                    "code_challenge": s256(verifier), "code_challenge_method": "S256",
                                    "state": "s7"}.items()}
        status, headers, _ = call("GET", f"{auth_url}/v1/auth/authorize?" + urllib.parse.urlencode(params))
        check("authorize without a decision shows the mock sign-in page", status == 200 and "Location" not in headers)

        args.mode = "state-tamper"
        _, headers, _ = authorize(verifier, "s4")
        check("state-tamper mode returns a different state", callback_params(headers)["state"] != "s4")
        args.mode = "no-redirect"
        status, headers, _ = authorize(verifier, "s5")
        check("no-redirect mode answers 200 without Location", status == 200 and "Location" not in headers)
        args.mode = "token-error"
        status, _, body = token("anything", verifier)
        check("token-error mode answers the configured error",
              status == args.token_error_status and body["code"] == args.token_error_code, body)
    except AssertionError as error:
        print(f"FAIL {error}")
        return 1
    finally:
        auth.shutdown()
        user.shutdown()
    print(f"self-test passed: {checks} checks")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--mode", choices=["normal", "state-tamper", "token-error", "no-redirect"], default="normal")
    parser.add_argument("--token-error-code", default="AUTH_SERVICE_UNAVAILABLE",
                        help=f"business code for --mode token-error ({INVALID_GRANT} maps to the app's invalidGrant)")
    parser.add_argument("--token-error-status", type=int, default=503)
    parser.add_argument("--access-ttl", type=int, default=ACCESS_TTL_SECONDS, help="access token lifetime in seconds")
    parser.add_argument("--auth-port", type=int, default=8890, help="auth origin port (local.xcconfig SLASHVIBE_AUTH_ORIGIN)")
    parser.add_argument("--user-port", type=int, default=8888, help="user origin port (local.xcconfig SLASHVIBE_USER_ORIGIN)")
    parser.add_argument("--auto-approve", action="store_true",
                        help="skip the mock sign-in page and redirect at once (a browser that is already signed in)")
    parser.add_argument("--self-test", action="store_true", help="run the contract checks on ephemeral ports and exit")
    args = parser.parse_args()

    if args.self_test:
        return self_test(args)

    store = Store(args)
    # The app's origins say `localhost`, which may resolve to ::1 or 127.0.0.1: listen on both.
    servers = [serve(store, "auth", "127.0.0.1", args.auth_port), serve(store, "user", "127.0.0.1", args.user_port)]
    for origin, port in (("auth", args.auth_port), ("user", args.user_port)):
        try:
            servers.append(serve_v6(store, origin, port))
        except OSError as error:
            log(f"IPv6 loopback [::1]:{port} unavailable for {origin}: {error}")
    log(f"mode={args.mode} auth=http://localhost:{args.auth_port} user=http://localhost:{args.user_port}")
    try:
        threading.Event().wait()
    except KeyboardInterrupt:
        pass
    finally:
        for server in servers:
            server.shutdown()
    return 0


def serve_v6(store: Store, origin: str, port: int) -> ThreadingHTTPServer:
    import socket

    class V6Server(ThreadingHTTPServer):
        address_family = socket.AF_INET6

    handler = type(f"{origin.title()}V6Handler", (Handler,), {"store": store, "origin": origin})
    server = V6Server(("::1", port), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


if __name__ == "__main__":
    sys.exit(main())
