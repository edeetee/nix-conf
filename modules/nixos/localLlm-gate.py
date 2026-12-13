#!/usr/bin/env python3
"""HTTP-aware front door for the local LLM endpoint.

Why this exists
---------------
`llama-server` cannot inherit a listening socket (no LISTEN_FDS), so on-demand
loading has to be arranged outside it. The obvious arrangement — a systemd
socket plus `systemd-socket-proxyd` — starts the model on *any* TCP connection,
so a port scan, a health probe or an over-eager dashboard wakes a 16.5 GiB model
and holds the GPU for the length of a load. That is the opposite of on-demand.

So the decision is moved to where the request is actually visible: this gate
reads the request line and headers of the first request on each connection and
only touches the model for an allowlisted model path (`POST /v1/chat/completions`
and friends). Anything else — probes, `/`, favicon fetches, HTTP without a known
path — gets a small 404 and the model is left alone. Bytes are then spliced
verbatim in both directions, so streaming completions are unaffected.

Lifecycle
---------
    no connections          -> nothing running, 0 VRAM
    first genuine request   -> `systemctl start localLlm.service`, wait for the
                               backend port to accept (a cold load is minutes),
                               proxy the connection through
    last connection closes  -> after --idle-exit seconds, `systemctl stop
                               localLlm.service`, returning all VRAM

The gate itself is a few MB of RSS and never touches the GPU.

Clients therefore see: connection accepted, `POST /v1/chat/completions` answers
(after the load), and no state to manage. A client that asks for something else
learns immediately that this is not the endpoint it wants.
"""

from __future__ import annotations

import argparse
import select
import shlex
import socket
import subprocess
import sys
import threading
import time

HEAD_LIMIT = 8192
HEAD_TIMEOUT = 10.0
READY_POLL = 1.0
JANITOR_TICK = 2.0
MAX_CONNECTIONS = 16

NOT_FOUND = (
    b"HTTP/1.1 404 Not Found\r\n"
    b"Content-Type: application/json\r\n"
    b"Content-Length: 96\r\n"
    b"Connection: close\r\n"
    b"\r\n"
    b'{"error":{"message":"not a model request; the local LLM was not started",'
    b'"type":"not_found"}}\n'
)

UNAVAILABLE = (
    b"HTTP/1.1 503 Service Unavailable\r\n"
    b"Content-Type: application/json\r\n"
    b"Content-Length: 82\r\n"
    b"Connection: close\r\n"
    b"\r\n"
    b'{"error":{"message":"the local LLM refused to start","type":"unavailable"}}\n'
)


def parse_request(head: bytes) -> tuple[str, str] | None:
    """Return (method, path) from an HTTP request head, or None if unreadable."""
    try:
        line = head.split(b"\r\n", 1)[0].decode("latin-1")
    except Exception:
        return None
    parts = line.split(" ")
    if len(parts) < 2:
        return None
    method, target = parts[0].upper(), parts[1]
    path = target.split("?", 1)[0]
    return method, path


class Backend:
    """Owns the start/stop of the model and the idle bookkeeping."""

    def __init__(self, args: argparse.Namespace) -> None:
        self.args = args
        self.lock = threading.Lock()
        self.active = 0
        self.running = False
        self.last_used = time.monotonic()

    def _systemctl(self, verb: str) -> bool:
        try:
            return (
                subprocess.run(
                    [*shlex.split(self.args.systemctl), verb, "localLlm.service"],
                    check=False,
                    timeout=180,
                ).returncode
                == 0
            )
        except (OSError, subprocess.TimeoutExpired) as error:
            print(f"gate: systemctl {verb} failed: {error}", file=sys.stderr, flush=True)
            return False

    def ensure_running(self) -> bool:
        """Start the backend if needed and wait for its port to accept."""
        with self.lock:
            already = self.running
        if not already:
            print("gate: starting localLlm.service", flush=True)
            # The start is not serialised: two simultaneous first requests both
            # run `systemctl start`, which is idempotent and only delays us.
            if not self._systemctl("start"):
                return False
            with self.lock:
                self.running = True
        deadline = time.monotonic() + self.args.ready_timeout
        while time.monotonic() < deadline:
            try:
                with socket.create_connection(
                    (self.args.backend_host, self.args.backend_port), timeout=2.0
                ):
                    return True
            except OSError:
                time.sleep(READY_POLL)
        print("gate: backend never accepted", file=sys.stderr, flush=True)
        return False

    def enter(self) -> None:
        with self.lock:
            self.active += 1
            self.last_used = time.monotonic()

    def leave(self) -> None:
        with self.lock:
            self.active -= 1
            self.last_used = time.monotonic()

    def janitor(self) -> None:
        """Stop the model once it has been idle long enough."""
        while True:
            time.sleep(JANITOR_TICK)
            with self.lock:
                idle = (
                    self.running
                    and self.active == 0
                    and (time.monotonic() - self.last_used) >= self.args.idle_exit
                )
            if not idle:
                continue
            print("gate: idle, stopping localLlm.service", flush=True)
            if self._systemctl("stop"):
                with self.lock:
                    self.running = False


