#!/usr/bin/env python3
"""Run the diagnostic callback probe against disposable PostgreSQL storage."""
from pathlib import Path
import subprocess
import sys
from isolated_pg import IsolatedPostgres

if __name__ == "__main__":
    command = ["escript", str(Path(__file__).with_suffix(".escript")), *sys.argv[1:]]
    if len(sys.argv) > 1 and sys.argv[1] == "load":
        with IsolatedPostgres() as database:
            result = subprocess.run(command, env=database.env, check=False)
    else:
        result = subprocess.run(command, check=False)
    raise SystemExit(result.returncode)
