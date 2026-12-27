# Waiting

Sometimes a handler cannot answer yet. The handler waits for another
request, for a moment to pass, for a DNS lookup, or for work that another
thread does. A plain handler cannot wait, because a plain handler runs on
the event loop and would stop every other connection. Instead the handler
answers `(awaiting thunk)`. The server runs `thunk` on a separate coroutine,
and the value that `thunk` returns is the answer: a response or a reader.
Inside `thunk`, the calls on this page wait without blocking anything else.
`thunk` can also read the body of its request as the body arrives.

```scheme
;; GET /wait waits until a POST arrives, then answers with the POST's body
(define waiting '())

(serve
 (lambda (request)
   (if (string=? (request-path request) "/wait")
       (awaiting
        (lambda ()
          (make-response 200 #f '()
                         (await (lambda (resume) (set! waiting (cons resume waiting)))))))
       (read-whole-body
        (lambda (body)
          (for-each (lambda (resume) (resume body)) waiting)
          (set! waiting '())
          (make-response 200 #f '() (string->utf8 "woke them\n")))))))
```

[long-poll.sps](../examples/long-poll.sps) is this example with a deadline.
long-poll.sps also forgets a client that leaves.

## Waiting for an event: `await`

- `(await register)` calls `register` with `resume`, then waits until
  something calls `resume`, and returns the value that `resume` was called
  with.
- Call `resume` once. A second call wakes nothing, and the server logs
  `late-resume await`.
- Only a handler that answered `awaiting` can wait. The reader or the
  producer that such a handler answers with can also wait. A wait in any
  other place fails the handler: the client receives `500`, and the server
  logs `handler-failed`.
- While a handler waits, the next request on the same connection also waits.
  Other connections continue.
- A wait leaves every `dynamic-wind` around it and enters it again. The
  after thunk of each `dynamic-wind` runs when the wait starts, and the
  before thunk runs when the code resumes. So do not release a resource in
  an after thunk, because the resource would be released at every wait.
  Release the resource when your code returns, or in an exception handler.
  The Chez forms `critical-section` and `with-mutex` are also
  `dynamic-wind`s, so neither stays in effect across a wait.
- A waiting handler uses about 0.7 KB until its wait ends, and about 16 B
  more for each level of call depth at which it waits (1.7 KB at a depth of
  64 calls). After the handler has answered, its connection uses no more
  memory than any other connection.

## When the client leaves

If the client closes or resets the connection while your handler waits:

- The wait that the handler is in raises `&client-closed` (check with
  `client-closed?`). If the handler is not waiting at that moment, its next
  wait raises `&client-closed`. This happens once. After that, waits work as
  before. A reader or a producer that waits is told in the same way.
- If you let the condition propagate, the server sends no response, closes
  the connection, and logs nothing.
- Catch the condition to clean up, for example to drop a `resume` that you
  kept, or to answer anyway. A client that only half-closed its side still
  reads your answer.
- A `resume` that is called after the close ended its wait wakes nothing,
  and the server logs `late-resume await`, as after a deadline.
- Behind a proxy such as Caddy, a client that leaves makes the proxy close
  its connection to this server. So your handler is also told in that case.

```scheme
;; a long poll that forgets a client that left
(awaiting
 (lambda ()
   (let ((mine #f))
     (guard (e ((client-closed? e) (set! waiting (remq mine waiting)) (raise e)))
       (make-response 200 #f '()
                      (await (lambda (resume)
                               (set! mine resume)
                               (set! waiting (cons resume waiting)))))))))
```

## Waiting for a time: `sleep-ms` and `with-deadline`

- `(sleep-ms n)` waits `n` milliseconds. A 10 ms sleep took 10 to 14 ms.
- `(with-deadline ms thunk)` runs `thunk` and returns what `thunk` returns.
  After `ms` milliseconds have passed, the wait that `thunk` is in raises
  `&deadline-passed`. Every later wait inside `thunk` also raises
  `&deadline-passed`. `deadline-passed?` tells you that the condition came
  from the deadline. Code that is not waiting is never interrupted.
- A `resume` that is called after its deadline wakes nothing, and the server
  logs `late-resume await`, as for a second call.

```scheme
;; answer 504 if no POST comes within 30 seconds
(awaiting
 (lambda ()
   (guard (e ((deadline-passed? e) (make-response 504 #f '() #f)))
     (with-deadline 30000
       (lambda ()
         (make-response 200 #f '()
                        (await (lambda (resume) (set! waiting (cons resume waiting))))))))))
```

## Looking up a name: `resolve`

- `(resolve host)` waits for the resolver of the system and returns the
  addresses as strings: `("::1" "127.0.0.1")` for `"localhost"`, in about
  0.2 ms.
