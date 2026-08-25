#!/usr/bin/env python3
"""Identity-aware, UID-scoped launcher for Orion's T3 browser session."""

from __future__ import annotations

import argparse
import collections
import datetime as dt
import email.header
import http.client
import http.server
import json
import os
import re
import signal
import socketserver
import stat
import subprocess
import sys
import threading
import time
import urllib.parse
import uuid
from dataclasses import dataclass
from pathlib import Path
from typing import Any


LOOPBACK = "127.0.0.1"
HEADER_INFO = "https://tailscale.com/s/serve-headers"
PAIR_LABEL = "tailscale-launch"
PAIR_TTL = "60s"
PAIRING_CLI_ATTEMPTS = 3
PAIRING_CLI_TIMEOUT_SECONDS = 5
PAIRING_CLI_RETRY_DELAY_SECONDS = 0.2
SESSION_HTTP_TIMEOUT_SECONDS = 5
MAX_COOKIE_BYTES = 8 * 1024
MAX_JSON_BYTES = 16 * 1024
MAX_STATUS_BYTES = 1024 * 1024
REQUIRED_SCOPES = frozenset(
    {
        "orchestration:read",
        "orchestration:operate",
        "terminal:operate",
        "review:write",
        "relay:read",
    }
)
TOKEN_PATTERN = re.compile(r"[23456789ABCDEFGHJKLMNPQRSTUVWXYZ]{12}")
DNS_PATTERN = re.compile(
    r"(?=.{1,253}\Z)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+ts\.net\Z"
)


class RuntimeUnavailable(RuntimeError):
    """A trusted local dependency is unavailable or violated its contract."""


@dataclass(frozen=True)
class TailnetIdentity:
    dns_name: str
    login_name: str


@dataclass(frozen=True)
class LaunchConfiguration:
    listen_socket: str
    t3_port: int
    tailscale: str
    node: str
    t3_server: str
    base_dir: str
    home: str
    expected_node_name: str


def _utc_timestamp(value: Any) -> dt.datetime:
    if not isinstance(value, str) or not value:
        raise RuntimeUnavailable("invalid timestamp")
    try:
        parsed = dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError as error:
        raise RuntimeUnavailable("invalid timestamp") from error
    if parsed.tzinfo is None:
        raise RuntimeUnavailable("timestamp lacks timezone")
    return parsed.astimezone(dt.timezone.utc)


def _decode_identity_header(value: str) -> str:
    try:
        parts = email.header.decode_header(value)
        decoded: list[str] = []
        for payload, charset in parts:
            if isinstance(payload, bytes):
                decoded.append(payload.decode(charset or "ascii", errors="strict"))
            else:
                decoded.append(payload)
        result = "".join(decoded)
    except (LookupError, UnicodeError, ValueError) as error:
        raise RuntimeUnavailable("invalid identity header") from error
    if not result or any(ord(character) < 0x20 for character in result):
        raise RuntimeUnavailable("invalid identity header")
    return result


def _single_header(headers: Any, name: str, *, required: bool = True) -> str | None:
    values = headers.get_all(name, [])
    if not values:
        if required:
            raise PermissionError(name)
        return None
    if len(values) != 1 or not isinstance(values[0], str):
        raise PermissionError(name)
    value = values[0].strip()
    if not value:
        raise PermissionError(name)
    return value


def _valid_port(value: str) -> int:
    try:
        port = int(value)
    except ValueError as error:
        raise argparse.ArgumentTypeError("port must be an integer") from error
    if not 1 <= port <= 65535:
        raise argparse.ArgumentTypeError("port must be between 1 and 65535")
    return port


def _event_reason(error: RuntimeUnavailable) -> str:
    """Return a stable, non-secret journal label for a fixed internal error."""
    return re.sub(r"[^a-z0-9]+", "-", str(error).lower()).strip("-") or "unknown"


class MintLimiter:
    """Small in-memory limiter; restarting the service does not grant a secret."""

    def __init__(self) -> None:
        self._events: dict[str, collections.deque[float]] = {}
        self._lock = threading.Lock()

    def reserve(self, login_name: str, now: float) -> bool:
        with self._lock:
            events = self._events.setdefault(login_name, collections.deque())
            while events and now - events[0] >= 3600:
                events.popleft()
            if events and now - events[-1] < 10:
                return False
            if sum(1 for observed in events if now - observed < 60) >= 3:
                return False
            if len(events) >= 12:
                return False
            events.append(now)
            return True


