# Handlers

A handler is a procedure. The server calls the handler with each request
and sends what the handler returns to the client.

```scheme
(import (rnrs) (http-server))

(serve
 (lambda (request)
   (make-response 200 #f '()
                  (string->utf8 (string-append "You asked for " (request-path request) "\n")))))
```

`serve` listens on `127.0.0.1:8080` unless `CHEZ_HTTP_HOST` and
`CHEZ_HTTP_PORT` are set to other values ([Configuration](configuration.md)).
`serve` runs until the process receives `SIGTERM` or `SIGINT` (Ctrl-C). Then
`serve` finishes the requests in progress and returns
([Connections](connections.md)). `serve` writes one line to standard output
for each event, starting with `listening 127.0.0.1 8080`.

After `serve` has returned, Ctrl-C ends the process immediately. So in a
REPL, Ctrl-C then ends Chez also.

## Reading the request

For `GET /a/b?x=1 HTTP/1.1` with `Host: example.com`, sent from
`192.0.2.7` port `54321` to the server at `198.51.100.1` port `8080`:

| Call | Returns | In this example |
|:--|:--|:--|
| `(request-method r)` | the method, a symbol | `GET` |
| `(request-path r)` | the path | `"/a/b"` |
| `(request-query r)` | the text after the first `?`, or `#f` when there is no `?` | `"x=1"` |
| `(request-header r "host")` | the first header with that name, or `#f` | `"example.com"` |
| `(request-header-values r "host")` | every header with that name, in order; `'()` when there is none | `("example.com")` |
| `(request-header-list r)` | every header, in order, as `(name . value)` | `(("Host" . "example.com"))` |
| `(request-host r)` | the site that the request is for | `"example.com"` |
| `(request-http-major r)` | the first number of the version | `1` |
| `(request-http-minor r)` | the second number of the version | `1` |
| `(request-has-body? r)` | whether a body follows the head | `#f` |
| `(request-remote-address r)` | the address of the other end of the connection, or `#f` | `"192.0.2.7"` |
| `(request-remote-port r)` | the port of the other end, or `#f` | `54321` |
| `(request-local-address r)` | the address that the connection arrived on, or `#f` | `"198.51.100.1"` |
| `(request-local-port r)` | the port that the connection arrived on, or `#f` | `8080` |

- The method is one of the 36 methods that the parser knows, in capital
  letters: `GET`, `POST`, `PUT`, the WebDAV methods and others. A request
  with any other method, such as `get` or `FOO`, receives `400 Bad Request`
  before your handler runs.
- Header names match in any case: `"content-type"` finds `Content-Type`.
  `request-header-list` returns each name as the client sent it, so fold the
  case of a name before you compare it.
- A list header such as `Connection` may arrive as several headers with the
  same name. `request-header` returns the first one. `request-header-values`
  returns all of them. `request-header-list` returns each one as a separate
  pair.
- `request-header-list` returns every header as the client sent it. This
  includes the headers that apply only to this connection, such as
  `Connection` and `Transfer-Encoding` (RFC 9110 §7.6.1). A proxy removes
  those headers before the proxy passes the other headers on. A proxy also
  sets its own `Content-Length` or `Transfer-Encoding` on the body that it
  sends.
- The spaces around the value of a header are not part of the value.
- Nothing is decoded: for `/a%20b` the path is `"/a%20b"`. Decode the path
  yourself if you need to ([Requests](requests.md)).
- Each byte is one character (Latin-1), so you can get every byte back as it
  was sent. To read UTF-8 text, convert the string back into bytes with a
  Latin-1 transcoder, and decode those bytes.
- A proxy puts the site in the target: `GET http://example.com/a`. In that
  case the path is `"/a"` and the host is `"example.com"`, and the `Host`
  header does not matter (RFC 9112). For an empty path, as in
  `GET http://example.com`, the path is `"/"`.
- `OPTIONS *` has the path `"*"`, and `CONNECT example.com:443` has the path
  `""`.
- With an empty `Host:`, or with no `Host` header (HTTP/1.0), the host is
  `""`.
