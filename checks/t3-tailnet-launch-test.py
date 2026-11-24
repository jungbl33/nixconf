#!/usr/bin/env python3
"""Deterministic security-boundary tests for the T3 tailnet launcher."""

from __future__ import annotations

import contextlib
import copy
import datetime as dt
import http.client
import http.server
import importlib.util
import json
import os
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock


BROKER_PATH = Path(
    os.environ.get(
        "T3_TAILNET_BROKER",
        Path(__file__).resolve().parents[1]
        / "hosts"
        / "orion"
        / "t3"
        / "t3-tailnet-launch.py",
    )
)
SPEC = importlib.util.spec_from_file_location("t3_tailnet_launch", BROKER_PATH)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError(f"cannot load broker module from {BROKER_PATH}")
BROKER = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = BROKER
SPEC.loader.exec_module(BROKER)


DNS_NAME = "orion.example.ts.net"
LOGIN_NAME = "owner@example.com"
PAIR_TOKEN = "23456789ABCD"
PAIR_URL = f"https://{DNS_NAME}/pair#token={PAIR_TOKEN}"


class FakeRuntime:
    """Small observable runtime used to test only the HTTP trust boundary."""

    def __init__(self, *, session_valid: bool) -> None:
        self.identity_value = BROKER.TailnetIdentity(DNS_NAME, LOGIN_NAME)
        self.session_valid = session_valid
        self.identity_calls = 0
        self.session_cookies: list[str] = []
        self.mint_identities: list[object] = []
        self.events: list[tuple[str, int | str]] = []
        self.event_reasons: list[tuple[str, int | str, str | None]] = []
        self.mint_error: BaseException | None = None

    def identity(self):
        self.identity_calls += 1
        return self.identity_value

    def session_is_valid(self, cookie: str) -> bool:
        self.session_cookies.append(cookie)
        return self.session_valid

    def mint_pair_url(self, identity) -> str:
        self.mint_identities.append(identity)
        if self.mint_error is not None:
            raise self.mint_error
        return PAIR_URL

    def event(self, name: str, status: int | str, *, reason: str | None = None) -> None:
        self.events.append((name, status))
        self.event_reasons.append((name, status, reason))


@contextlib.contextmanager
def running_server(runtime: FakeRuntime):
    server = BROKER.LaunchServer(("127.0.0.1", 0), runtime)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield server.server_address
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=2)
        if thread.is_alive():
            raise RuntimeError("launcher test server did not stop")


def request(
    runtime: FakeRuntime,
    headers: dict[str, str],
    path: str = "/",
    method: str = "GET",
):
    with running_server(runtime) as address:
        connection = http.client.HTTPConnection(*address, timeout=2)
        try:
            connection.request(method, path, headers=headers)
            response = connection.getresponse()
            body = response.read()
            return response.status, dict(response.getheaders()), body
        finally:
            connection.close()


def trusted_headers() -> dict[str, str]:
    return {
        "Host": DNS_NAME,
        "X-Forwarded-Host": DNS_NAME,
        "X-Forwarded-Proto": "https",
        "Tailscale-Headers-Info": BROKER.HEADER_INFO,
        "Tailscale-User-Login": LOGIN_NAME,
        "Sec-Fetch-Site": "none",
        "Sec-Fetch-Mode": "navigate",
        "Sec-Fetch-Dest": "document",
        "Cookie": "t3_session=test-session",
    }


