# Upgrades

A client can ask to switch a connection to another protocol, such as
WebSocket. A handler accepts the switch by answering
`(switch-protocols headers take-over)`. The server writes
`101 Switching Protocols` with your headers, and then calls
`(take-over t retained)`. `take-over` is your *taker*. From that moment the
connection is a plain stream of bytes. You use the stream through `t`, the
*transport*.

For WebSockets, use
[chez-websocket](https://github.com/Kiyomi-Computation-Systems/chez-websocket).
chez-websocket does the handshake and the framing on top of this API.

```scheme
;; a client asking for Upgrade: echo gets back every byte it sends
(serve
 (lambda (request)
   (if (equal? (request-header request "upgrade") "echo")
       (switch-protocols
        (list (cons (string->utf8 "Upgrade") (string->utf8 "echo")))
        (lambda (t retained)
          (when (> (bytevector-length retained) 0) (transport-write! t retained))
          (transport-read-start! t
                                 (lambda (bv start end) (transport-write! t bv start end))
                                 (lambda (why) (transport-close! t)))
          (transport-on-drain! t (lambda () (transport-close! t)))))
       (make-response 200 #f '() (string->utf8 "ask for Upgrade: echo\n")))))
```

## Which requests can be taken

- An HTTP/1.1 request with `Connection: upgrade` and `Upgrade`, and no body.
  If a handler answers any other request with a switch, the client receives
  `500`, and the server logs `invalid-response not-an-upgrade`.
- Your `Upgrade` header must contain a protocol that the `Upgrade` header of
  the client contained. Otherwise the client receives `500`
  (`invalid-upgrade`). The server writes `Connection: upgrade` itself. Do
  not include `Content-Length` or `Transfer-Encoding`. A client that also
  sent `Expect: 100-continue` receives `100 Continue` first.
- `retained` contains the bytes that the client sent after its request and
  that the server had already read. `retained` is usually empty, because a
  WebSocket client waits for the `101`.

## The transport

| Call | Effect |
|:--|:--|
| `(transport-write! t bv [start end] [done])` | sends the bytes; `done` receives `#f` after the bytes are sent, or the error |
| `(transport-read-start! t on-bytes on-end)` | delivers each read as `(on-bytes bv start end)`; calls `(on-end why)` once, with `eof` or the error |
| `(transport-read-stop! t)` | stops reading |
| `(transport-close! t)` | closes, after your writes have been sent and the client also closes |
| `(transport-deadline! t ms proc)` | calls `proc` after `ms` milliseconds pass; `(transport-deadline! t #f)` cancels |
| `(transport-on-drain! t proc)` | calls `proc` when the server shuts down |
| `(transport-on-close! t proc)` | calls `proc` after the stream has closed, whoever closed it (immediately if the stream has already closed) |
| `(transport-abort! t)` | closes immediately: writes not yet sent are discarded, and their `done` receives `ECANCELED` |

Reading:

- You may keep the bytevector of each read. A write of no bytes is refused.
- Nothing is read until you call `transport-read-start!` or
  `transport-close!`. What the client sends after the `101` waits for you,
  however late you start to read. After you close, the server reads and
  discards what the client sends, while the close waits for the client to
  close also.

Writing:

- Only you limit what you write. A client that stops reading leaves your
  writes waiting, in memory. Count the bytes that you have written and for
  which `done` has not yet been called. Past a limit that you choose, stop
  writing, or stop reading the data that you would echo. To close a client
  that never reads the waiting data, arm a deadline that calls
  `transport-abort!`.
- Each `transport-write!` is a separate write. The server does not join
  small writes together, as it does for a response. Many small writes are
  slower than one write, so join small pieces into one bytevector first.
- A write after `transport-close!` is not sent, and its `done` receives
  `ECANCELED`. That `done`, and the `done` of a write that is refused when
  you ask for it, is called on the next turn of the server. If the server
  stops first, the `done` is called before `serve` returns. A write that you
  ask for inside a `done` that is called at that time receives no `done`.

Closing:

- `transport-close!` closes gently, as the server closes its own connections
  ([Connections](connections.md)). The server stops delivering reads to you,
  but continues to read and discards what the client still sends. After
  your writes have been sent, the server tells the client that it has
  finished writing. The server closes the stream when the client also
  closes, or after `CHEZ_HTTP_LINGER_TIMEOUT` (30 s). So a client that is
  still sending reads your final bytes and does not see a reset. Your close
  callback runs at that time.
- After `transport-close!`, the server allows each write that is still
  waiting `CHEZ_HTTP_WRITE_TIMEOUT` (60 s), and aborts the stream after that
  time. After `transport-close!`, `transport-read-stop!` changes nothing.
  After your writes have been sent, a deadline also changes nothing.
  `transport-abort!` still closes immediately. A deadline of yours that passes before your
  writes have been sent still runs.
- A client that reads again after an abort may still receive part of a write
  that was already in progress.

Deadlines and shutdown:

- There is one deadline at a time: a new deadline replaces the previous one.
  The server checks the deadline every `CHEZ_HTTP_TICK_MS` (250 ms), so the
  deadline can run up to that much late.
- When the server shuts down, your drain callback is your opportunity to
  send a final message (a WebSocket sends close code 1001) and to close. The
  server waits for the close, and after `CHEZ_HTTP_DRAIN_TIMEOUT` the server
  closes the stream itself. The drain callback runs once. If you register it
  while the server is already shutting down, it runs immediately.
- A taken stream still counts toward `CHEZ_HTTP_MAX_CONNECTIONS` until the
  stream has closed. A stream that you neither read nor limit with a
  deadline stays open until the server shuts down, whether the client is
  still there or not. So read the stream, or arm a deadline that aborts it.

Callbacks:

- Your taker and your callbacks run inside the callbacks of the server, so
  keep them quick. They cannot `await`. If one of them raises, the server
  logs `taker-failed` and closes the stream.

## A taker that waits

To wait, make your taker return `(awaiting thunk)`, as a handler does. The
server runs `thunk` on a coroutine, where `thunk` can call `await`,
`sleep-ms`, `with-deadline` and `resolve` ([Waiting](waiting.md)). Your read
callback still runs directly, not on the coroutine. The read callback can
wake the thunk with the `resume` that an `await` provided.

```scheme
;; each read is written back by a loop that waits for the next one
(lambda (t retained)
  (let ((reads '()) (resume-to #f))
    ;; in place: keep each read, and wake the loop if it waits
    (transport-read-start! t
                           (lambda (bv start end)
                             (set! reads (append reads (list (list bv start end))))
                             (let ((r resume-to)) (set! resume-to #f) (when r (r #t))))
                           (lambda (why) (transport-close! t)))
    ;; on a coroutine: wait for a read, write it back, again
    (awaiting
     (lambda ()
       (let loop ()
         (when (null? reads) (await (lambda (resume) (set! resume-to resume))))
         (let ((read (car reads)))
           (set! reads (cdr reads))
           (apply transport-write! t read)
           (loop)))))))
```

- When the stream closes, whoever closed it, the wait that the thunk is in
  raises `&client-closed`. If the thunk is not waiting, its next wait raises
  `&client-closed`. This happens once. If you let the condition propagate,
  nothing is logged. Any other condition that the thunk raises is logged as
  `taker-failed`, and the stream is closed.
- The value that the thunk returns is discarded. The stream stays open until
  something closes it.
- A thunk that waits uses memory until its wait ends: about 0.7 KB, and more
  when it waits at a greater call depth, like a handler that waits.

## Testing a taker

To test your taker without a server, make your own transport.
`make-transport` takes the eight procedures that the calls in the table
above call, in the order of the table. Seven procedures, without the abort
procedure, also make a transport, but `transport-abort!` on that transport
is refused.

To test the handler that switches together with its taker, host the handler
with `(http-server testing)`. What the client sends after the `101` goes to
your taker, and what your taker writes is what the client reads
([Testing handlers](testing.md)).