- A name that does not resolve raises `&resolve-error` (check with
  `resolve-error?`). `(resolve-error-reason e)` returns the reason:
  `EAI_NONAME` for a name that no resolver knows, or `invalid-name` for a
  name that cannot be looked up because it is empty, too long, or contains a
  NUL.
- A lookup that a deadline ends is cancelled if the lookup has not begun
  yet. In both cases the result of the lookup still arrives later, and the
  server logs
  `late-resume resolve`.

## Waiting for another thread: `await-outside`

Some work can only block: a database query through a C library, or a
password hash that is deliberately slow. If a handler does such work, every
connection stops. Pass the work to your own thread instead, and wait for the
result with `await-outside`. During that time the loop serves all other
connections.

```scheme
;; one worker thread runs each job in turn
(define lock (make-mutex))
(define ready (make-condition))
(define jobs '())

(define (put-job! job)
  (with-mutex lock
    (set! jobs (append jobs (list job)))
    (condition-signal ready)))

(define (take-job!)
  (with-mutex lock
    (let wait () (when (null? jobs) (condition-wait ready lock) (wait)))
    (let ((job (car jobs))) (set! jobs (cdr jobs)) job)))

(fork-thread
 (lambda ()
   (let loop ()
     (let* ((job (take-job!)) (work (car job)) (resume (cdr job)))
       (resume (guard (e (#t (cons 'raised e))) (cons 'ok (work))))
       (loop)))))

;; in a handler that waits: run `work` on the worker, and give back its answer
(define (on-worker work)
  (let ((answer (await-outside (lambda (resume) (put-job! (cons work resume))))))
    (if (eq? (car answer) 'ok) (cdr answer) (raise (cdr answer)))))
```

- `(await-outside register)` calls `register` with `resume`. Then it waits
  until a value that `resume` was called with reaches the loop, and returns
  that value.
- **`resume` may be called from any thread**, including the thread of the
  loop. `resume` returns `#t` if the value was posted. `resume` returns `#f`
  if the value was not posted, because `resume` was called before or the
  server has stopped.
- `#t` means that the value was posted, not that the handler saw it. If a
  deadline or the close of the client ends the wait first, the wait raises
  as any wait does, and the value that arrives later is discarded. This is
  normal for a worker, so nothing is logged.
- A second call of the same `resume` returns `#f`, and the server logs
  `late-resume await-outside`.
- The handler always waits for the next turn of the loop, even if `register`
  itself calls `resume`.
- When a value and a deadline arrive in the same turn, the value wins. The
  server delivers values before it fires the timers of that turn. The
  deadline has still passed, however, so the next wait inside the deadline
  raises.
- Everything else stays on the thread of the loop. Only this `resume` may be
  called from another thread. A wait that begins on another thread, with
  `await-outside` or any other call, raises on that thread.

### Traps

- **Bind the blocking C call of a worker as `__collect_safe`.** Chez stops
  every thread to collect garbage. A thread that is inside an ordinary C
  call cannot stop. So at its next collection the loop waits for that
  thread, and the whole server freezes. chez-sqlite3 binds its calls in this
  way. Plain Scheme code on a worker is safe. A worker that waits in the
  Chez procedures `sleep`, `condition-wait` or `mutex-acquire` is also safe.
- **Do not call `(collect)` yourself** when you have workers. Chez refuses
  `(collect)` while another thread is computing. The automatic collections
  of Chez still happen.
- **`register` runs on the thread of the loop.** `register` should only pass
  the work to the worker. Work that is done in `register` blocks the server.
- **Catch on the worker.** A worker that raises never calls `resume`, and
  the handler waits forever. Catch the condition, post it, and raise it on
  the side of the handler, as in the example above. Put a deadline around
  every outside wait.
- **A deadline does not stop the worker.** The handler receives
  `&deadline-passed` immediately. The worker continues to run, and its
  result is discarded. Cancel what you can, and limit the size of your
  queue. Otherwise abandoned jobs accumulate.
- **Do not act on `#t`.** Do not commit anything because `resume` returned
  `#t`. The client may never receive the response.
- **Pass plain data.** A worker must not touch the request, the body of the
  request, a transport, or the `resume` of a plain `await`. Take what the
  worker needs out of the request first.
- **Log from the handler.** A worker has its own current ports and its own
  values of the thread parameters of Chez.
- **Use a Chez thread,** a thread made by `fork-thread`. A thread that a C
  library made cannot call `resume`.
- **Do not hold your own lock across the wait.** A wait leaves every
  `with-mutex` around it, and takes the lock again when it resumes, on the
  thread of the loop. If a worker holds the lock at that moment, the whole
  server waits.