class LaunchHandlerTests(unittest.TestCase):
    def test_head_probe_is_inline_without_session_or_mint(self) -> None:
        runtime = FakeRuntime(session_valid=False)

        status, headers, body = request(runtime, trusted_headers(), method="HEAD")

        self.assertEqual(status, 405)
        self.assertEqual(headers["Allow"], "GET")
        self.assertEqual(headers["Content-Type"], "text/html; charset=utf-8")
        self.assertEqual(headers["Content-Disposition"], "inline")
        self.assertEqual(body, b"")
        self.assertEqual(runtime.session_cookies, [])
        self.assertEqual(runtime.mint_identities, [])

    def test_identity_headers_are_required_before_session_or_mint(self) -> None:
        cases = {
            "missing-login": ("Tailscale-User-Login", None),
            "wrong-login": ("Tailscale-User-Login", "attacker@example.com"),
            "missing-serve-marker": ("Tailscale-Headers-Info", None),
            "funnel-request": ("Tailscale-Funnel-Request", "true"),
        }
        for label, (header, value) in cases.items():
            with self.subTest(label=label):
                runtime = FakeRuntime(session_valid=False)
                headers = trusted_headers()
                if value is None:
                    headers.pop(header)
                else:
                    headers[header] = value

                status, response_headers, body = request(runtime, headers)

                self.assertEqual(status, 403)
                self.assertEqual(
                    response_headers["Content-Type"], "text/html; charset=utf-8"
                )
                self.assertEqual(response_headers["Content-Disposition"], "inline")
                self.assertEqual(response_headers["Cache-Control"], "no-store")
                self.assertEqual(body, b"")
                self.assertEqual(runtime.session_cookies, [])
                self.assertEqual(runtime.mint_identities, [])

    def test_valid_session_redirects_home_without_minting(self) -> None:
        runtime = FakeRuntime(session_valid=True)

        status, headers, body = request(runtime, trusted_headers())

        self.assertEqual(status, 303)
        self.assertEqual(headers["Location"], f"https://{DNS_NAME}/")
        self.assertEqual(headers["Content-Type"], "text/html; charset=utf-8")
        self.assertEqual(headers["Content-Disposition"], "inline")
        self.assertEqual(body, b"")
        self.assertEqual(runtime.session_cookies, ["t3_session=test-session"])
        self.assertEqual(runtime.mint_identities, [])
        self.assertIn(("session_reused", 303), runtime.events)

    def test_invalid_session_mints_one_pairing_redirect(self) -> None:
        runtime = FakeRuntime(session_valid=False)

        status, headers, body = request(runtime, trusted_headers())

        self.assertEqual(status, 303)
        self.assertEqual(headers["Location"], PAIR_URL)
        self.assertEqual(headers["Content-Type"], "text/html; charset=utf-8")
        self.assertEqual(headers["Content-Disposition"], "inline")
        self.assertEqual(body, b"")
        self.assertEqual(runtime.session_cookies, ["t3_session=test-session"])
        self.assertEqual(runtime.mint_identities, [runtime.identity_value])
        self.assertIn(("session_bootstrapped", 303), runtime.events)

    def test_cross_site_navigation_is_denied_before_mint(self) -> None:
        runtime = FakeRuntime(session_valid=False)
        headers = trusted_headers()
        headers["Sec-Fetch-Site"] = "cross-site"

        status, _, body = request(runtime, headers)

        self.assertEqual(status, 403)
        self.assertEqual(body, b"")
        self.assertEqual(runtime.session_cookies, ["t3_session=test-session"])
        self.assertEqual(runtime.mint_identities, [])

    def test_limited_mint_returns_retryable_429(self) -> None:
        runtime = FakeRuntime(session_valid=False)
        runtime.mint_error = BlockingIOError("limited")

        status, headers, body = request(runtime, trusted_headers())

        self.assertEqual(status, 429)
        self.assertEqual(headers["Retry-After"], "10")
        self.assertEqual(body, b"")
        self.assertEqual(len(runtime.mint_identities), 1)

    def test_dependency_failure_is_inline_and_safely_classified(self) -> None:
        runtime = FakeRuntime(session_valid=False)
        runtime.mint_error = BROKER.RuntimeUnavailable("pairing CLI failed")

        status, headers, body = request(runtime, trusted_headers())

        self.assertEqual(status, 503)
        self.assertEqual(headers["Retry-After"], "5")
        self.assertEqual(headers["Content-Type"], "text/html; charset=utf-8")
        self.assertEqual(headers["Content-Disposition"], "inline")
        self.assertEqual(body, b"")
        self.assertIn(
            ("dependency_unavailable", 503, "pairing-cli-failed"),
            runtime.event_reasons,
        )


