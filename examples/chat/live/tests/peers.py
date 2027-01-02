"""Use independent WebSocket peers to check the Luma room and replay limit."""

import asyncio
from contextlib import AsyncExitStack, closing, contextmanager
import errno
import json
import os
from pathlib import Path
import selectors
import signal
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
import websockets


def available_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return str(sock.getsockname()[1])


async def exercise(uri):
    async with connect(uri) as first, connect(uri) as second:
        assert await first.recv() == "Fern    "
        assert await second.recv() == "Sky    "
        await first.send(["สวัสดี ", "🌙"])
        assert await second.recv() == await first.recv() == "Fern    สวัสดี 🌙"
        for i in range(105):
            await second.send(str(i))
            assert await first.recv() == await second.recv() == f"Sky    {i}"
        async with connect(uri) as third:
            assert await third.recv() == "Plum    "
            replay = [await third.recv() for _ in range(100)]
            assert replay == [f"Sky    {i}" for i in range(5, 105)]
            await third.send("line\nbreak")
            await asyncio.wait_for(third.wait_closed(), timeout=3)
        await first.send("still here")
        assert await second.recv() == await first.recv() == "Fern    still here"
        # Boundary body sizes, empty/binary frames, and ninth-peer rejection.
        max_body = "x" * 2048
        await first.send(max_body)
        assert await second.recv() == await first.recv() == f"Fern    {max_body}"
        for bad_payload in ("x" * 2049, "", b"binary"):
            async with connect(uri) as bad:
                await bad.recv()
                for _ in range(100):
                    await bad.recv()
                await bad.send(bad_payload)
                await asyncio.wait_for(bad.wait_closed(), timeout=3)
        async with AsyncExitStack() as stack:
            for _ in range(6):
                extra = await stack.enter_async_context(connect(uri))
                await extra.recv()
                for _ in range(100):
                    await extra.recv()
            async with connect(uri) as ninth:
                await asyncio.wait_for(ninth.wait_closed(), timeout=3)
        await first.send("after limits")
        assert await second.recv() == await first.recv() == "Fern    after limits"


def _read_line_with_timeout(stream, timeout):
    fd = stream.fileno()
    deadline = time.monotonic() + timeout
    buf = bytearray()
    with selectors.DefaultSelector() as sel:
        sel.register(fd, selectors.EVENT_READ)
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not sel.select(remaining):
                raise TimeoutError(f"server did not print startup line within {timeout}s")
            chunk = os.read(fd, 4096)
            if not chunk:
                break
            buf.extend(chunk)
            if b"\n" in buf:
                break
    return buf.decode("utf-8", errors="replace").splitlines()[0] if buf else ""


@contextmanager
def server(exe, *options, startup_timeout=5):
    port = available_port()
    uri = f"ws://127.0.0.1:{port}/room"
    with subprocess.Popen([exe, "server", port, *options], stdout=subprocess.PIPE) as proc:
        try:
            line = _read_line_with_timeout(proc.stdout, startup_timeout).strip()
            assert line == f"Listening on {uri}", f"unexpected startup line: {line!r}"
            yield uri, proc.pid
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=3)


def connect(uri):
    return websockets.connect(uri, origin="http://luma.invalid", compression=None,
                              close_timeout=2)


def send(ticket, body):
    return json.dumps({"type": "send", "id": ticket, "text": body})


async def read(peer, kind):
    value = json.loads(await peer.recv())
    assert value["type"] == kind, value
    return value


async def hello(peer):
    return (await read(peer, "hello"))["seat"]


async def post(peer, ticket, body):
    await peer.send(send(ticket, body))
    event = await read(peer, "message")
    assert event["text"] == body and event["id"] == ticket
    assert await read(peer, "ack") == {"type": "ack", "id": ticket, "seq": event["seq"]}
    return event


SAMPLE = 'สวัสดี 🌙 \\ "O\'Neil"'


async def lose_receipt(uri):
    async with connect(uri) as writer, connect(uri) as observer:
        seat = await hello(writer)
        await hello(observer)
        frame = send("first", SAMPLE)
        await writer.send([frame[:9], frame[9:]])
        # The server has committed. Drop the socket before reading the ACK.
        event = await read(observer, "message")
        assert event == dict(type="message", id="first", text=SAMPLE, seat=seat, seq=1)
        writer.transport.abort()


