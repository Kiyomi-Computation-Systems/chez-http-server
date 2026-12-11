# 0040: `serve` returns why the server stopped: `'shutdown`, or `(listener-failed errno)`

Date: 2026-11-22
Status: paused (user decision, 2026-11-22: issue #262, the owner's, picked up with
"Before we do that check for issue 262" ahead of 0.12.0's release; its shape, its docs
and the order answered by form)
Plan: none; the issue is the design

**Paused, 2026-11-22** (the owner, by form: "Pause 262, release now"). On Linux and macOS
a listener failure never reaches the server. libuv 1.52.1's `uv__server_io`
(`src/unix/stream.c`, line 523) returns on any accept error without calling the
connection callback; only Windows reports one (`src/win/tcp.c`,
`uv__process_tcp_accept_req`, which stops listening and passes the error on). A probe
here: a chez-libuv listener shut down with `shutdown(2)` stopped listening, and the loop
burned 886 ms of CPU in the next 900 ms (a control: 0 ms), libuv retrying the accept on
every turn, the callback never called. So the Linux provocation of item 4 cannot work,
and the supervisor case this record serves cannot arise there. The work is kept on
`feat/serve-returns-why`, unpushed: the reason in the pure server, `run-until-stopped!`
and `serve` returning it, the child exiting by it; the Linux check fails, as above. It
lands with the fix that makes a dead listener visible on Unix (its own issue), and this
record is revisited then.

**Resumed, 2026-12-10** (the owner: "We'll do 263"). Decision 0041 makes a dead
listener visible on Unix, so item 4's Linux check passes: the child logs
`listener-failed EINVAL`, drains, writes `stopped-by (listener-failed EINVAL)` and exits
1. The Context's last bullet was wrong: libuv hands no accept error to the callback on
Unix; the shell's own accept learns it. Item 5 is void: 0.12.0 was released without
this. Item 3's docs are written: `docs/deploying.md`, `docs/connections.md` and
`docs/reference.md`.

## Context

- **`serve` returns nothing that tells the two stops apart.** Read on main at 65e75e7:
  `run-until-stopped!` (`src/http-server/private/serve.sls`) turns the loop until the
  server's phase is `stopped`, then answers what `shell-call-deferred!` does; `serve`
  answers what `call-with-uv-loop` does, its body's values. A SIGTERM or SIGINT
  (`shutdown-requested`) and a listener that fails (`listener-failed errno`) both drain
  the same way (`src/http-server/server.sls`, `stop-listening`), so a program whose last
  form is `(serve handler)` exits 0 either way.
- **The server's own reason for draining assumes a supervisor that restarts on any
  exit.** `server.sls`'s header: on a listener failure "the process ends once its
  connections have, and whatever supervises it starts it again". Docker's
  `restart: on-failure`, systemd's `Restart=on-failure`, a Kubernetes Job, and a
  script that checks `$?` read exit 0 as a clean stop and leave the service down.
  `docs/deploying.md`'s systemd sketch is one: it sets `Restart=on-failure`.
- **The state does not keep the cause.** The issue says the state machine already knows
  which event began the drain. The step sees the event, but `server-state` keeps only
  the phase, the refusal count, the limits and the deadline.
- **First cause wins already.** `stop-listening` acts only from `listening`: a shutdown
  or a failure that comes while draining, or once stopped, asks for nothing.
- **A real listener failure can be provoked on Linux.** `shutdown(2)` with `SHUT_RD` on
  a listening socket takes it out of the listening state and wakes its poll; the next
  `accept` fails with `EINVAL`, and libuv 1.52.1's `uv__server_io`
  (`src/unix/stream.c`) hands that to the connection callback, which the shell
  dispatches as `listener-failed`. macOS answers `ENOTCONN` and leaves the socket
  listening, so the provocation is Linux's alone.

## Decision

1. **`serve` and `run-until-stopped!` return the reason** (the owner: "The issue's
   shape"):
   - `'shutdown` for SIGTERM or SIGINT, or any `shell-shutdown!`;
   - `(listener-failed errno)` for a listener that failed, `errno` as the log line
     names it (`EINVAL`, `EMFILE`, `handle-closed`, `unknown`);
   - `serve : Handler [Lookup] -> (U 'shutdown (List 'listener-failed Errno))`.
   - A value, not a raise: `serve` still returns once the drain ends, and a caller that
     ignores the value behaves as before. The embedder decides the exit status.
2. **The pure server keeps the reason.** `server-state` gains a field, set by
   `stop-listening` as it leaves `listening`, from the event that began the drain, and
   kept through `draining` and `stopped`. First cause wins, as the step already acts
   only from `listening`. `server-reason : ServerState -> (U #f 'shutdown (List
   'listener-failed Any))` reads it: `#f` while listening.
   - `make-server-state` keeps its four arguments, the reason `#f`, and takes a fifth,
     the reason. A reason that is none of the three shapes is an assertion violation,
     and so is a listening state with a reason: a server listens until something stops
     it.
3. **The docs show the exit where a supervisor reads it** (the owner: "Deploying and
   serve's docs"): `docs/deploying.md`'s systemd sketch says the program must end with
   `(exit (if (eq? (serve handler) 'shutdown) 0 1))` for `Restart=on-failure` to restart
   it; `docs/connections.md` and `docs/reference.md` give the value. The examples keep
   ending in `(serve ...)`.
4. **The checks:**
   - the pure server: the reason as rows of data, each from a state and an event, and
     drains threaded from listening to stopped: a shutdown, a failure, and each arriving
     during the other's drain;
   - `run-until-stopped!` on a loop of the suite's own: `'shutdown` after
     `shell-shutdown!`;
   - `serve` in a process of its own (`tests/serve-child.sps`), which now exits by the
     reason and writes it: after SIGTERM or SIGINT, `stopped-by shutdown` and exit 0;
     on Linux, after a handler shuts its own listening socket down for reading,
     `listener-failed EINVAL`, the drain, `stopped-by (listener-failed EINVAL)` and
     exit 1. Elsewhere that check is skipped, saying why.
5. **0.12.0 carries it** with `await-outside` (the owner: "262 first, then release";
   "0.12.0").

## Consequences

- **A supervisor that restarts on failure can now restart a server whose listener
  failed,** once the program exits by the reason. One that ends in `(serve handler)`
  still exits 0.
- **circuit's `run-server`** can pass the value through; that is circuit's to do.
- **The test host is untouched.** It has no listener and no shutdown.
- **The listener's failure in a real `serve` is checked on Linux only.** The reason
  itself is checked on every platform, by the pure server's rows.
