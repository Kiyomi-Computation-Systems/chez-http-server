# Bodies and streaming

This page describes how a handler reads the body of a request, and how a
handler sends a body that it makes during the response. Neither case needs
the whole body in memory.

## Reading a body

A request with a body (a `Content-Length` above 0, or
`Transfer-Encoding: chunked`) reaches your handler as soon as the headers
have arrived, before the body. To read the body, answer with a *reader*
instead of a response:

```scheme
;; the whole body, as one bytevector
(serve
 (lambda (request)
   (read-whole-body
    (lambda (body) (make-response 200 #f '() body)))))

;; the body piece by piece, as it arrives
(serve
 (lambda (request)
   (let ((n 0))
     (read-body
      (lambda (bv start end) (set! n (+ n (- end start))))
      (lambda () (make-response 200 #f '() (string->utf8 (number->string n))))))))
```

- `read-whole-body` keeps the body in memory, up to 1 MiB. A request with a
  bigger body receives `413 Content Too Large`. A second argument sets
  another limit: `(read-whole-body proc 65536)`.
- `read-body` calls its first procedure with each piece of the body, the
  bytes `bv[start, end)`, as the piece arrives. After the body has ended,
  `read-body` calls its second procedure, which returns the response.
- `read-body` never keeps the whole body, so a body of any size streams
  through. A 16 MiB upload added less than 100 KB to the memory of the
  server.
- A piece shares memory with the read that it arrived in. Copy what you
  keep.
- For a request with no body, the reader receives the end of the body
  immediately. So a handler can answer every request with a reader. To
  answer with a reader only when there is a body, call
  `(request-has-body? request)`.