class TailnetRuntime:
    def __init__(self, configuration: LaunchConfiguration) -> None:
        self.configuration = configuration
        self.limiter = MintLimiter()
        self.mint_lock = threading.BoundedSemaphore(1)
        self._identity: TailnetIdentity | None = None
        self._identity_deadline = 0.0
        self._identity_lock = threading.Lock()

    @staticmethod
    def event(name: str, status: int | str, *, reason: str | None = None) -> None:
        suffix = f" reason={reason}" if reason is not None else ""
        print(f"event={name} status={status}{suffix}", file=sys.stderr, flush=True)

    def identity(self) -> TailnetIdentity:
        now = time.monotonic()
        with self._identity_lock:
            if self._identity is not None and now < self._identity_deadline:
                return self._identity
            identity = self._load_identity()
            self._identity = identity
            self._identity_deadline = now + 30
            return identity

    def _load_identity(self) -> TailnetIdentity:
        try:
            result = subprocess.run(
                [self.configuration.tailscale, "status", "--json"],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                check=False,
                timeout=3,
            )
        except (OSError, subprocess.TimeoutExpired) as error:
            raise RuntimeUnavailable("tailscale status failed") from error
        if result.returncode != 0 or len(result.stdout) > MAX_STATUS_BYTES:
            raise RuntimeUnavailable("tailscale status failed")
        try:
            status = json.loads(result.stdout)
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            raise RuntimeUnavailable("tailscale status was not JSON") from error
        if not isinstance(status, dict) or status.get("BackendState") != "Running":
            raise RuntimeUnavailable("tailscale is not running")

        self_status = status.get("Self")
        users = status.get("User")
        if not isinstance(self_status, dict) or not isinstance(users, dict):
            raise RuntimeUnavailable("tailscale identity is absent")
        tags = self_status.get("Tags") or []
        if not isinstance(tags, list) or tags:
            raise RuntimeUnavailable("tagged nodes cannot launch browser sessions")
        user_id = self_status.get("UserID")
        if isinstance(user_id, bool) or not isinstance(user_id, (int, str)):
            raise RuntimeUnavailable("tailscale owner is absent")
        user = users.get(str(user_id))
        if not isinstance(user, dict):
            raise RuntimeUnavailable("tailscale owner is absent")

        dns_name = self_status.get("DNSName")
        login_name = user.get("LoginName")
        if not isinstance(dns_name, str) or not isinstance(login_name, str):
            raise RuntimeUnavailable("tailscale identity is incomplete")
        dns_name = dns_name.rstrip(".").lower()
        login_name = login_name.strip()
        if not DNS_PATTERN.fullmatch(dns_name):
            raise RuntimeUnavailable("tailscale DNS name is invalid")
        if dns_name.split(".", maxsplit=1)[0] != self.configuration.expected_node_name:
            raise RuntimeUnavailable("tailscale node name changed")
        if (
            not login_name
            or len(login_name) > 320
            or any(ord(char) < 0x20 for char in login_name)
        ):
            raise RuntimeUnavailable("tailscale login name is invalid")
        return TailnetIdentity(dns_name=dns_name, login_name=login_name)

    def session_is_valid(self, cookie: str) -> bool:
        connection = http.client.HTTPConnection(
            LOOPBACK,
            self.configuration.t3_port,
            timeout=SESSION_HTTP_TIMEOUT_SECONDS,
        )
        headers = {
            "Accept": "application/json",
            "Connection": "close",
            "User-Agent": "t3-tailnet-launch/1",
        }
        if cookie:
            headers["Cookie"] = cookie
        try:
            connection.request("GET", "/api/auth/session", headers=headers)
            response = connection.getresponse()
            body = response.read(MAX_JSON_BYTES + 1)
        except (OSError, http.client.HTTPException) as error:
            raise RuntimeUnavailable("T3 session endpoint failed") from error
        finally:
            connection.close()
        content_type = (
            response.getheader("Content-Type", "").split(";", maxsplit=1)[0].strip()
        )
        if (
            response.status != 200
            or content_type != "application/json"
            or len(body) > MAX_JSON_BYTES
        ):
            raise RuntimeUnavailable("T3 session endpoint violated its contract")
        try:
            state = json.loads(body)
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            raise RuntimeUnavailable("T3 session endpoint was not JSON") from error
        if not isinstance(state, dict) or state.get("authenticated") is not True:
            return False
        scopes = state.get("scopes")
        if (
            state.get("sessionMethod") != "browser-session-cookie"
            or not isinstance(scopes, list)
            or not all(isinstance(scope, str) for scope in scopes)
            or not REQUIRED_SCOPES.issubset(scopes)
        ):
            return False
        return _utc_timestamp(state.get("expiresAt")) > dt.datetime.now(dt.timezone.utc)

    def mint_pair_url(self, identity: TailnetIdentity) -> str:
        if not self.limiter.reserve(identity.login_name, time.monotonic()):
            raise BlockingIOError("pairing rate limit reached")
        if not self.mint_lock.acquire(blocking=False):
            raise BlockingIOError("pairing is already in progress")
        try:
            return self._run_pairing_cli(identity.dns_name)
        finally:
            self.mint_lock.release()

    def _run_pairing_cli(self, dns_name: str) -> str:
        argv = [
            self.configuration.node,
            self.configuration.t3_server,
            "--log-level",
            "error",
            "auth",
            "pairing",
            "create",
            "--base-dir",
            self.configuration.base_dir,
            "--ttl",
            PAIR_TTL,
            "--label",
            PAIR_LABEL,
            "--base-url",
            f"https://{dns_name}",
            "--json",
        ]
        environment = {
            "HOME": self.configuration.home,
            "T3CODE_HOME": self.configuration.base_dir,
            "LANG": "C.UTF-8",
            "PATH": "/run/current-system/sw/bin",
        }
        result: subprocess.CompletedProcess[bytes] | None = None
        for attempt in range(PAIRING_CLI_ATTEMPTS):
            try:
                result = subprocess.run(
                    argv,
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                    check=False,
                    timeout=PAIRING_CLI_TIMEOUT_SECONDS,
                    env=environment,
                )
            except OSError as error:
                raise RuntimeUnavailable("pairing CLI failed") from error
            except subprocess.TimeoutExpired as error:
                if attempt + 1 == PAIRING_CLI_ATTEMPTS:
                    raise RuntimeUnavailable("pairing CLI failed") from error
            else:
                if result.returncode == 0:
                    break
                if attempt + 1 == PAIRING_CLI_ATTEMPTS:
                    raise RuntimeUnavailable("pairing CLI failed")
            time.sleep(PAIRING_CLI_RETRY_DELAY_SECONDS)

        if result is None or result.returncode != 0:
            raise RuntimeUnavailable("pairing CLI failed")
        # A successful command may already have created a credential. Do not
        # retry contract or decoding failures and accidentally leave another
        # valid one-time grant behind.
        if len(result.stdout) > MAX_JSON_BYTES:
            raise RuntimeUnavailable("pairing CLI failed")
        try:
            document = json.loads(result.stdout)
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            raise RuntimeUnavailable("pairing CLI was not JSON") from error
        return self._validate_pairing(document, dns_name)

    @staticmethod
    def _validate_pairing(document: Any, dns_name: str) -> str:
        if not isinstance(document, dict):
            raise RuntimeUnavailable("pairing result was not an object")
        credential = document.get("credential")
        scopes = document.get("scopes")
        pair_url = document.get("pairUrl")
        if (
            not isinstance(credential, str)
            or not TOKEN_PATTERN.fullmatch(credential)
            or document.get("label") != PAIR_LABEL
            or not isinstance(scopes, list)
            or len(scopes) != len(REQUIRED_SCOPES)
            or not all(isinstance(scope, str) for scope in scopes)
            or frozenset(scopes) != REQUIRED_SCOPES
            or not isinstance(pair_url, str)
        ):
            raise RuntimeUnavailable("pairing result violated its contract")
        try:
            parsed_id = uuid.UUID(str(document.get("id")))
        except (ValueError, TypeError, AttributeError) as error:
            raise RuntimeUnavailable("pairing id is invalid") from error
        if str(parsed_id) != document.get("id"):
            raise RuntimeUnavailable("pairing id is not canonical")
        expires_at = _utc_timestamp(document.get("expiresAt"))
        remaining = (expires_at - dt.datetime.now(dt.timezone.utc)).total_seconds()
        if not 30 <= remaining <= 90:
            raise RuntimeUnavailable("pairing expiry is invalid")
        try:
            parsed_url = urllib.parse.urlsplit(pair_url)
            parsed_port = parsed_url.port
        except ValueError as error:
            raise RuntimeUnavailable("pairing URL is invalid") from error
        if (
            parsed_url.scheme != "https"
            or parsed_url.netloc != dns_name
            or parsed_url.path != "/pair"
            or parsed_url.query
            or parsed_url.fragment != f"token={credential}"
            or parsed_url.username is not None
            or parsed_url.password is not None
            or parsed_port is not None
        ):
            raise RuntimeUnavailable("pairing URL is invalid")
        return pair_url


