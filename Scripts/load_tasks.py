"""Optional, bounded local workload for the 256-frame HAL probe."""
import concurrent.futures
import contextlib
import fcntl
import json
import math
from pathlib import Path
import struct
import subprocess
import tempfile
import threading
import wave


@contextlib.contextmanager
def load():
    # Two simultaneous test suites would silently double the competing work.
    root = Path("target")
    root.mkdir(exist_ok=True)
    with (root / "bridge-workload.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError("Another Bridge workload is active in this checkout") from None
        with _workload():
            yield


@contextlib.contextmanager
def _workload():
    with tempfile.TemporaryDirectory(prefix="bridge-load-") as tmp:
        root = Path(tmp)
        wav, aac = root / "input.wav", root / "encoded.m4a"
        with wave.open(str(wav), "wb") as audio:
            audio.setparams((2, 2, 48000, 0, "NONE", "NONE"))
            tone = b"".join(
                struct.pack("<hh", *(int(math.sin(i * math.pi * hz / 24000) * 1024)
                                     for hz in (180, 360)))
                for i in range(48000)
            )
            for _ in range(60):
                audio.writeframes(tone)
        mapping = root / "output.json"
        sources = Path("Sources/App/SwiftSources.txt").read_text().split()
        mapping.write_text(json.dumps({
            p: {"object": str(root / (Path(p).name + ".o"))} for p in sources
        }))
        compile_command = [
            "swiftc", "-O", "-j", "4", "-parse-as-library", "-import-objc-header",
            "Sources/CoreAudio/mixer.h", *sources, "-emit-object", "-module-name", "BridgeLoad",
            "-output-file-map", str(mapping),
        ]
        encode_command = [
            "afconvert", "-f", "m4af", "-d", "aac", "-b", "192000", str(wav), str(aac)
        ]
        stop = threading.Event()

        def repeat(command):
            count = 0
            while not stop.is_set():
                subprocess.run(command, check=True, timeout=180)
                count += 1
            return count

        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            builds = pool.submit(repeat, compile_command)
            transcodes = pool.submit(repeat, encode_command)
            try:
                yield
            finally:
                stop.set()
                print("Background tasks completed (includes jobs finishing after probe): "
                      f"{builds.result()} four-job Swift release compiles, "
                      f"{transcodes.result()} one-minute stereo AAC encodes")
