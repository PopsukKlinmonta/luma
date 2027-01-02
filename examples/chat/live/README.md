# Chat over a local WebSocket

Open two GTK windows and send messages through a Luma server. There
is one room with eight seats. Each window starts with the last 100 messages.
Choose a temporary room or save messages in SQLite.

Use this example with trusted local peers. Anyone on the machine can
join, read the room and send messages. Seat names are temporary and
can be reused. The server listens on loopback, checks the path and
origin and uses plain WebSocket traffic. There is no authentication,
encryption or Discord connection.

## Build

Use Linux x86-64 and the full Luma compiler, version 0.10.11 or later.
On Ubuntu, install the native dependencies with

```sh
sudo apt install git build-essential libgtk-3-dev libsoup-3.0-dev glib-networking libsqlite3-dev
```

From `examples/chat/live`, restore the three packages pinned in
[luma.lock](luma.lock) and build the server and client together.

```sh
luma install --locked
luma build --release
```

For a Linux menu launcher, see the [installation instructions](../README.md#install-the-desktop-launchers-on-linux).
The installed binary is named `luma-chat-live`.

## Save messages across restarts

Start one server. Choose a database file in a private directory you
control. Give each server its own file.

```sh
./build/release/chat-live server 9141 --db room.db
```

Run this command in two other terminals on the same desktop.

```sh
./build/release/chat-live client 9141
```

Type a message and press Enter or Alt+S. Both windows display the
server's copy. **Saved** means the server committed the message to
SQLite. It says nothing about whether someone else read it.

Stop the server with Ctrl+C, then start it again with the same database.
The windows reconnect and reload the latest 100 messages. The server
loads up to 1,000 messages from SQLite before it starts listening.
A slow disk can delay startup. Once the server is running, clients
can join and read cached history even while a write is waiting on disk.
The GTK client never opens the database.

If startup reports an invalid row or cannot open the database, the error
names the file and row sequence. Back up the file before repairing or
inspecting it with `sqlite3`:

```sh
cp room.db room.db.bak
sqlite3 room.db "SELECT seq, id, seat, length(body) FROM chat_messages WHERE seq = 1;"
```

When all eight seats are taken in a saved room, a ninth window displays
**Room is full** and retries until a seat becomes free.

## Search the current page

Press **Alt+F** to find text in the messages currently displayed.
Search ignores case and stays on your machine. Press Enter or Alt+N
for the next match and Alt+P to go back. Escape clears the query and
returns to the composer. Alt+M focuses the composer without clearing
the query. After switching pages or receiving a new message, press
Enter to search the updated text. Search never reads older rows from
SQLite. Use **Older** to bring another page into view first.

## Read older messages and correct a post

In a saved room, use **Older** (Alt+O) to go back another 100 messages.
New posts increase the unread count beside **Latest** (Alt+L) without
moving the page. Return to Latest to clear the count and follow the room.
The server tracks each window's position across new posts. Messages
outside the 1,000-message cache are unavailable through the window.

To correct your last saved post, type the replacement in the composer
and click **Replace last**. Pressing Enter sends a new message instead.
Click **Delete last**, then **Confirm delete** to replace its contents
with a deletion marker. Both changes appear in place in other windows.
Only the connection that created a post can change it, and only while
the post remains in the cache. Reconnecting loses edit rights, even if
you get the same seat. A retry can recover a receipt without restoring
those rights. Check the transcript after an interrupted edit or deletion.

## Limit stored history

By default, the database keeps all rows and their IDs. To opt into
automatic removal of older rows, choose a limit from 100 to 10,000.
For example, to keep 500 messages in a new database, run

```sh
./build/release/chat-live server 9141 --db recent.db --keep 500
```

**Back up existing data first.** The first successful new post trims
the database to the requested count. Subsequent inserts and removals
commit together. Use the flag on each restart. The limit counts rows,
including deletion markers. SQLite can reuse free pages without shrinking
the database file. An evicted ID can be used again, so a very late retry
can create a new post after eviction.

## Run a temporary room

Omit `--db` to keep the original plain-text protocol. The server forgets
all messages on restart. Clients clear a draft as soon as the socket
accepts it, so an interrupted send can lose a message.

```sh
./build/release/chat-live server 9141
```

In either mode, a draft typed while offline stays in the entry. Wait
for a seat name and press Enter to send it. Closing a window discards
its draft and any unconfirmed send. In a temporary plain-text room, the
server also has eight seats and closes a ninth connection without a
reason frame.

## How a saved message travels

1. [The server](src/room.lm) sends a JSON greeting with the seat name,
   then replays messages in increasing sequence order.
2. [The GTK client](src/main.lm) assigns an ID and keeps a single
   unconfirmed frame. You can edit your next draft while it waits.
3. [The writer](src/writer.lm) runs one SQLite operation at a time
   on a GLib worker thread. [The store](src/store.lm) uses bound
   parameters and a unique ID. After a successful commit, the main
   loop updates the cache, broadcasts the message and acknowledges
   the sender.
4. A missed acknowledgment triggers a retry with the same ID. The server
   returns the original sequence number without a second broadcast.
   A conflicting body for an existing ID closes that connection.
   The client checks the ID before clearing an unchanged draft.

For example, a client sends the following frame.

```json
{"type":"send","id":"example-1","text":"สวัสดี 🌙"}
```

The sender sees two frames for a new message in an empty database.

```json
{"type":"message","seq":1,"id":"example-1","seat":"Fern","text":"สวัสดี 🌙"}
{"type":"ack","id":"example-1","seq":1}
```

[The protocol](src/messages.lm) accepts IDs of 1–64 ASCII letters,
digits, hyphens or underscores. The client limits drafts to 512 characters.
The server accepts up to 2,048 UTF-8 bytes of single-line text. Both the
input frame and the encoded broadcast must fit in 4,096 bytes. Malformed
frames and database errors close the connection without acknowledging
a write. While offline, the client retries connecting every 1.5 seconds
and resends any unconfirmed message once after rejoining.

The room accepts up to eight pending writes per connection and 64 in
total, including the operation in progress. A write beyond either limit
closes the sending connection. The server skips that connection's
queued requests, but a write already in progress can still commit.
A blocked operation delays all later writes until the disk responds.
During that time pages show only previously committed messages.
Wait for **Saved** before stopping the server. Ctrl+C does not drain
the write queue.

Each peer has an [outgoing queue](src/outgoing.lm) of up to 256 frames.
The server drains at most eight at once when the output stream is
writable. It closes the connection on overflow or after 100 consecutive
blocked checks, about two seconds. The limit covers application frames.
The socket and libsoup maintain their own buffers.

### Saved room protocol

Send `{"type":"older"}` or `{"type":"latest"}` to fetch a page. The
server echoes the page type, sends up to 100 ordered message frames
and ends with `done` or `oldest`. An empty older page produces only
`oldest` and leaves the current view intact.

To update a cached message from its original connection, send
`{"type":"edit","id":"example-1","text":"Good evening"}` or
`{"type":"delete","id":"example-1"}`. The server broadcasts `edited`
or `deleted` with the original sequence and ID. A deletion keeps a
tombstone so the ID cannot be replayed during retention. The original
body is removed from the row. A different connection, missing message
or second deletion gets a private `denied` response.

## Run the tests

Install `python3-websockets xvfb xauth` on Ubuntu, then run

```sh
xvfb-run -a python3 tests/peers.py build/release/chat-live
```

The tests use temporary databases and ports. They cover both protocols,
two GTK windows, keyboard search, Thai and Japanese text, emoji,
a dropped receipt, a locked database, a rejected edit, restarts,
ordered replay, retention, unread counts, deletion, reused seats and
a slow reader.

On Linux, a file lease stalls SQLite while other clients join, fetch
history and fill a sender's queue. The test verifies commit order and
edit rights after the original sender leaves. It reports a skip if
the filesystem does not support leases. A separate test samples server
memory every 500 messages after warmup. The 3,000-message run fails if
the samples span 4 MiB or more.