- **Order is kept for each thread.** The values that one thread posts arrive
  in the order in which that thread posted them. There is no order between
  threads.
- **After the server stops, `resume` returns `#f`.** This is not an error to
  retry. A handler that is still waiting at that time is never woken.

[worker.sps](../examples/worker.sps) runs a slow job on a worker, with a
deadline.

## Testing a handler that waits

`(http-server testing)` runs such a handler with no socket, on a clock that
your test controls. Your test supplies the results of the lookups of the
handler and plays its worker threads. See [Testing handlers](testing.md).

## Reading the body: `next-body-piece` and `body-input-port`

A handler that waits can read the body of its request from its thunk, before
the handler answers, by pulling the body. So code that is written to read a
port can read the body as the body arrives:

```scheme
;; echo the body back, read through a port
(serve
 (lambda (request)
   (awaiting
    (lambda ()
      (let ((body (get-bytevector-all (body-input-port))))
        (make-response 200 #f '() (if (eof-object? body) #f body)))))))

;; count it a piece at a time, capped at 10 MiB
(awaiting
 (lambda ()
   (let loop ((n 0))
     (let ((piece (next-body-piece 10485760)))
       (if (eof-object? piece)
           (make-response 200 #f '() (string->utf8 (number->string n)))
           (loop (+ n (bytevector-length piece))))))))
```

- `(next-body-piece)` returns the next piece of the body, or the eof object
  at the end of the body and on every call after the end. A piece is a
  bytevector of one byte or more, and you may keep it. For a request with no
  body, `(next-body-piece)` returns the eof object immediately.
- `(body-input-port)` returns a binary input port over the body, so
  `get-bytevector-all`, `get-bytevector-n` and `get-u8` work. For text, wrap
  the port:
  `(transcoded-port (body-input-port) (make-transcoder (utf-8-codec)))`.
  Making the port reads nothing. The first read from the port does.
- Only the thunk can pull, and only until the thunk answers. If the thunk
  answers with `awaiting` again, that next thunk can also pull. A reader, a
  producer or a plain handler cannot pull.
- The first pull asks for the body. A client that sent
  `Expect: 100-continue` receives `100 Continue` at that moment. A handler
  that never pulls never sends `100 Continue`.
- The server reads only as fast as you take pieces, so the server keeps at
  most one read for you.
- Pass a limit to the first call, as in `(next-body-piece 65536)` or
  `(body-input-port 65536)`, below `CHEZ_HTTP_MAX_BODY_BYTES`, which limits
  every body. A later call that passes a different limit is an error.
- The body can fail: it exceeds a limit, is malformed, stalls past the body
  deadline, or has trailers that exceed a header limit. In that case the
  call raises `&body-failed`, after you have received the pieces that
  arrived before the failure. Every later call also raises `&body-failed`.
  `(body-failed-reason e)` returns the reason, such as `body-too-large`.
  `(body-failed-status e)` returns the status that the server responds with
  if you let the condition propagate: 413, 400, 408 or 431
  ([Responses](responses.md#responses-that-the-server-writes-itself)). The
  server logs that response as `request-refused`, not `handler-failed`.
  Catch the condition to answer yourself. In both cases the connection
  closes after the response.
- If you answer before the end of the body, the server sends your response
  immediately and then closes the connection.
- If the client leaves before the end of the body, the call raises
  `&client-closed`, and every later call also raises `&client-closed`.
- A call returns immediately when a piece or the end is ready. A call that
  must wait for the client is a wait like the other waits. Inside a
  `with-deadline` that has passed, such a call raises `&deadline-passed` and
  loses no data, so you can continue to read outside the `with-deadline`.
- A pulled body runs on the one coroutine of your thunk, whatever the size
  of the body. A reader that the thunk answers with runs one coroutine for
  each piece. For a 1 MiB body that is 1 coroutine compared with 67.

## Costs to know

Inside a handler that waits, `guard` costs about 0.4 KB each time it runs,
and about 1.2 KB when it catches an `error`. `with-exception-handler` costs
about 0.15 KB, or 0.3 KB when the code inside it waits. Do not escape from a
raise with `call/1cc`. When the code inside the `call/1cc` waits, or raises
with `error`, the escape costs 3.4 KB or more. An escape with `call/cc`
costs a little less than `guard`.

`await-outside` costs about 0.4 KB and 0.2 µs more than `await` when many
waits end in one turn. It costs about 1.3 KB and 1.2 µs more when the waits
end one at a time, because each wait then takes a turn of the loop. The
`resume` of a worker reaches its handler in about 10 µs, or in about 0.3 ms
when 256 waits end at the same time. A loop that never waits outside makes
no async handle, and an open async handle costs nothing while it is idle
([Performance](performance.md#waiting-for-another-thread)).