- The version is the version that the request states. For `HTTP/1.2` the
  numbers are `1` and `2`, although the server responds to that request as
  HTTP/1.1. The first number is always `1`, because the server refuses any
  other version before your handler runs
  ([Connections](connections.md#versions)).
- A body follows when the request is chunked or has a `Content-Length`
  above 0. `request-has-body?` returns what the server itself decided. So
  `Content-Length: 00` means no body, and a chunked body counts as a body
  even when the chunked body is empty. Answer with a reader to read the body
  ([Bodies and streaming](bodies.md)).
- The addresses belong to the connection, not to the request. The server
  reads the addresses once, when it accepts the connection, so every request
  on that connection returns the same addresses. An address or a port is
  `#f` when the server cannot determine it, for example when the client
  reset the connection before the server read the address.
- An address is text: `"192.0.2.7"`, `"::1"`. A server that listens on `::`
  also accepts IPv4 clients. The server then reads the addresses of those
  clients, and its own address on those connections, in the form
  `"::ffff:192.0.2.7"`.
- Behind a proxy, the other end of the connection is the proxy
  ([Deploying](deploying.md#behind-a-proxy)).

Each call makes its string when you call it, so a handler pays only for what
the handler reads. `request-has-body?` makes nothing, because the server
decides the result once.

### Keep strings, not the request

A request keeps the bytes that it arrived in, up to
`CHEZ_HTTP_READ_BUFFER_SIZE` (16 KiB). To keep something for later, keep the
strings that you read, not the request. A request that you keep also keeps
its bytes.

## Answering

`(make-response status reason headers body)`:

- `status`: a number from 200 to 599;
- `reason`: a bytevector, such as `(string->utf8 "OK")`, or `#f` for the
  usual phrase;
- `headers`: a list of `(name . value)` pairs of bytevectors;
- `body`: a bytevector, `#f` for no body, a producer that streams the body,
  or a `sized-body` that streams the body with its length
  ([Bodies and streaming](bodies.md)).

A handler can answer with three other things instead of a response:

| Answer | When | Page |
|:--|:--|:--|
| a reader, from `read-body` or `read-whole-body` | to read the body of the request | [Bodies and streaming](bodies.md) |
| `(awaiting thunk)` | to wait for something, or to read the body as it arrives, before the handler answers | [Waiting](waiting.md) |
| `(switch-protocols headers take-over)` | to take the connection for another protocol | [Upgrades](upgrades.md) |

[Responses](responses.md) describes what the server adds to your response,
such as `Date` and `Content-Length`, and what the server refuses to send. If
your handler raises, the client receives `500 Internal Server Error` and the
server logs `handler-failed`.

## When the response is done

Returning a response does not tell you that the response reached the client.
To learn the result, register a procedure with
`(request-on-done! request proc)`. The server calls the procedure once, when
the response is done, with the way that the response ended:

| `proc` receives | When |
|:--|:--|
| `written` | every write of your response completed |
| `client-closed` | the client closed or reset the connection before your response was written, or a write to the connection failed |
| `failed` | the server ended the response: your code raised (a `500`, or a stream cut short), the server sent its own status instead of yours (a body too big or too slow), or a write timed out |

```scheme
;; log each request's path, how it ended, and how long it took
(lambda (request)
  (let ((start (real-time)))
    (request-on-done! request
                      (lambda (how)
                        (display (list (request-path request) how (- (real-time) start)))
                        (newline)))
    (make-response 200 #f '() (string->utf8 "hello\n"))))
```

`real-time` is a Chez procedure, from `(chezscheme)`.

- Any code that has the request may register: the handler, its reader, its
  producer, or a thunk that the handler waits in. You may register any
  number of procedures. The server calls the newest procedure first, so a
  middleware that registers first is called last.
- The server calls the procedures immediately after the response ends, after
  the current turn of the event loop is over, in the same way as the server
  calls handlers. Like a handler, a procedure must be quick, and a procedure
  cannot wait. On a kept-alive connection the procedures run before the
  handler of the next request. For an upgrade, the procedures run before
  your taker.
- Your code can still be running when the response ends, for example a
  reader or a producer that waits ([Waiting](waiting.md)). In that case the
  server calls the procedures after that code stops. So nothing that the
  procedures close is still in use.
- A client that only half-closes its connection still reads. So the response
  to that client is written, and `proc` receives `written`.
- If a procedure raises, the server logs `on-done-failed`, still calls the
  other procedures, and continues.
- A procedure that is registered after the response is done is called
  immediately, inside the code that registers it. So each procedure is
  called exactly once. If that procedure raises, the code that registered it
  raises.
- The server refuses some requests before your handler runs, such as a
  request with a malformed head. Such a request never reaches your code, so
  no procedure is called for it.

## Testing a handler

`(http-server testing)` runs your handler on requests that your test writes
as bytes, and reads what a client would read. See
[Testing handlers](testing.md).

## Keep it quick

Your handler runs on the event loop of the server. While the handler runs,
the server serves no other connection. Do quick work directly in the
handler: build a page, read a small file. To wait for something, such as
another request, a timer or a DNS lookup, answer with `awaiting`
([Waiting](waiting.md)). Work that can only block, such as a database query
through a C library, belongs on your own thread. A handler waits for that
thread with `await-outside`.

## When the server will not start

A malformed setting, such as `CHEZ_HTTP_PORT=http` or a `CHEZ_HTTP_HOST`
that is not an IP address, stops `serve` before the server listens. `serve`
raises an `&http-server-config-error` that identifies the variable.
`http-server-config-error?` checks for that condition.

`serve` also takes the environment as an optional second argument: a
procedure that takes the name of a variable and returns its value or `#f`.
A program can use this argument to take settings from its command line, as
[file-server.sps](../examples/file-server.sps) does:

```scheme
(serve handler
       (lambda (name)
         (if (string=? name "CHEZ_HTTP_PORT") "8000" (getenv name))))
```

`getenv` in this example is a Chez procedure, from `(chezscheme)`.