async def recover(uri, db):
    async with connect(uri) as observer, connect(uri) as writer:
        for peer in (observer, writer):
            await hello(peer)
            replay = await read(peer, "message")
            assert replay == dict(type="message", id="first", text=SAMPLE, seat="Fern", seq=1)
        # A retry from a new seat returns the old sequence without broadcasting.
        await writer.send(send("first", SAMPLE))
        assert await read(writer, "ack") == dict(type="ack", id="first", seq=1)
        event = await post(writer, "second", "after restart")
        assert await read(observer, "message") == event
        assert event["seq"] > 1
        await writer.send(send("first", "different body"))
        await asyncio.wait_for(writer.wait_closed(), timeout=3)
        # The write transaction must fail without a broadcast or receipt.
        blocker = sqlite3.connect(db)
        try:
            blocker.execute("BEGIN EXCLUSIVE")
            await observer.send(send("locked", "retry me"))
            await asyncio.wait_for(observer.wait_closed(), timeout=3)
            try:
                unexpected = await observer.recv()
            except websockets.exceptions.ConnectionClosed:
                pass
            else:
                raise AssertionError(unexpected)
        finally:
            blocker.close()

    async with connect(uri) as writer:
        await hello(writer)
        assert (await read(writer, "message"))["id"] == "first"
        assert (await read(writer, "message"))["id"] == "second"
        await post(writer, "locked", "retry me")
        for i in range(104):
            await post(writer, f"m{i}", f"hello {i}")
        await writer.send('{"type":"send","id":"bad","id":"again","text":"reject"}')
        await asyncio.wait_for(writer.wait_closed(), timeout=3)


async def retained(uri):
    async with connect(uri) as peer:
        await hello(peer)
        replay = [await read(peer, "message") for _ in range(100)]
        assert [e["id"] for e in replay] == [f"m{i}" for i in range(4, 104)]
        assert all(a["seq"] < b["seq"] for a, b in zip(replay, replay[1:]))
        # A replay limit must not make old IDs reusable.
        await peer.send(send("first", SAMPLE))
        assert await read(peer, "ack") == dict(type="ack", id="first", seq=1)


async def page(peer, kind, start, end, marker):
    await peer.send(json.dumps({"type": kind}))
    assert await read(peer, kind) == {"type": kind}
    rows = [await read(peer, "message") for _ in range(start, end)]
    assert [row["id"] for row in rows] == [f"item-{i}" for i in range(start, end)]
    assert await read(peer, marker) == {"type": marker}


async def paginate(uri, restored):
    async with connect(uri) as writer:
        await hello(writer)
        if not restored:
            for i in range(260):
                await post(writer, f"item-{i}", SAMPLE)
                # This retry creates a gap in SQLite's sequence numbers.
                if i == 70:
                    await writer.send(send(f"item-{i}", SAMPLE))
                    await read(writer, "ack")
        async with connect(uri) as reader:
            await hello(reader)
            end = 261 if restored else 260
            recent = [await read(reader, "message") for _ in range(100)]
            assert [row["id"] for row in recent] == [f"item-{i}" for i in range(end - 100, end)]
            await page(reader, "older", end - 200, end - 100, "done")
            if not restored:
                appended = await post(writer, "item-260", SAMPLE)
                assert await read(reader, "message") == appended
            # The 250-row cap evicted item-10 during the first read.
            await page(reader, "older", 11, end - 200, "oldest")
            await reader.send('{"type":"older"}')
            assert await read(reader, "oldest") == {"type": "oldest"}
            await page(reader, "latest", 161, 261, "done")


async def revisions(uri, restored):
    edit = json.dumps({"type": "edit", "id": "first", "text": SAMPLE})
    delete = json.dumps({"type": "delete", "id": "second"})
    if not restored:
        async with connect(uri) as author, connect(uri) as reader:
            assert await hello(author) == "Fern"
            await hello(reader)
            for ticket in ("first", "second"):
                original = await post(author, ticket, "unchanged")
                assert await read(reader, "message") == original
            # A duplicate receipt or copied ID does not grant edit rights.
            await reader.send(send("first", "unchanged"))
            await read(reader, "ack")
            for request in (edit, delete):
                await reader.send(request)
                await read(reader, "denied")
            await author.send(edit)
            changed = await read(author, "edited")
            assert changed == await read(reader, "edited")
            assert changed == dict(type="edited", id="first", seq=1, text=SAMPLE, seat="Fern")
            await author.send(delete)
            removed = await read(author, "deleted")
            assert removed == await read(reader, "deleted")
            assert removed == dict(type="deleted", id="second", seq=2, text="[deleted]",
                                   deleted=True, seat="Fern")
            await author.send(delete)
            await read(author, "denied")
    async with connect(uri) as rejoined:
        assert await hello(rejoined) == "Fern"
        assert (await read(rejoined, "message"))["text"] == SAMPLE
        assert (await read(rejoined, "message"))["deleted"]
        await rejoined.send(edit)
        await read(rejoined, "denied")
        await rejoined.send(send("second", "unchanged"))
        await asyncio.wait_for(rejoined.wait_closed(), timeout=3)


