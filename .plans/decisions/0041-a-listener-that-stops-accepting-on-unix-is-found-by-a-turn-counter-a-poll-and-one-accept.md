# 0041: A listener that stops accepting on Unix is found by a turn counter, a poll and one accept

Date: 2026-12-10
Status: accepted (user decision, 2026-12-10: issue #263, the owner's, picked up with
"We'll do 263"; the detection, the confirming accept and the window answered by form)
Plan: none; the issue is the design

## Context

- **libuv hides the failure on Unix.** libuv 1.52.1's `uv__server_io`
  (`src/unix/stream.c`) returns on an accept error without calling the connection
  callback, but for EMFILE and ENFILE, which it answers by accepting and closing what
  waits. The socket stays ready, so the loop turns as fast as it can. Windows reports
  the error (`src/win/tcp.c`). So `listener-failed` was reached on Windows alone, and
  decision 0040's supervisor case could not arise on Linux.
- **What the socket itself says, probed here** (Linux x86_64, Chez 10.4.1, libuv
  1.52.1): `poll(2)` on a healthy listener between turns answers nothing, before and
  after a connection libuv accepted; on one shut down for reading it answers POLLHUP at
  every probe, and `accept(2)` answers EINVAL. A listener nothing waits on answers
  EAGAIN to an accept.
- **Something must run during the spin.** An idle server runs no timer, and a dead
  listener's callback never fires. The two ways to gain control are a timer, which
  wakes an idle server, and a prepare handle, which runs only when the loop turns.
- **A callback into Scheme on every turn costs too much.** Measured by chez-libuv's
  session: about 230 to 250 ns and 400 to 450 B a call, as every chez-libuv callback
  costs, against a GET's 5,1xx B. Counted in the C shim and called on each 1024th turn,
  a skipped turn allocates nothing and the cost is 0.4 B a turn. Measured here before
  that: C calling a Scheme procedure 89 to 94 ns, a whole turn with one callback 713 to
  739 ns.
- **chez-libuv v0.11.0 had neither the descriptor nor the handle.** v0.12.0 adds
  `uv-fileno` and prepare handles, `uv-prepare-start!` taking an optional stride,
  briefed from this work.

## Decision

1. **A turn counter, not a polling timer** (the owner chose the turn counter, after
   asking what the callback costs). While it listens on Unix, the shell keeps one
   prepare handle, started with the limits' `listener-watch-turns` as its stride, and
   closed with the listener. An idle server takes no turn and is not woken.
2. **The window is a limit** (the owner: "1024, a limit"): `listener-watch-turns`,
   `CHEZ_HTTP_LISTENER_WATCH_TURNS`, 1024 by default, 1 to 4294967295, a C unsigned.
   `make-limits` takes it as its twentieth field.
3. **The verdicts are pure,** `(http-server listener-watch)`. A window in which a
   connection arrived asks for nothing. After one in which none did, the shell polls
   the descriptor: ready once is `suspect`, ready again at the next window with no
   arrival between is `stalled`; not ready, or an arrival, clears it.
4. **A stalled listener is confirmed by one accept of the shell's own** (the owner:
   "One accept(2)"), over a fixed reason with no accept:
   - an errno is the reason, `(listener-failed errno)`, named by libuv's own
     `uv_err_name`, so it is the name chez-libuv's conditions carry;
   - EMFILE and ENFILE are not a failure: libuv sheds what waits by itself, and a flood
     at the descriptor limit would otherwise read as a dead listener;
   - EAGAIN, EWOULDBLOCK and ECONNABORTED mean nothing waits after all;
   - EINTR is asked again at the next window;
   - an errno that belongs to the one connection accepted (Linux's accept(2):
     ENETDOWN, EPROTO, ENOPROTOOPT, EHOSTDOWN, ENONET, EHOSTUNREACH, EOPNOTSUPP,
     ENETUNREACH, and EPERM) is asked again once, and is the failure if the next
     stall's accept answers one too with nothing clearing the suspicion between (the
     owner, 2026-12-10: "Take 1", the review's first open finding; the second answer
     failing is this record's, so that a firewall refusing every connection does not
     spin for ever);
   - a connection it takes is closed, logged as `listener-probe-accepted`.
5. **The system calls live in `(http-server private listener-probe)`:** `poll`,
   `accept`, `close`, Chez's errno and `uv_err_name`, bound at the first call. Windows
   never calls them.
6. **Decision 0040 lands with this:** its Linux check, a child whose handler shuts its
   own listener down for reading, is this decision's end-to-end check.

## Consequences

- **`server.sls`'s reason for draining on a failure now holds on Linux:** the process
  ends, and `serve` returns `(listener-failed errno)`.
- **A spin lasts two windows,** about 2,048 turns, before the drain begins.
- **A busy server that takes no new connection pays one `poll` a window.**
- **A quiet loop holds one more handle,** the watch's, beside the listener.
- **`make-limits` callers with nineteen arguments break.** `limits-with` and
  `limits-from-environment` do not.
- **Not run:** macOS and Windows. macOS shares libuv's Unix source, but `shutdown(2)`
  on a listener there answers ENOTCONN and leaves it listening, so the end-to-end check
  is Linux's alone.
- **Not checked through a running server:** the shell's accept taking a connection in
  code that is right. `tests/test-listener-watch-shell.sps` holds a healthy listener to
  none taken, the window to the limits', and an arrival to clearing the suspicion.
- **Not this decision's, filed as #265:** a `uv-accept!` that fails before `uv_accept`
  (chez-libuv could not make the client's handle, ENOMEM) leaves libuv holding the
  connection and polling the listener no more. The loop does not spin, so an idle
  server is never asked; with other traffic the watch takes a waiting connection at
  every stall, `accepted`, and never answers `failed`. Older than this decision, and
  fixed apart from it (decision 0042, #266): the shell tries a failed accept again at
  each tick, so libuv's hold ends within one.
- **A limit kept:** a dead listener in a process at its descriptor limit answers EMFILE
  to the shell's accept, `listening`, until a descriptor frees.
