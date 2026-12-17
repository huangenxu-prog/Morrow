#!/usr/bin/env python3
"""Create and verify a private SQLite + immutable media snapshot, never overwrite live data."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import tempfile

MEDIA_ID = re.compile(r"[0-9a-f]{32}")

def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()

def database(path):
    return sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)

def media_ids(db):
    with database(db) as conn:
        if conn.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
            raise ValueError("SQLite integrity check failed")
        ids = [row[0] for row in conn.execute("SELECT id FROM media ORDER BY id")]
    if any(not MEDIA_ID.fullmatch(x) for x in ids):
        raise ValueError("invalid stored media id")
    return ids

def regular(path):
    if not path.is_file() or path.is_symlink():
        raise ValueError(f"missing or nonregular file: {path.name}")
    return path

def make(source, target):
    source, target = source.resolve(), target.absolute()
    if target.exists() or target.is_relative_to(source):
        raise ValueError("target must be new and outside live data")
    if not target.parent.is_dir():
        raise ValueError("target parent must exist")
    stage = Path(tempfile.mkdtemp(prefix=".morrow-", dir=target.parent))
    try:
        db = stage / "morrow.sqlite"
        with database(regular(source / "morrow.sqlite")) as src, sqlite3.connect(db) as dest:
            src.backup(dest)
            # Volatile presence and push registrations are not historical data.
            for table in ("presence", "push_devices"):
                if dest.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", (table,)).fetchone():
                    dest.execute("DELETE FROM " + table)
            dest.commit()
            dest.execute("PRAGMA journal_mode=DELETE")
        os.chmod(db, 0o600)
        (stage / "media").mkdir(mode=0o700)
        hashes = {"morrow.sqlite": digest(db)}
        for item in media_ids(db):
            dst = stage / "media" / item
            shutil.copyfile(regular(source / "media" / item), dst)
            os.chmod(dst, 0o600)
            hashes["media/" + item] = digest(dst)
        (stage / "manifest.json").write_text(json.dumps({"format":1,"sha256":hashes}, sort_keys=True) + "\n")
        verify(stage)
        if target.exists():
            raise FileExistsError(target)
        stage.rename(target)
    finally:
        if stage.exists():
            shutil.rmtree(stage)
    print("BACKUP_OK", target)

def verify(source):
    source = source.resolve()
    manifest = json.loads(regular(source / "manifest.json").read_text())
    if manifest.get("format") != 1:
        raise ValueError("unsupported manifest")
    db = regular(source / "morrow.sqlite")
    expected = {"morrow.sqlite"} | {"media/" + x for x in media_ids(db)}
    hashes = manifest["sha256"]
    if set(hashes) != expected:
        raise ValueError("manifest/database mismatch")
    actual = {"media/" + p.name for p in (source / "media").iterdir()}
    if actual != expected - {"morrow.sqlite"}:
        raise ValueError("media directory mismatch")
    for name, checksum in hashes.items():
        if digest(regular(source / name)) != checksum:
            raise ValueError("checksum mismatch: " + name)
    print("VERIFY_OK", source)

def restore(source, target):
    source, target = source.resolve(), target.absolute()
    if target.exists() or target.is_relative_to(source):
        raise ValueError("restore requires a new directory outside snapshot")
    verify(source)
    stage = Path(tempfile.mkdtemp(prefix=".restore-", dir=target.parent))
    try:
        shutil.copyfile(source / "morrow.sqlite", stage / "morrow.sqlite")
        os.chmod(stage / "morrow.sqlite", 0o600)
        shutil.copytree(source / "media", stage / "media")
        os.chmod(stage / "media", 0o700)
        for p in (stage / "media").iterdir():
            os.chmod(p, 0o600)
        shutil.copyfile(source / "manifest.json", stage / "manifest.json")
        verify(stage)
        (stage / "manifest.json").unlink()
        if target.exists():
            raise FileExistsError(target)
        stage.rename(target)
    finally:
        if stage.exists():
            shutil.rmtree(stage)
    print("RESTORE_OK", target)

if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=("backup","verify","restore"))
    parser.add_argument("source", type=Path)
    parser.add_argument("target", type=Path, nargs="?")
    a = parser.parse_args()
    if a.action == "verify":
        verify(a.source)
    elif a.target is None:
        parser.error("target required")
    elif a.action == "backup":
        make(a.source, a.target)
    else:
        restore(a.source, a.target)
