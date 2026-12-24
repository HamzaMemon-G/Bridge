"""Run the isolated HAL probe with a localhost VBAN return stream."""
import contextlib
import os
import socket
import subprocess
import sys
import tempfile


def measure(seconds):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock, tempfile.TemporaryFile() as stats:
        sock.bind(("127.0.0.1", 0))
        stats.truncate(4096)
        env = dict(os.environ, BRIDGE_PROBE_FD=str(stats.fileno()))
        with subprocess.Popen(
            ["target/live-peer", str(sock.fileno())],
            pass_fds=(sock.fileno(), stats.fileno()), env=env
        ) as peer:
            try:
                result = subprocess.call(
                    ["target/live-load", str(seconds), str(sock.getsockname()[1])],
                    pass_fds=(stats.fileno(),), env=env
                )
            finally:
                sock.sendto(b"", sock.getsockname())
                try:
                    peer.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    peer.terminate()
                    peer.wait()
            return result or peer.returncode


if __name__ == "__main__":
    duration = int(sys.argv[1])
    if not 1 <= duration <= 120:
        sys.exit("Use a duration of 1–120 seconds")
    if os.environ.get("BRIDGE_TEST_LOAD") == "1":
        from load_tasks import load
        tasks = load()
    else:
        tasks = contextlib.nullcontext()
    with tasks:
        status = measure(duration)
    sys.exit(status)