class LaunchServer(http.server.ThreadingHTTPServer):
    """TCP server retained only for isolated tests; main uses UnixLaunchServer."""

    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address: tuple[str, int], runtime: TailnetRuntime):
        self.runtime = runtime
        super().__init__(address, LaunchHandler)


class UnixLaunchServer(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    """UID-scoped production listener for the Tailscale Serve backend."""

    daemon_threads = True
    backend_hosts = frozenset({"localhost"})

    def __init__(self, address: str, runtime: TailnetRuntime):
        self.runtime = runtime
        self.socket_path = Path(address)
        self._socket_identity: tuple[int, int] | None = None
        self._validate_path()
        super().__init__(address, LaunchHandler)

    def _validate_path(self) -> None:
        parent = self.socket_path.parent
        try:
            parent_status = os.stat(parent, follow_symlinks=False)
        except OSError as error:
            raise RuntimeUnavailable(
                "launcher socket directory is unavailable"
            ) from error
        if (
            not stat.S_ISDIR(parent_status.st_mode)
            or parent_status.st_uid != os.geteuid()
            or stat.S_IMODE(parent_status.st_mode) & 0o077
        ):
            raise RuntimeUnavailable("launcher socket directory is not private")
        try:
            os.lstat(self.socket_path)
        except FileNotFoundError:
            return
        except OSError as error:
            raise RuntimeUnavailable("launcher socket path is unavailable") from error
        raise RuntimeUnavailable("launcher socket path already exists")

    def server_bind(self) -> None:
        try:
            super().server_bind()
            socket_status = os.lstat(self.socket_path)
            self._socket_identity = (socket_status.st_dev, socket_status.st_ino)
            os.chmod(self.socket_path, 0o600, follow_symlinks=False)
            socket_status = os.lstat(self.socket_path)
        except OSError as error:
            raise RuntimeUnavailable("launcher socket creation failed") from error
        if (
            not stat.S_ISSOCK(socket_status.st_mode)
            or socket_status.st_uid != os.geteuid()
            or stat.S_IMODE(socket_status.st_mode) != 0o600
        ):
            raise RuntimeUnavailable("launcher socket is not private")

    def server_close(self) -> None:
        try:
            super().server_close()
        finally:
            identity = self._socket_identity
            self._socket_identity = None
            if identity is not None:
                try:
                    socket_status = os.lstat(self.socket_path)
                    if (
                        stat.S_ISSOCK(socket_status.st_mode)
                        and (socket_status.st_dev, socket_status.st_ino) == identity
                    ):
                        os.unlink(self.socket_path)
                except FileNotFoundError:
                    pass
                except OSError:
                    self.runtime.event("socket_cleanup_failed", 503)


class LaunchHandler(http.server.BaseHTTPRequestHandler):
    server_version = "t3-tailnet-launch"
    sys_version = ""

    @property
    def runtime(self) -> TailnetRuntime:
        return self.server.runtime  # type: ignore[attr-defined,no-any-return]

    def log_message(self, _format: str, *_arguments: Any) -> None:
        return

    def _send(
        self,
        status: int,
        *,
        location: str | None = None,
        retry_after: int | None = None,
        allow: str | None = None,
    ) -> None:
        self.send_response(status)
        # iOS uses the response metadata to decide whether a navigation is a
        # page or a download before following the redirect.  An empty response
        # with nosniff but no media type can therefore turn /launch into a
        # downloaded file even though desktop browsers follow Location.
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Disposition", "inline")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Pragma", "no-cache")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy", "default-src 'none'")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Length", "0")
        if location is not None:
            self.send_header("Location", location)
        if retry_after is not None:
            self.send_header("Retry-After", str(retry_after))
        if allow is not None:
            self.send_header("Allow", allow)
        self.end_headers()

    def _method_not_allowed(self) -> None:
        self.runtime.event("method_denied", 405)
        self._send(405, allow="GET")

    do_HEAD = _method_not_allowed
    do_POST = _method_not_allowed
    do_PUT = _method_not_allowed
    do_PATCH = _method_not_allowed
    do_DELETE = _method_not_allowed
    do_OPTIONS = _method_not_allowed
    do_TRACE = _method_not_allowed
    do_CONNECT = _method_not_allowed

    def do_GET(self) -> None:  # noqa: N802 - BaseHTTPRequestHandler API
        try:
            self._launch()
        except PermissionError:
            self.runtime.event("identity_denied", 403)
            self._send(403)
        except BlockingIOError:
            self.runtime.event("mint_limited", 429)
            self._send(429, retry_after=10)
        except RuntimeUnavailable as error:
            self.runtime.event(
                "dependency_unavailable", 503, reason=_event_reason(error)
            )
            self._send(503, retry_after=5)
        except Exception:
            self.runtime.event("internal_error", 503)
            self._send(503, retry_after=5)

    def _launch(self) -> None:
        target = urllib.parse.urlsplit(self.path)
        if (
            target.scheme
            or target.netloc
            or target.path != "/"
            or target.query
            or target.fragment
        ):
            self.runtime.event("path_denied", 404)
            self._send(404)
            return

        identity = self.runtime.identity()
        allowed_forwarded_hosts = {identity.dns_name, f"{identity.dns_name}:443"}
        allowed_backend_hosts = getattr(
            self.server, "backend_hosts", allowed_forwarded_hosts
        )
        host = _single_header(self.headers, "Host")
        forwarded_host = _single_header(self.headers, "X-Forwarded-Host")
        forwarded_proto = _single_header(self.headers, "X-Forwarded-Proto")
        header_info = _single_header(self.headers, "Tailscale-Headers-Info")
        request_login = _single_header(self.headers, "Tailscale-User-Login")
        if self.headers.get_all("Tailscale-Funnel-Request", []):
            raise PermissionError("funnel")
        try:
            decoded_login = _decode_identity_header(request_login)
        except RuntimeUnavailable as error:
            raise PermissionError("identity") from error
        if (
            host.lower() not in allowed_backend_hosts
            or forwarded_host.lower() not in allowed_forwarded_hosts
            or forwarded_proto.lower() != "https"
            or header_info != HEADER_INFO
            or decoded_login != identity.login_name
        ):
            raise PermissionError("identity")

        cookie_headers = self.headers.get_all("Cookie", [])
        if len(cookie_headers) > 1 or any(
            not isinstance(value, str) for value in cookie_headers
        ):
            raise PermissionError("cookie")
        cookie = cookie_headers[0] if cookie_headers else ""
        if len(cookie.encode("utf-8")) > MAX_COOKIE_BYTES:
            raise PermissionError("cookie")

        if self.runtime.session_is_valid(cookie):
            self.runtime.event("session_reused", 303)
            self._send(303, location=f"https://{identity.dns_name}/")
            return

        fetch_site = _single_header(self.headers, "Sec-Fetch-Site", required=False)
        fetch_mode = _single_header(self.headers, "Sec-Fetch-Mode", required=False)
        fetch_dest = _single_header(self.headers, "Sec-Fetch-Dest", required=False)
        if fetch_site is not None and fetch_site.lower() not in {"none", "same-origin"}:
            raise PermissionError("fetch metadata")
        if fetch_mode is not None and fetch_mode.lower() != "navigate":
            raise PermissionError("fetch metadata")
        if fetch_dest is not None and fetch_dest.lower() != "document":
            raise PermissionError("fetch metadata")

        pair_url = self.runtime.mint_pair_url(identity)
        self.runtime.event("session_bootstrapped", 303)
        self._send(303, location=pair_url)