class UnixLaunchServerTests(unittest.TestCase):
    @staticmethod
    def unix_request(socket_path: Path, headers: dict[str, str]) -> bytes:
        wire_headers = "".join(
            f"{name}: {value}\r\n" for name, value in headers.items()
        )
        request_bytes = (
            f"GET / HTTP/1.1\r\n{wire_headers}Connection: close\r\n\r\n"
        ).encode("ascii")
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.settimeout(2)
            client.connect(str(socket_path))
            client.sendall(request_bytes)
            chunks: list[bytes] = []
            while True:
                chunk = client.recv(4096)
                if not chunk:
                    break
                chunks.append(chunk)
        return b"".join(chunks)

    def test_private_unix_listener_requires_localhost_and_serves_http(self) -> None:
        runtime = FakeRuntime(session_valid=True)
        with tempfile.TemporaryDirectory() as directory:
            socket_path = Path(directory) / "launch.sock"
            server = BROKER.UnixLaunchServer(str(socket_path), runtime)
            self.assertEqual(stat.S_IMODE(os.lstat(socket_path).st_mode), 0o600)

            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                forged_headers = trusted_headers()
                forged_response = self.unix_request(socket_path, forged_headers)
                self.assertTrue(forged_response.startswith(b"HTTP/1.0 403 "))
                self.assertEqual(runtime.session_cookies, [])
                self.assertEqual(runtime.mint_identities, [])

                proxied_headers = trusted_headers()
                proxied_headers["Host"] = "localhost"
                response = self.unix_request(socket_path, proxied_headers)
                self.assertTrue(response.startswith(b"HTTP/1.0 303 "), response)
                self.assertIn(f"Location: https://{DNS_NAME}/\r\n".encode(), response)
                self.assertEqual(runtime.session_cookies, ["t3_session=test-session"])
                self.assertEqual(runtime.mint_identities, [])
            finally:
                server.shutdown()
                server.server_close()
                thread.join(timeout=2)

            self.assertFalse(thread.is_alive())
            self.assertFalse(socket_path.exists())

    def test_unix_listener_rejects_nonprivate_parent_directory(self) -> None:
        runtime = FakeRuntime(session_valid=True)
        with tempfile.TemporaryDirectory() as directory:
            os.chmod(directory, 0o755)
            socket_path = Path(directory) / "launch.sock"
            with self.assertRaises(BROKER.RuntimeUnavailable):
                BROKER.UnixLaunchServer(str(socket_path), runtime)
            self.assertFalse(socket_path.exists())


