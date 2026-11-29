"""Disposable PostgreSQL service for TCP/gameplay fixtures; never uses user data."""
import os
from pathlib import Path
import shlex
import shutil
import socket
import subprocess
import tempfile


class IsolatedPostgres:
    def __init__(self):
        configured = os.environ.get("PG_TEST_BINDIR")
        if configured:
            self.bin = Path(configured)
        elif shutil.which("pg_config"):
            self.bin = Path(subprocess.check_output(["pg_config", "--bindir"], text=True).strip())
        else:
            self.bin = Path("/usr/local/opt/postgresql@18/bin")
        self.root = Path(tempfile.mkdtemp(prefix="yonder-fixture-pg-"))
        self.running = False

    def __enter__(self):
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            self.port = listener.getsockname()[1]
        self.env = {**os.environ, "PGHOST": "127.0.0.1", "PGPORT": str(self.port),
                    "PGUSER": "yonder_test", "PGDATABASE": "postgres", "PGPASSWORD": ""}
        with (self.root / "initdb.log").open("w") as log:
            subprocess.run([str(self.bin / "initdb"), "-D", str(self.root / "data"),
                            "-A", "trust", "-U", "yonder_test", "--locale=C", "--encoding=UTF8"],
                           stdout=log, stderr=subprocess.STDOUT, check=True)
        # Fixtures use loopback TCP exclusively. A nested diagnostic checkout
        # can exceed the platform's 107-byte Unix-domain socket path limit.
        options = shlex.join(["-h", "127.0.0.1", "-p", str(self.port), "-k", "",
                              "-c", "shared_buffers=64MB", "-c", "max_connections=32"])
        with (self.root / "control.log").open("w") as log:
            subprocess.run([str(self.bin / "pg_ctl"), "-D", str(self.root / "data"),
                            "-l", str(self.root / "postgres.log"), "-o", options, "-w", "start"],
                           stdout=log, stderr=subprocess.STDOUT, check=True)
        self.running = True
        return self

    def __exit__(self, *_):
        if self.running:
            with (self.root / "control.log").open("a") as log:
                subprocess.run([str(self.bin / "pg_ctl"), "-D", str(self.root / "data"),
                                "-m", "fast", "-w", "stop"], stdout=log, stderr=subprocess.STDOUT, check=True)
            self.running = False