async def failed_edit(uri, db):
    async with connect(uri) as writer, connect(uri) as reader:
        await hello(writer)
        await hello(reader)
        old = await post(writer, "before", "preserved")
        assert await read(reader, "message") == old
        with closing(sqlite3.connect(db)) as conn:
            conn.execute("CREATE TRIGGER fail BEFORE UPDATE ON chat_messages "
                         "BEGIN SELECT RAISE(ABORT, 'forced update failure'); END")
        await writer.send('{"type":"edit","id":"before","text":"rejected"}')
        await asyncio.wait_for(writer.wait_closed(), timeout=3)
        await reader.send('{"type":"latest"}')
        await read(reader, "latest")
        assert await read(reader, "message") == old
        await read(reader, "oldest")
        await post(reader, "after", "still running")
        with closing(sqlite3.connect(db)) as conn:
            assert conn.execute("SELECT body FROM chat_messages WHERE id='before'").fetchone() == ("preserved",)
            conn.execute("DROP TRIGGER fail")
    # Deleting the row externally must make an edit fail without broadcasting.
    async with connect(uri) as author, connect(uri) as observer:
        await hello(author)
        await hello(observer)
        for _ in range(2):
            await read(author, "message")
            await read(observer, "message")
        gone = await post(author, "gone", "ephemeral")
        assert await read(observer, "message") == gone
        with closing(sqlite3.connect(db)) as conn:
            conn.execute("DELETE FROM chat_messages WHERE id='gone'")
            conn.commit()
        await author.send('{"type":"edit","id":"gone","text":"ghost"}')
        await asyncio.wait_for(author.wait_closed(), timeout=3)
        after = await post(observer, "after-gone", "no ghost edit")
        assert after["id"] == "after-gone"


async def saved_limits(uri):
    async with connect(uri) as observer:
        await hello(observer)
        # 2,048-byte body is accepted.
        max_body = "a" * 2048
        accepted = await post(observer, "max-body", max_body)
        assert accepted["text"] == max_body
        # Bad frames close only the offending peer.
        bad_frames = [
            send("too-long", "a" * 2049),
            send("escaped-overflow", '"' * 2048),
            '{"type":"unknown","id":"u1","text":"hi"}',
            "",
            b"binary",
        ]
        for payload in bad_frames:
            async with connect(uri) as bad:
                await hello(bad)
                await read(bad, "message")
                await bad.send(payload)
                await asyncio.wait_for(bad.wait_closed(), timeout=3)
        # Eight clients fill the room; the ninth gets {"type":"full"} and closes.
        async with AsyncExitStack() as stack:
            peers = []
            for _ in range(7):
                p = await stack.enter_async_context(connect(uri))
                await hello(p)
                await read(p, "message")
                peers.append(p)
            async with connect(uri) as ninth:
                assert await read(ninth, "full") == {"type": "full"}
                await asyncio.wait_for(ninth.wait_closed(), timeout=3)
        # Once seats free up, a new client joins normally.
        async with connect(uri) as newcomer:
            await hello(newcomer)
            await read(newcomer, "message")
            live = await post(newcomer, "after-full", "welcome")
            assert await read(observer, "message") == live


@contextmanager
def stalled_open(db):
    # Linux asks us to release the lease (SIGIO) when SQLite actually
    # tries to open this file. Keep it held while probing the main loop.
    import fcntl
    loop = asyncio.get_running_loop()
    opening = asyncio.Event()
    loop.add_signal_handler(signal.SIGIO, opening.set)
    try:
        with db.open("r+b") as file:
            try:
                fcntl.fcntl(file, fcntl.F_SETLEASE, fcntl.F_WRLCK)
            except OSError as error:
                if error.errno not in (errno.EINVAL, errno.EPERM, errno.EOPNOTSUPP, errno.ENOSYS):
                    raise
                print("SKIP file lease unavailable", error)
                yield None
                return
            try:
                yield opening
            finally:
                fcntl.fcntl(file, fcntl.F_SETLEASE, fcntl.F_UNLCK)
    finally:
        loop.remove_signal_handler(signal.SIGIO)


