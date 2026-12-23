"""Lanza cada archivo de pruebas en su propio proceso, a la vez:  python run_tests.py"""
import os
import subprocess
import sys
from pathlib import Path

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
root = Path(__file__).parent
runs = [(f.name, subprocess.Popen([sys.executable, "-m", "pytest", "-q", "--tb=short", "--timeout-method=thread", "-p", "no:cacheprovider", str(f)],
                                  cwd=root, env={**os.environ, "PYTHONUTF8": "1"}, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8",
                                  errors="replace"))
        for f in sorted(root.glob("tests/test_*.py"))]
failed = False
for name, p in runs:
    out = p.communicate()[0]
    failed |= p.returncode != 0
    print(f"{name}: {out.strip().splitlines()[-1]}" if p.returncode == 0 else f"=== {name}\n{out}")
sys.exit(failed)
