"""Archive exactly the source bytes hashed for a disposable capacity run."""
import hashlib
from pathlib import Path
import zipfile


def source_snapshot(root, destination):
    root = Path(root).resolve()
    files = set()
    for directory, suffixes in (("server/src", {".erl", ".hrl", ".src"}),
                                ("server/test", {".erl", ".hrl"}),
                                ("server/scripts", {".py", ".erl", ".escript", ".sh"}),
                                ("server/priv/sql", {".sql"}), ("protocol", {".md"})):
        files.update(p for p in (root / directory).glob("*") if p.is_file() and p.suffix in suffixes)
    files.update(p for p in (root / "server/rebar.config", root / "server/rebar.lock") if p.is_file())
    hashes = {}
    with zipfile.ZipFile(destination, "x", compression=zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(files):
            # Read once: a later edit cannot make the manifest disagree with
            # the retained archive. Never follow a source symlink outside root.
            path.resolve().relative_to(root)
            name = str(path.relative_to(root))
            data = path.read_bytes()
            archive.writestr(name, data)
            hashes[name] = hashlib.sha256(data).hexdigest()
    return {"source_sha256": hashes,
            "source_archive_sha256": hashlib.sha256(Path(destination).read_bytes()).hexdigest()}