async def stalled_writer(uri, db):
    async with AsyncExitStack() as peers:
        writer = await peers.enter_async_context(connect(uri))
        reader = await peers.enter_async_context(connect(uri))
        seat = await hello(writer)
        await hello(reader)
        old = await post(writer, "old", SAMPLE)
        assert await read(reader, "message") == old
        with stalled_open(db) as opening:
            if opening is None:
                return
            await writer.send(send("pending", "original"))
            await asyncio.wait_for(opening.wait(), timeout=2)
            # Duplicate sends for an already-queued ID/body must not fill the queue.
            for _ in range(10):
                await writer.send(send("pending", "original"))
            edit = '{"type":"edit","id":"pending","text":"revised"}'
            await writer.send(edit)
            await writer.send('{"type":"delete","id":"pending"}')
            await writer.send(edit)
            await reader.send('{"type":"latest"}')
            await read(reader, "latest")
            assert await read(reader, "message") == old
            await read(reader, "oldest")
            # The ninth queued write closes only this connection. Its
            # unstarted jobs must be discarded when SQLite resumes.
            async with connect(uri) as busy:
                await hello(busy)
                assert await read(busy, "message") == old
                for i in range(8):
                    await busy.send(send(f"busy-{i}", "queued"))
                await busy.send('{"type":"older"}')
                await read(busy, "oldest")
                await busy.send(send("busy-overflow", "rejected"))
                await asyncio.wait_for(busy.wait_closed(), timeout=2)
        first = await read(writer, "message")
        assert first == await read(reader, "message")
        assert first["id"] == "pending" and first["text"] == "original"
        assert (await read(writer, "ack"))["seq"] == first["seq"]
        for kind, text in (("edited", "revised"), ("deleted", "[deleted]")):
            event = await read(writer, kind)
            assert event == await read(reader, kind)
            assert event["seq"] == first["seq"] and event["text"] == text
        await read(writer, "denied")
        # If the writer leaves during a commit, the next occupant of
        # that seat sees the result but cannot modify it.
        with stalled_open(db) as opening:
            await writer.send(send("late", SAMPLE))
            await asyncio.wait_for(opening.wait(), timeout=2)
            await writer.close()
            replacement = await peers.enter_async_context(connect(uri))
            assert await hello(replacement) == seat
            assert await read(replacement, "message") == old
            assert (await read(replacement, "message"))["deleted"]
            await replacement.send('{"type":"delete","id":"late"}')
            # A separate request ensures the edit has reached the server.
            await replacement.send('{"type":"older"}')
            await read(replacement, "oldest")
        late = await read(reader, "message")
        assert late == await read(replacement, "message")
        assert late["id"] == "late" and late["seat"] == seat
        await read(replacement, "denied")
        live = await post(reader, "live", "recovered")
        assert await read(replacement, "message") == live
        # Fill the 64-job global queue via disconnected peers so reader (with 0 pending
        # writes of its own) hits the room-wide 64-write cap and is closed.
        with stalled_open(db) as opening:
            await replacement.send(send("cap-head", "head"))
            await asyncio.wait_for(opening.wait(), timeout=2)
            for batch in range(8):
                count = 8 if batch < 7 else 7
                async with connect(uri) as filler:
                    await hello(filler)
                    for _ in range(4):
                        await read(filler, "message")
                    for j in range(count):
                        await filler.send(send(f"fill-{batch}-{j}", "queued"))
                    await filler.send('{"type":"older"}')
                    await read(filler, "oldest")
            await reader.send(send("cap-overflow", "rejected"))
            await asyncio.wait_for(reader.wait_closed(), timeout=2)
        head = await read(replacement, "message")
        assert head["id"] == "cap-head"
        assert (await read(replacement, "ack"))["seq"] == head["seq"]
        with closing(sqlite3.connect(db)) as conn:
            assert conn.execute("SELECT id FROM chat_messages ORDER BY seq").fetchall() == [
                ("old",), ("pending",), ("late",), ("live",), ("cap-head",)]
        print("PASS stalled SQLite, ordered edits, queue overflow, 64-job cap and seat reuse")