class RuntimeContractTests(unittest.TestCase):
    @staticmethod
    def configuration(t3_port: int = 39773):
        return BROKER.LaunchConfiguration(
            listen_socket="/run/t3code-tailnet-launch/launch.sock",
            t3_port=t3_port,
            tailscale="/bin/tailscale",
            t3_executable="/bin/t3",
            base_dir="/var/lib/t3",
            home="/var/lib/t3",
            expected_node_name="orion",
        )

    def test_load_identity_validates_status_json(self) -> None:
        status = {
            "BackendState": "Running",
            "Self": {
                "DNSName": f"{DNS_NAME}.",
                "Tags": [],
                "UserID": 42,
            },
            "User": {"42": {"LoginName": LOGIN_NAME}},
        }
        completed = subprocess.CompletedProcess(
            args=[], returncode=0, stdout=json.dumps(status).encode()
        )
        runtime = BROKER.TailnetRuntime(self.configuration())

        with mock.patch.object(BROKER.subprocess, "run", return_value=completed) as run:
            identity = runtime._load_identity()

        self.assertEqual(identity, BROKER.TailnetIdentity(DNS_NAME, LOGIN_NAME))
        self.assertEqual(
            run.call_args.args[0],
            ["/bin/tailscale", "status", "--json"],
        )

    def test_session_validation_uses_the_t3_http_contract(self) -> None:
        expires_at = dt.datetime.now(dt.timezone.utc) + dt.timedelta(minutes=5)
        document = {
            "authenticated": True,
            "sessionMethod": "browser-session-cookie",
            "scopes": sorted(BROKER.REQUIRED_SCOPES),
            "expiresAt": expires_at.isoformat(),
        }
        body = json.dumps(document).encode()

        class SessionHandler(http.server.BaseHTTPRequestHandler):
            def log_message(self, _format, *args):
                return

            def do_GET(self):  # noqa: N802 - BaseHTTPRequestHandler API
                self.server.observed_path = self.path
                self.server.observed_cookie = self.headers.get("Cookie")
                self.server.observed_host = self.headers.get("Host")
                self.send_response(200)
                self.send_header("Content-Type", "application/json; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        server = http.server.HTTPServer(("127.0.0.1", 0), SessionHandler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            runtime = BROKER.TailnetRuntime(
                self.configuration(t3_port=server.server_address[1])
            )
            self.assertTrue(runtime.session_is_valid("t3_session=contract-test"))
            self.assertEqual(server.observed_path, "/api/auth/session")
            self.assertEqual(server.observed_cookie, "t3_session=contract-test")
            host_port = server.server_address[1]
            self.assertIn(server.observed_host, (f"127.0.0.1:{host_port}", f"localhost:{host_port}"))
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=2)

        self.assertFalse(thread.is_alive())


