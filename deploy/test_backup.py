import pathlib
import sqlite3
import subprocess
import sys
import tempfile

script = pathlib.Path(__file__).with_name("backup.py")
with tempfile.TemporaryDirectory() as root:
    root = pathlib.Path(root)
    data = root / "data"
    data.mkdir()
    (data / "media").mkdir()
    mid = "a" * 32
    (data / "media" / mid).write_bytes(b"photo")
    conn = sqlite3.connect(data / "morrow.sqlite")
    conn.execute("PRAGMA journal_mode=WAL")
    conn.executescript("CREATE TABLE media(id TEXT); CREATE TABLE messages(body TEXT); CREATE TABLE cities(name TEXT); CREATE TABLE presence(city TEXT); CREATE TABLE push_devices(token TEXT);")
    conn.execute("INSERT INTO media VALUES(?)", (mid,))
    conn.execute("INSERT INTO messages VALUES('hello')")
    conn.execute("INSERT INTO cities VALUES('Hangzhou')")
    conn.execute("INSERT INTO presence VALUES('private')")
    conn.execute("INSERT INTO push_devices VALUES('token')")
    conn.commit()
    def run(*args, success=True):
        p = subprocess.run([sys.executable, str(script), *map(str,args)], capture_output=True, text=True)
        assert (p.returncode == 0) == success, p.stdout + p.stderr
    snap, restored = root / "snapshot", root / "restored"
    run("backup", data, snap)
    run("verify", snap)
    run("restore", snap, restored)
    with sqlite3.connect(restored / "morrow.sqlite") as check:
        assert check.execute("SELECT body FROM messages").fetchone() == ("hello",)
        assert check.execute("SELECT name FROM cities").fetchone() == ("Hangzhou",)
        assert check.execute("SELECT COUNT(*) FROM presence").fetchone() == (0,)
        assert check.execute("SELECT COUNT(*) FROM push_devices").fetchone() == (0,)
    assert conn.execute("SELECT COUNT(*) FROM presence").fetchone() == (1,)
    assert (restored / "media" / mid).read_bytes() == b"photo"
    run("restore", snap, data, success=False)
    (snap / "media" / mid).write_bytes(b"corrupt")
    run("verify", snap, success=False)
    run("restore", snap, root / "bad", success=False)
    assert not (root / "bad").exists()
    conn.close()
print("BACKUP_RESTORE_TEST_OK")