def parse_arguments(argv: list[str] | None = None) -> LaunchConfiguration:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--listen-socket", required=True)
    parser.add_argument("--t3-port", type=_valid_port, default=39773)
    parser.add_argument("--tailscale", required=True)
    parser.add_argument("--node", required=True)
    parser.add_argument("--t3-server", required=True)
    parser.add_argument("--base-dir", required=True)
    parser.add_argument("--home", required=True)
    parser.add_argument("--expected-node-name", required=True)
    arguments = parser.parse_args(argv)
    for field in (
        "listen_socket",
        "tailscale",
        "node",
        "t3_server",
        "base_dir",
        "home",
    ):
        value = getattr(arguments, field)
        if not Path(value).is_absolute():
            parser.error(f"--{field.replace('_', '-')} must be an absolute path")
    if not re.fullmatch(
        r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", arguments.expected_node_name
    ):
        parser.error("--expected-node-name must be one lowercase DNS label")
    return LaunchConfiguration(**vars(arguments))


def main(argv: list[str] | None = None) -> int:
    os.umask(0o077)
    configuration = parse_arguments(argv)
    runtime = TailnetRuntime(configuration)
    server = UnixLaunchServer(configuration.listen_socket, runtime)

    def stop_server(_signal_number: int, _frame: Any) -> None:
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, stop_server)
    signal.signal(signal.SIGINT, stop_server)
    runtime.event("listener_ready", 200)
    try:
        server.serve_forever(poll_interval=0.5)
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
