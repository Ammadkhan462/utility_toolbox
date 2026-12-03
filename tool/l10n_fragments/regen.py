"""Merge every fragment into the ARB files and regenerate AppLocalizations.

Safe to run from several terminals at once: a lock file makes concurrent
runs take turns, so the ARB files and lib/l10n/gen are never written by two
processes at the same time.

  python tool/l10n_fragments/regen.py
"""
import os
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LOCK = ROOT / ".dart_tool" / "l10n_regen.lock"


def acquire(timeout=600):
    LOCK.parent.mkdir(parents=True, exist_ok=True)
    start = time.time()
    while True:
        try:
            fd = os.open(LOCK, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
            os.write(fd, str(os.getpid()).encode())
            os.close(fd)
            return
        except FileExistsError:
            # A crashed run can leave the lock behind; treat it as stale
            # after 5 minutes.
            try:
                if time.time() - LOCK.stat().st_mtime > 300:
                    LOCK.unlink()
                    continue
            except FileNotFoundError:
                continue
            if time.time() - start > timeout:
                raise SystemExit("timed out waiting for " + str(LOCK))
            time.sleep(1)


def main():
    acquire()
    try:
        subprocess.run([sys.executable, str(Path(__file__).parent / "merge.py")], check=True)
        flutter = "flutter.bat" if os.name == "nt" else "flutter"
        subprocess.run([flutter, "gen-l10n"], check=True, cwd=ROOT)
    finally:
        try:
            LOCK.unlink()
        except FileNotFoundError:
            pass


if __name__ == "__main__":
    main()
