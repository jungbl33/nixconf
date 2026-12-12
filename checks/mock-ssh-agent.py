#!/usr/bin/env python3
"""Minimal mock SSH agent replying to SSH_AGENTC_REQUEST_IDENTITIES."""

from __future__ import annotations

import base64
import socket
import struct
import sys


def pack_str(data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + data


def recv_exact(conn: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = conn.recv(n - len(buf))
        if not chunk:
            return b""
        buf.extend(chunk)
    return bytes(buf)


MAX_MSG_LEN = 65536


def main() -> int:
    sock_path, ready_path, key_spec, comment, mode = sys.argv[1:6]
    if mode not in ("exact", "mismatch"):
        raise ValueError(f"unsupported mock-ssh-agent mode: {mode!r}")
    _key_type, key_b64 = key_spec.split()[:2]
    blob = bytearray(base64.b64decode(key_b64))
    if mode == "mismatch":
        blob[-1] ^= 0x01
    blob_bytes = bytes(blob)
    comment_bytes = comment.encode("utf-8")

    answer = pack_str(
        bytes([12]) + struct.pack(">I", 1) + pack_str(blob_bytes) + pack_str(comment_bytes)
    )

    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as srv:
        srv.bind(sock_path)
        srv.listen(8)
        with open(ready_path, "w", encoding="utf-8"):
            pass

        while True:
            conn, _ = srv.accept()
            with conn:
                while True:
                    hdr = recv_exact(conn, 4)
                    if not hdr:
                        break
                    msg_len = struct.unpack(">I", hdr)[0]
                    if msg_len > MAX_MSG_LEN:
                        break
                    payload = recv_exact(conn, msg_len)
                    if len(payload) < msg_len:
                        break
                    if payload[:1] == b"\x0b":
                        conn.sendall(answer)
                    else:
                        conn.sendall(pack_str(bytes([5])))


if __name__ == "__main__":
    raise SystemExit(main())
