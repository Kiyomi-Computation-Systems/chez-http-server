# 0042: An accept that fails is owed, and tried again at each tick

Date: 2026-12-11
Status: accepted (user decision, 2026-12-11: issue #265, filed from the review of #263's
fix; "Create a work tree and start", on the issue's first way to fix it)
Plan: none; the issue is the design

Numbers 0040 and 0041 are taken on `fix/listener-spin`, local and unpushed when this was
written.

## Context

- **libuv stops polling a listener whose connection was not accepted.** libuv 1.52.1's
  `uv__server_io` (`src/unix/stream.c`) hands a connection to the callback, and if
  `uv_accept` has not been called when it returns, stops the listener's watcher. Only
  `uv_accept` starts it again.
- **chez-libuv's `uv-accept!` can fail before `uv_accept`:** it makes the client's
  handle first, and raises ENOMEM if the block cannot be allocated.
- **The shell logged `accept-failed` and went on.** Nothing accepted again, so the
  listener was dead: no spin, no CPU, nothing more logged. Reproduced here on main at
  33e3188, the accept failed through a seam: neither the held connection nor a client
  that connected after was ever served.
- **The condition does not say which stage failed.** A `uv_accept` that failed itself
  closed the descriptor and polls on. A second `uv_accept` then answers EAGAIN.

## Decision

1. **A failed accept is owed.** `accept!` marks the shell and starts its tick timer.
   Each tick tries the accept again: a connection libuv held is offered to the server
   as any other; EAGAIN ends the debt; any other failure is owed still. The timer runs
   while an accept is owed, so an idle server recovers too.
2. **The first failure is logged, the retries are not:** a failure that lasts would
   write a line a tick.
3. **Closing the listener ends the debt:** its close closes what libuv held.
4. **The shell accepts through a procedure it holds,** `uv-accept!` unless
   `shell-accept-through!` gave another. It is private, and a test's way to fail an
   accept: the failing procedure raises without calling `uv-accept!`, so the state
   libuv is left in is the real one. No allocation can be made to fail otherwise.
5. **No chez-libuv change.** It works on v0.11.0.

## Consequences

- **A connection whose accept failed waits up to a tick,** 250 ms by default, where it
  waited for ever.
- **A failure inside `uv_accept` costs one more attempt,** a client handle made and
  closed, answered EAGAIN.
- **Not run:** macOS, Windows. On Windows a failed accept is a different path
  (`src/win/tcp.c`), not read; the retry there is one `uv-accept!` a tick until EAGAIN.
- **Not checked:** whether a stack-exhaustion refusal from `uv-accept!` leaves the same
  state. It is not a transport condition, so `accept!` does not catch it.