- A handler that waits can pull the body instead, one piece at a time or
  through a port. Such a handler can answer at any time, even before the end
  of the body
  ([Waiting](waiting.md#reading-the-body-next-body-piece-and-body-input-port)).
- If you answer with a response instead, the server sends the response
  immediately, without reading the body, and closes the connection after the
  response.
- A client can send `Expect: 100-continue` and wait until the server asks
  for a big body (curl does this for uploads over 1 MiB). When you answer
  with a reader, the server sends `100 Continue` to the client, and then the
  client sends the body. When you answer with a response, the server sends
  no `100`, so the client never has to send the body.
- Headers sent after a chunked body (trailers) are not part of the request.
  The server reads the trailers and discards them.
- If a reader raises, the client receives `500 Internal Server Error`.
- `CHEZ_HTTP_MAX_BODY_BYTES` limits every body. Bodies are unlimited unless
  you set it ([Configuration](configuration.md)).

## Streaming a response

When you do not know the length of the body before you start, use a
*producer* as the body. A producer is a procedure of no arguments that
returns the next piece, a bytevector, and returns the eof object when there
are no more pieces. If you do know the length, see
[Streaming with a length](#streaming-with-a-length).

```scheme
;; five lines, a piece each
(serve
 (lambda (request)
   (let ((n 0))
     (make-response 200 #f '()
                    (lambda ()
                      (set! n (+ n 1))
                      (if (> n 5)
                          (eof-object)
                          (string->utf8 (string-append "line " (number->string n) "\n"))))))))
```

`(lambda () (get-bytevector-some port))` streams the binary input port of a
file.

- An HTTP/1.1 client receives the body chunked, and the connection stays
  open. An HTTP/1.0 client receives the body with no length, and the
  connection closes after the body. The close tells the client that the body
  has ended.
- The server calls the producer only while the client reads fast enough.
  When more than 256 KiB (`CHEZ_HTTP_WRITE_HIGH_WATER`), or 64 pieces, are
  written and not yet taken by the client, the server waits. The server
  continues when at most 64 KiB (`CHEZ_HTTP_WRITE_LOW_WATER`) and at most
  16 pieces remain. So a slow client costs the server little more than
  256 KiB and one piece.
- The server gathers pieces of up to 4,088 bytes (4 KiB less the chunk
  framing) into one write, so small rows cost the server little. Each piece
  still costs a call and its framing, so return pieces of a few KiB where
  you can. In a measurement on Linux, 100-byte rows gathered into 16 KiB
  pieces streamed about 4.7 times faster than the rows sent one at a time.
- A producer must return immediately, because the server serves no other
  connection while the producer runs. Stream data that is ready, such as a
  file. A pipe or a socket can make the producer wait for data. Never return
  an empty bytevector. An empty bytevector counts as a failure, like any
  returned value that is not a piece.
- To wait between pieces, as a ticker or server-sent events do, answer with
  `awaiting`. A producer in the response that the thunk returns may wait
  ([Waiting](waiting.md); [stream.sps](../examples/stream.sps) has one).
- The server calls the producer up to 64 times in a row and sends those
  pieces together. So a producer that is slow to make each piece also delays
  its own pieces.
- You may return the same bytevector each time, because the server copies a
  piece as soon as the server takes it.
- The headers are sent before the first call to the producer. So if the
  producer raises, or returns a value that is neither a bytevector with
  bytes in it nor the eof object, a `500` is no longer possible. The server
  closes the connection immediately and logs `handler-failed`. The log line
  contains the kind and the length of the returned value, such as
  `(string 5)`, and never the value. An HTTP/1.1 client sees that the body
  is cut short. An HTTP/1.0 client cannot distinguish a body that is cut
  short from a whole body.
- A `HEAD` request, a `204` or a `304` has no body, so the producer is never
  called. The server also stops calling the producer early when the client
  leaves, when a write times out or fails, or when the producer fails. So do not rely
  on reaching the eof object to close what the producer reads. Open a port
  inside the producer, on the first call, so that a `HEAD` never opens the
  port. Close the port from a procedure registered with `request-on-done!`
  ([Handlers](handlers.md#when-the-response-is-done)). The server calls that
  procedure after the response is done, in whatever way the response ended:

  ```scheme
  (lambda (request)
    (let ((port #f))
      (request-on-done! request (lambda (how) (when port (close-port port))))
      (make-response 200 #f '()
                     (lambda ()
                       (unless port (set! port (open-file-input-port "big.bin")))
                       (get-bytevector-some port)))))
  ```
- The response of a reader can also be streamed.

## Streaming with a length

When you know the length of the body but do not want the whole body in
memory, as with a file, pass the length and a producer to `sized-body`:

```scheme
;; a 1 MiB file, 64 KiB a piece: its port opens on the first call and
;; closes after its last byte
(serve
 (lambda (request)
   (let ((port #f) (left 1048576))
     (make-response 200 #f '()
                    (sized-body 1048576
                                (lambda ()
                                  (unless port (set! port (open-file-input-port "big.bin")))
                                  (let ((piece (get-bytevector-n port 65536)))
                                    (unless (eof-object? piece)
                                      (set! left (- left (bytevector-length piece))))
                                    (when (or (eof-object? piece) (= left 0))
                                      (close-port port))
                                    piece)))))))
```

[file-server.sps](../examples/file-server.sps) takes the length from the file.

- The server sends `Content-Length` instead of chunks. The client sees the
  size, a `HEAD` request also receives the length, and an HTTP/1.0 client
  that asked to keep its connection keeps the connection.
- The producer is called in the same way as in the previous section: as fast
  as the client reads, and on a coroutine under `awaiting`.
- After the length is sent, the server stops calling the producer. The
  server never asks for the eof object. So close a port when you have read
  its last byte. Also close the port from a `request-on-done!` procedure,
  for a client that leaves first, as
  [file-server.sps](../examples/file-server.sps) does.
- If the producer returns more than the length, the piece that would exceed
  the length is not sent. If the producer ends early, the body ends at that
  point. In both cases the client sees that the body is cut short. The
  server logs `body-length-mismatch`, followed by the length and the number
  of bytes that the producer returned, and closes the connection after what
  it sent. The server does not log a producer that stops early because its
  client has closed.
- A length of 0 is an empty body, and the producer is never called. A
  `HEAD`, a `204` or a `304` also never calls the producer.

## Sending a file

The simplest way to send a small file is to read the whole file. For a big
file, use a sized body: the size of the file and a producer that opens the
file on the first call. In both cases the client receives the
`Content-Length`, so a browser can show progress.
[file-server.sps](../examples/file-server.sps) reads files of up to 1 MiB
whole and streams bigger files.
