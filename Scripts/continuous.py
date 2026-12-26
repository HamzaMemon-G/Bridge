"""Three full unpaced 256-frame passes during concurrent Swift builds and AAC encoding."""
import os
from pathlib import Path
import re
import subprocess
import tempfile

from load_tasks import load


def main():
    os.chdir(Path(__file__).resolve().parent.parent)
    subprocess.run(["cargo", "build", "--locked", "--release"], check=True)
    with tempfile.TemporaryDirectory(dir="target", prefix="continuous-") as work:
        return run(Path(work) / "bench")


def run(executable):
    subprocess.run([
        "clang", "-I.", "-ISources/CoreAudio", "-O3", "Tests/Bench.c",
        "target/release/libbridge_engine.a", "-framework", "Security",
        "-framework", "CoreFoundation", "-o", executable,
    ], check=True)
    env = dict(os.environ, BRIDGE_BENCH_CONTINUOUS="1")
    blocks = cpu = wall = 0
    pattern = r"Continuous: (\d+) blocks in [\d.]+ s, CPU misses (\d+), wall-only misses (\d+)"
    with load():
        for index in range(1, 4):
            result = subprocess.run([executable], env=env, capture_output=True,
                                    text=True, timeout=180)
            report = Path(f"target/continuous-{index}.log")
            report.write_text(result.stdout + result.stderr)
            result.check_returncode()
            match = re.search(pattern, result.stderr)
            if not match or int(match[1]) != 202500 or result.stdout.count("over budget ") != 18:
                raise RuntimeError(f"Incomplete pass, see {report}")
            print(f"{report}  {match[0]}", flush=True)
            blocks += int(match[1])
            cpu += int(match[2])
            wall += int(match[3])
    print(f"{blocks} blocks, CPU misses {cpu}, wall-only misses {wall}")
    return int(cpu + wall > 0)


if __name__ == "__main__":
    raise SystemExit(main())