class PairingValidationTests(unittest.TestCase):
    @staticmethod
    def valid_document() -> dict[str, object]:
        expires_at = dt.datetime.now(dt.timezone.utc) + dt.timedelta(seconds=60)
        return {
            "id": "11111111-2222-4333-8444-555555555555",
            "credential": PAIR_TOKEN,
            "label": BROKER.PAIR_LABEL,
            "scopes": sorted(BROKER.REQUIRED_SCOPES),
            "pairUrl": PAIR_URL,
            "expiresAt": expires_at.isoformat(),
        }

    def test_valid_pairing_result_is_accepted(self) -> None:
        self.assertEqual(
            BROKER.TailnetRuntime._validate_pairing(self.valid_document(), DNS_NAME),
            PAIR_URL,
        )

    def test_malformed_pairing_results_are_rejected(self) -> None:
        mutations = {
            "bad-token": lambda document: document.update(credential="AAAAAAAAAAAA"),
            "wrong-origin": lambda document: document.update(
                pairUrl=f"https://attacker.example/pair#token={PAIR_TOKEN}"
            ),
            "query-present": lambda document: document.update(
                pairUrl=f"https://{DNS_NAME}/pair?next=evil#token={PAIR_TOKEN}"
            ),
            "scope-missing": lambda document: document.update(
                scopes=sorted(BROKER.REQUIRED_SCOPES)[1:]
            ),
            "noncanonical-id": lambda document: document.update(
                id="AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
            ),
            "short-expiry": lambda document: document.update(
                expiresAt=(
                    dt.datetime.now(dt.timezone.utc) + dt.timedelta(seconds=5)
                ).isoformat()
            ),
        }
        for label, mutate in mutations.items():
            with self.subTest(label=label):
                document = copy.deepcopy(self.valid_document())
                mutate(document)
                with self.assertRaises(BROKER.RuntimeUnavailable):
                    BROKER.TailnetRuntime._validate_pairing(document, DNS_NAME)

    def test_pairing_cli_timeout_and_malformed_json_fail_closed(self) -> None:
        configuration = BROKER.LaunchConfiguration(
            listen_socket="/run/t3code-tailnet-launch/launch.sock",
            t3_port=39773,
            tailscale="/bin/tailscale",
            t3_executable="/bin/t3",
            base_dir="/var/lib/t3",
            home="/var/lib/t3",
            expected_node_name="orion",
        )
        runtime = BROKER.TailnetRuntime(configuration)

        with (
            mock.patch.object(
                BROKER.subprocess,
                "run",
                side_effect=subprocess.TimeoutExpired(cmd=["/bin/t3"], timeout=5),
            ) as run,
            mock.patch.object(BROKER.time, "sleep") as sleep,
        ):
            with self.assertRaises(BROKER.RuntimeUnavailable):
                runtime._run_pairing_cli(DNS_NAME)
        self.assertEqual(run.call_count, BROKER.PAIRING_CLI_ATTEMPTS)
        self.assertEqual(sleep.call_count, BROKER.PAIRING_CLI_ATTEMPTS - 1)

        malformed = subprocess.CompletedProcess(
            args=["/bin/t3"], returncode=0, stdout=b"{"
        )
        with mock.patch.object(BROKER.subprocess, "run", return_value=malformed) as run:
            with self.assertRaises(BROKER.RuntimeUnavailable):
                runtime._run_pairing_cli(DNS_NAME)
        run.assert_called_once()

    def test_pairing_cli_retries_a_transient_process_failure(self) -> None:
        runtime = BROKER.TailnetRuntime(
            BROKER.LaunchConfiguration(
                listen_socket="/run/t3code-tailnet-launch/launch.sock",
                t3_port=39773,
                tailscale="/bin/tailscale",
                t3_executable="/bin/t3",
                base_dir="/var/lib/t3",
                home="/var/lib/t3",
                expected_node_name="orion",
            )
        )
        failed = subprocess.CompletedProcess(
            args=["/bin/t3"], returncode=1, stdout=b""
        )
        succeeded = subprocess.CompletedProcess(
            args=["/bin/t3"],
            returncode=0,
            stdout=json.dumps(self.valid_document()).encode(),
        )

        with (
            mock.patch.object(
                BROKER.subprocess, "run", side_effect=[failed, succeeded]
            ) as run,
            mock.patch.object(BROKER.time, "sleep") as sleep,
        ):
            self.assertEqual(runtime._run_pairing_cli(DNS_NAME), PAIR_URL)

        self.assertEqual(run.call_count, 2)
        self.assertEqual(
            run.call_args_list[0].args[0],
            [
                "/bin/t3",
                "--log-level",
                "error",
                "auth",
                "pairing",
                "create",
                "--base-dir",
                "/var/lib/t3",
                "--ttl",
                "60s",
                "--label",
                BROKER.PAIR_LABEL,
                "--base-url",
                f"https://{DNS_NAME}",
                "--json",
            ],
        )
        sleep.assert_called_once_with(BROKER.PAIRING_CLI_RETRY_DELAY_SECONDS)


class MintLimiterTests(unittest.TestCase):
    def test_per_identity_burst_and_hourly_limits(self) -> None:
        burst = BROKER.MintLimiter()
        self.assertTrue(burst.reserve(LOGIN_NAME, 0.0))
        self.assertFalse(burst.reserve(LOGIN_NAME, 9.999))
        self.assertTrue(burst.reserve(LOGIN_NAME, 10.0))
        self.assertTrue(burst.reserve(LOGIN_NAME, 20.0))
        self.assertFalse(burst.reserve(LOGIN_NAME, 30.0))
        self.assertTrue(burst.reserve("other@example.com", 1.0))
        self.assertTrue(burst.reserve(LOGIN_NAME, 60.0))

        hourly = BROKER.MintLimiter()
        for index in range(12):
            with self.subTest(hourly_reservation=index):
                self.assertTrue(hourly.reserve(LOGIN_NAME, float(index * 300)))
        self.assertFalse(hourly.reserve(LOGIN_NAME, 3599.0))
        self.assertTrue(hourly.reserve(LOGIN_NAME, 3600.0))


if __name__ == "__main__":
    unittest.main(verbosity=2)