async def slow_reader(uri):
    async with connect(uri) as observer, connect(uri) as slow:
        await hello(observer)
        await hello(slow)
        for _ in range(100):
            await read(observer, "message")
        # Request pages faster than the receiver drains its socket.
        for _ in range(20):
            try:
                await slow.send('{"type":"latest"}')
            except websockets.exceptions.ConnectionClosed:
                break
        await post(observer, "still-live", "healthy")
        try:
            while True:
                await asyncio.wait_for(slow.recv(), timeout=4)
        except websockets.exceptions.ConnectionClosed:
            pass


def memory(pid):
    status = Path(f"/proc/{pid}/status").read_text()
    return int(status.split("VmRSS:")[1].split()[0])


async def check_memory(uri, pid):
    # Warm the queue and the database before measuring retained allocations.
    async with connect(uri) as writer:
        await hello(writer)
        body = "a" * 512
        for i in range(200):
            await post(writer, f"warm-{i}", body)
        samples = [memory(pid)]
        for i in range(3000):
            await post(writer, f"rss-{i}", body)
            if (i + 1) % 500 == 0:
                samples.append(memory(pid))
        print("Linux RSS in KiB after warmup and every 500 messages", samples)
        assert max(samples) - min(samples) < 4096, samples
        assert max(samples[3:]) - min(samples[3:]) < 512, samples


def check_bad_db(exe, db):
    with closing(sqlite3.connect(db)) as conn:
        conn.execute(
            "CREATE TABLE chat_messages(seq INTEGER PRIMARY KEY AUTOINCREMENT, "
            "id TEXT NOT NULL UNIQUE, seat TEXT NOT NULL, body TEXT NOT NULL)"
        )
        conn.execute("INSERT INTO chat_messages(id, seat, body) VALUES('has space', 'Fern', 'x')")
        conn.commit()
    res = subprocess.run([exe, "server", available_port(), "--db", db],
                         capture_output=True, text=True, timeout=5)
    assert res.returncode == 1, res
    combined = res.stdout + res.stderr
    assert db.name in combined and "seq 1" in combined, combined


async def gap_retry(uri, db):
    """Simulate a post-commit read failure followed by another post and a retry (#382)."""
    async with connect(uri) as first, connect(uri) as second:
        await hello(first)
        await hello(second)
        # Force a failed save so the room records a potential sequence gap and closes first.
        blocker = sqlite3.connect(db)
        try:
            blocker.execute("BEGIN EXCLUSIVE")
            await first.send(send("first", "from A"))
            await asyncio.wait_for(first.wait_closed(), timeout=3)
        finally:
            blocker.close()
        # Simulate that the row had committed at seq=1 before the post-commit read failed.
        with closing(sqlite3.connect(db)) as conn:
            conn.execute(
                "INSERT INTO chat_messages(seq, id, seat, body) VALUES(1, 'first', 'Fern', 'from A')"
            )
            conn.commit()
        # Another client posts in between, getting seq=2.
        second_ev = await post(second, "second", "from B")
        assert second_ev["seq"] == 2
        # Retrying the first ID must publish seq=1 to both clients and ack the sender.
        async with connect(uri) as retry_peer:
            await hello(retry_peer)
            assert (await read(retry_peer, "message"))["id"] == "second"
            await retry_peer.send(send("first", "from A"))
            published = await read(retry_peer, "message")
            assert published["seq"] == 1 and published["id"] == "first" and published["text"] == "from A"
            assert await read(second, "message") == published
            assert await read(retry_peer, "ack") == {"type": "ack", "id": "first", "seq": 1}
            # A subsequent retry of the now-published message gives only an ack.
            await retry_peer.send(send("first", "from A"))
            assert await read(retry_peer, "ack") == {"type": "ack", "id": "first", "seq": 1}
            third = await post(second, "third", "after retry")
            assert await read(retry_peer, "message") == third
            # Latest page contains all three messages including seq=1.
            await second.send('{"type":"latest"}')
            await read(second, "latest")
            ids = [(await read(second, "message"))["id"] for _ in range(3)]
            assert set(ids) == {"first", "second", "third"}, ids
            await read(second, "oldest")


