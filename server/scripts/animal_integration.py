#!/usr/bin/env python3
"""Run animal persistence tests on a disposable PostgreSQL cluster."""
import subprocess
from pathlib import Path
from isolated_pg import IsolatedPostgres

if __name__ == "__main__":
    with IsolatedPostgres() as pg:
        print(f"Isolated PostgreSQL artifacts: {pg.root}", flush=True)
        subprocess.run(["escript", str(Path(__file__).with_suffix(".escript")), str(pg.port)], check=True)
