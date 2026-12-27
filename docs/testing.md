# Testing handlers

A test cannot pass a request to your handler and wait. `await`,
`await-outside`, `sleep-ms`, `with-deadline`, `resolve` and
`next-body-piece` work only where the server runs them.
`(http-server testing)` runs your handler as the server does, with no socket
and with a clock that your test controls. You send bytes, and you read what
a client would read.

```scheme
(import (rnrs) (http-server) (http-server testing))

;; a handler that answers after a second
(define host
  (make-test-host
   (lambda (request)
     (awaiting (lambda () (sleep-ms 1000) (make-response 200 #f '() (string->utf8 "done")))))))

(define client (test-host-connect! host))
(test-client-send! client (string->utf8 "GET / HTTP/1.1\r\nHost: x\r\n\r\n"))
(test-client-responses client)                             ; => (): still asleep
(test-host-advance! host 1000)
(map test-response-status (test-client-responses client))  ; => (200)
```

The [API reference](reference.md#testing-http-server-testing) lists each
name.

## The host

- `(make-test-host handler)` hosts the handler that you would pass to
  `serve`.
- A second argument changes settings, like the second argument of `serve`: a
  procedure that takes the name of a setting and returns its value, or `#f`.
  Without the second argument every setting has its default, and the
  environment is not read. A malformed setting raises
  `&http-server-config-error`, as with `serve`. Nothing listens, so a
  `CHEZ_HTTP_HOST` that is not an IP address is not refused. Only `serve`
  refuses such a value, when `serve` listens.
- `(test-host-connect! host)` connects a client. Connect several clients to
  test handlers that wake each other, as a long poll does. Every connection
  runs on one scheduler and one clock, as in the server, so the code that is
  woken first runs first.
- Each call that has an effect (a connect, a send, a close, an advance, a
  lookup result, a stop of posts) runs everything that follows from the
  call, and then returns. Nothing runs between calls, so a test never
  sleeps.
- A `resume` that your test itself calls only makes its handler ready to
  continue. `(test-host-advance! host 0)` runs the handler.
- Call the host from your test, not from the code that the host runs. A call
  that has an effect raises an assertion violation in that code when a
  handler, a reader, a producer or a taker makes the call. A handler that makes such a call
  fails, and the client receives `500`.

## Sending

- `(test-client-send! client bytes)` sends bytes exactly as they are on the
  connection. So you can send a malformed request, two requests together, or
  a body in pieces, with some pieces now and some pieces after an advance.
- The server reads the bytes as it reads a socket: at most
  `CHEZ_HTTP_READ_BUFFER_SIZE` bytes at a time, and only while the server is
  reading. The bytes that the server has not read yet wait, as they would
  wait in the kernel.
- `(test-client-close! client)` closes the side of the client, and
  `(test-client-reset! client)` resets the connection. The server reads the
  close or the reset after the bytes that the client sent before it, and
  only while the server is reading. A waiting handler is told, as
  [Waiting](waiting.md#when-the-client-leaves) describes, when the server
  reads the close or the reset. While a handler waits, the server continues
  to read, unless the server already has another request that was sent after
  the current request, or the body of the current request, still to be read.
- A client that has reset reads nothing that is written after the reset.
- A handler that pulls its body, with `next-body-piece` or `body-input-port`,
  takes each piece as the server reads it. So a body that is sent in pieces
  arrives at the handler in pieces
  ([Waiting](waiting.md#reading-the-body-next-body-piece-and-body-input-port)).

## Time

- The clock starts at 0 ms and moves only with
  `(test-host-advance! host ms)`. Each sleep and each deadline ends at its
  own time, in order.
- The timeouts of the server (idle, header, body and the others) fire in the
  host at the earliest possible time. The real server checks its timeouts
  every `CHEZ_HTTP_TICK_MS`, so in the real server a timeout fires up to
  that much later. Do not make a test depend on the exact millisecond of a
  timeout.
- The `Date` header shows the clock, counted from 1970: at 1000 ms it is
  `Thu, 01 Jan 1970 00:00:01 GMT`.

## Lookups

- The `(resolve name)` of a handler waits until your test supplies the
  result. `(test-host-lookups host)` lists the names that lookups wait on,
  oldest first.
- `(test-host-answer! host name '("192.0.2.1"))` passes the addresses to the
  oldest lookup of that name. `(test-host-answer! host name 'EAI_NONAME)`
  makes `resolve` raise `&resolve-error` with that reason.
- A lookup that a deadline ends is cancelled, and is removed from the list.
  The result of the lookup still arrives later, and the host logs
  `late-resume resolve`, as the server does.

## Values from another thread

- Your test plays the worker, so no thread is needed. Keep the `resume` that
  the `await-outside` of a handler provided, and call it between the calls
  of the host.
- The next call of the host delivers the value, at the current time, before
  the call moves the clock. `(test-host-advance! host 0)` delivers the value
  and runs the code that the value wakes. So a value that is posted before
  an advance wins over a deadline that passes during the advance, and the
  code that the value wakes runs before the deadline. The host shows a value
  that arrived in time. In the server a value can arrive in the same turn as
  its deadline. In that case the wait returns the value, but the next wait
  inside that deadline raises.
- `(test-host-posted host)` returns the number of values that wait to be
  delivered.
- `(test-host-stop-posts! host)` stops accepting posts, as the server does
  when the server stops. Every `resume` that was provided before that call
  then returns `#f`. Values that were posted before that call are still
  delivered. The next `await-outside` accepts posts again. A stopped server
  does not.

## What the client read

- `(test-client-responses client)` lists the responses, in order. Read each
  response with `test-response-status`, `test-response-reason`,
  `test-response-headers`, `test-response-header` and `test-response-body`,
  which returns the body de-chunked. `test-response-bytes` returns the
  response as the client received it.
- A response is listed as soon as its head has arrived. Until the whole
  response has arrived, `test-response-complete?` returns `#f` for it.
- `(test-client-received client)` returns every byte, as it arrived.
- `(test-client-connection-closed? client)` returns whether the server has
  ended the connection.

## What the server logged

`(test-host-log host)` lists what the server would log, in order. Each entry
is `(what . details)`. Some examples:

- `(handler-failed e)` for a handler that raised;
- `(request-refused 400 invalid-host "-")` for a request that the server
  refused itself, with `-` for the address of the client;
- `(on-done-failed e)` for a procedure passed to `request-on-done!` that
  raised;
- `(late-resume await)` and `(read-error ECONNRESET)`.

Like the server, the host logs no `handler-failed` when a handler lets a
`&client-closed` propagate that the close of its client raised. The same is
true for a `&body-failed` that its pulled body raised. That case is logged
as `request-refused`.

## A handler still waiting

A handler that waits for something that your test never sends stays parked.
The test continues and never hangs. `(test-client-waiting? client)` returns
whether the handler of that client still waits, and
`(test-host-waiting host)` lists every such client. Some code never lets the
host become idle, such as a producer that never ends. Such code makes the
call that started it raise an assertion violation.

## What the host leaves out

- There is no listener, so there is no connection limit and no shutdown.
- There is no socket, so there are no addresses: `request-remote-address`
  and the other three procedures return `#f`.
- Clients read every byte as soon as it is written, so there is no slow
  reader and no write timeout. A write after a reset that the server has not
  read yet succeeds. The server learns of the reset when the server reads
  it.
- The server logs `handler-failed` for a handler that raises after its
  connection has closed. The host does not.
- When a request and a reset arrive at the same moment, the server may close
  the connection before it calls the handler. The host always calls the
  handler.
- `test-client-waiting?` counts the code of the handler, not the code of a
  taker.

[test-handler-testing.sps](../tests/test-handler-testing.sps) tests
[long-poll.sps](../examples/long-poll.sps) in this way: a wait, the send
that wakes the wait, the deadline of the wait, and a client that leaves.