def run(exe):
    with server(exe) as (uri, _):
        asyncio.run(asyncio.wait_for(exercise(uri), timeout=15))
    print("PASS cross-process room, bounded replay and malformed message")
    subprocess.run([exe, "test", available_port()], timeout=15, check=True)
    with tempfile.TemporaryDirectory() as tmp:
        db = Path(tmp) / "room history.db"
        with server(exe, "--db", db) as (uri, _):
            asyncio.run(asyncio.wait_for(lose_receipt(uri), timeout=10))
        with server(exe, "--db", db) as (uri, _):
            asyncio.run(asyncio.wait_for(recover(uri, db), timeout=20))
        with server(exe, "--db", db) as (uri, _):
            asyncio.run(asyncio.wait_for(retained(uri), timeout=10))
        conn = sqlite3.connect(db)
        assert conn.execute("PRAGMA integrity_check").fetchone() == ("ok",)
        assert conn.execute("SELECT count(*) FROM chat_messages").fetchone() == (107,)
        conn.close()
        print("PASS reconnect, lost receipt, conflict, lock, restart and ordered replay")
        failed = Path(tmp) / "failed.db"
        with server(exe, "--db", failed) as (uri, _):
            asyncio.run(asyncio.wait_for(failed_edit(uri, failed), timeout=10))
        print("PASS rejected SQLite update and deleted-row edit preserve history and other clients")
        limits_db = Path(tmp) / "limits.db"
        with server(exe, "--db", limits_db) as (uri, _):
            asyncio.run(asyncio.wait_for(saved_limits(uri), timeout=15))
        print("PASS saved-room limits, bad frames and ninth-client full notice")
        check_bad_db(exe, Path(tmp) / "corrupt.db")
        print("PASS startup error reports database path and bad row sequence")
        gap_db = Path(tmp) / "gap.db"
        with server(exe, "--db", gap_db) as (uri, _):
            asyncio.run(asyncio.wait_for(gap_retry(uri, gap_db), timeout=10))
        print("PASS post-commit gap retry broadcasts missing row once and acks repeat")
        if sys.platform == "linux":
            stalled = Path(tmp) / "stalled.db"
            with server(exe, "--db", stalled) as (uri, _):
                asyncio.run(asyncio.wait_for(stalled_writer(uri, stalled), timeout=12))
        bad_port = subprocess.run([exe, "client", "abc"], timeout=3, capture_output=True, text=True)
        assert bad_port.returncode == 2 and "chat-live" in (bad_port.stdout + bad_port.stderr), bad_port
        limited = Path(tmp) / "limited.db"
        for value in ("0", "99", "10001", "oops"):
            invalid = subprocess.run([exe, "server", available_port(), "--db", limited, "--keep", value],
                                     timeout=3, capture_output=True, text=True)
            assert invalid.returncode == 2 and not limited.exists(), invalid
            assert "100 to 10000" in (invalid.stdout + invalid.stderr), invalid
        for restored in (False, True):
            with server(exe, "--db", limited, "--keep", "250") as (uri, _):
                asyncio.run(asyncio.wait_for(paginate(uri, restored), timeout=30))
        conn = sqlite3.connect(limited)
        stored = conn.execute("SELECT id FROM chat_messages ORDER BY seq").fetchall()
        conn.close()
        assert stored == [(f"item-{i}",) for i in range(11, 261)]
        print("PASS bounded storage and cursor stability across appends and restarts")
        with server(exe, "--db", limited, "--keep", "250") as (uri, _):
            asyncio.run(asyncio.wait_for(slow_reader(uri), timeout=10))
        print("PASS overloaded connection closes while another client sends")
        for restored in (False, True):
            with server(exe, "--db", Path(tmp) / "edits.db") as (uri, _):
                asyncio.run(asyncio.wait_for(revisions(uri, restored), timeout=10))
        print("PASS edit, delete, copied IDs, reused seats and tombstones after restart")
        gtk_db = Path(tmp) / "windows.db"
        subprocess.run([exe, "test", available_port(), "--db", gtk_db], timeout=25, check=True)
        existing = subprocess.run([exe, "test", available_port(), "--db", gtk_db],
                                  capture_output=True, timeout=5)
        assert existing.returncode == 2
        conn = sqlite3.connect(gtk_db)
        assert conn.execute("SELECT count(*) FROM chat_messages").fetchone() == (109,)
        conn.close()
        if sys.platform == "linux":
            with server(exe, "--db", Path(tmp) / "memory.db") as (uri, pid):
                asyncio.run(asyncio.wait_for(check_memory(uri, pid), timeout=120))


if __name__ == "__main__":
    run(Path(sys.argv[1]).resolve())