def relay(client: socket.socket, backend: socket.socket) -> None:
    """Copy bytes both ways until either side closes."""
    sockets = [client, backend]
    try:
        while True:
            readable, _, _ = select.select(sockets, [], [], 300)
            if not readable:
                continue
            for source in readable:
                try:
                    chunk = source.recv(65536)
                except OSError:
                    return
                if not chunk:
                    return
                target = backend if source is client else client
                try:
                    target.sendall(chunk)
                except OSError:
                    return
    finally:
        for item in sockets:
            try:
                item.close()
            except OSError:
                pass


def handle(conn: socket.socket, args: argparse.Namespace, backend: Backend) -> None:
    try:
        conn.settimeout(HEAD_TIMEOUT)
        head = b""
        while b"\r\n\r\n" not in head and len(head) < HEAD_LIMIT:
            chunk = conn.recv(HEAD_LIMIT - len(head))
            if not chunk:
                break
            head += chunk
        request = parse_request(head)
        if request is None:
            conn.sendall(NOT_FOUND)
            return
        method, path = request
        # Only the *decision to start* is gated. Once the model is up, every
        # request is passed through: a probe then costs nothing, and clients
        # that need /v1/models or /health work normally.
        with backend.lock:
            running = backend.running
        if not running:
            if method != "POST" or not any(
                path == prefix or path.startswith(prefix.rstrip("/") + "/")
                for prefix in args.allow
            ):
                print(f"gate: not a model request: {method} {path}", flush=True)
                conn.sendall(NOT_FOUND)
                return

        backend.enter()
        try:
            if not backend.ensure_running():
                conn.sendall(UNAVAILABLE)
                return
            upstream = socket.create_connection(
                (args.backend_host, args.backend_port), timeout=args.ready_timeout
            )
            upstream.sendall(head)
            conn.settimeout(None)
            upstream.settimeout(None)
            relay(conn, upstream)
        finally:
            backend.leave()
    except OSError as error:
        print(f"gate: connection error: {error}", file=sys.stderr, flush=True)
    finally:
        try:
            conn.close()
        except OSError:
            pass


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--listen-host", default="0.0.0.0")
    parser.add_argument("--listen-port", type=int, required=True)
    parser.add_argument("--backend-host", default="127.0.0.1")
    parser.add_argument("--backend-port", type=int, required=True)
    parser.add_argument("--allow", action="append", default=[])
    parser.add_argument("--idle-exit", type=int, default=60)
    parser.add_argument("--ready-timeout", type=int, default=900)
    parser.add_argument("--systemctl", default="systemctl")
    args = parser.parse_args(argv)

    backend = Backend(args)
    threading.Thread(target=backend.janitor, daemon=True).start()

    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind((args.listen_host, args.listen_port))
    server.listen(MAX_CONNECTIONS)
    print(
        f"gate: listening on {args.listen_host}:{args.listen_port}, "
        f"backend {args.backend_host}:{args.backend_port}, "
        f"allow {args.allow}, idle-exit {args.idle_exit}s",
        flush=True,
    )
    while True:
        try:
            conn, address = server.accept()
        except OSError as error:
            print(f"gate: accept failed: {error}", file=sys.stderr, flush=True)
            continue
        print(f"gate: connection from {address[0]}:{address[1]}", flush=True)
        threading.Thread(target=handle, args=(conn, args, backend), daemon=True).start()


if __name__ == "__main__":
    raise SystemExit(main())
