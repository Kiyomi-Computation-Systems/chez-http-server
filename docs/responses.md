# Responses

Your handler returns a response: a status, a reason phrase, headers, and a
body. The body is a bytevector, `#f` for no body, a producer that streams
the body, or a sized body, which is a producer with its length
([Bodies and streaming](bodies.md)). The server adds the other parts:

- the reason phrase (`OK`, `Not Found`, ...) when you pass `#f`;
- `Content-Length`, counted from your body, or the length of a sized body;
- for the body of a producer, `Transfer-Encoding: chunked` to an HTTP/1.1
  client. An HTTP/1.0 client receives no length, and the connection then
  closes after the response;
- `Connection: close` when the connection closes after this response, and
  `Connection: keep-alive` to an HTTP/1.0 client that asked to keep the
  connection open;
- `Date`, unless you set your own.

To close the connection after your response, add `Connection: close`.

## Bodies that are not sent

A client reads no body in these responses, so the server sends no body,
even if your response has one:

| Response | What the server sends |
|:--|:--|
| to a `HEAD` request | the `Content-Length` of your body, no body |
| `204 No Content` | no `Content-Length`, no body |
| `304 Not Modified` | no `Content-Length`, no body |
| a `2xx` to a `CONNECT` | no `Content-Length`, no body |

For a `HEAD` request, use the body that a `GET` would receive, as a
bytevector or a sized body. The client then learns the length of the body.
If you use `#f` or a producer, no length is sent. When the server sends no
body, the server never calls a producer, including the producer of a sized
body.

## What the server replaces with 500

The server does not write a response that could confuse the client. The
server responds with `500 Internal Server Error` instead, logs the reason,
and closes the connection. This applies to:

- a status outside 200–599 (a `1xx` is never a final response);
- a reason phrase that is not a bytevector, or that has a control character;
- a header name with a character that a header name cannot have, such as a
  space or a colon, or a header value with a control character (a CR or LF
  could split your response in two);
- a `Content-Length` or `Transfer-Encoding` header, because the server
  writes those headers;
- a `Connection` header other than `close`;
- a body that is not a bytevector, a producer, a sized body or `#f`, or an
  answer that is not a response, a reader, `awaiting` or a switch
  ([Handlers](handlers.md)).

## Responses that the server writes itself

Some requests never reach your handler. The server writes the response to
these requests itself, with no body, and then closes the connection. The
server closes the connection because it cannot safely read what the client
sends after such a request.

| Response | When |
|:--|:--|
| `301 Moved Permanently` | brackets or pipes in a GET or HEAD target ([Requests](requests.md)) |
| `400 Bad Request` | a request, target or `Host` the server cannot accept; more than 4 bytes of empty lines (two CRLFs) before a request line, or more than one space between the parts of the request line; or a chunk size of more than 16 hex digits |
| `408 Request Timeout` | the headers took longer than `CHEZ_HTTP_READ_HEADER_TIMEOUT`, or the body paused longer than `CHEZ_HTTP_BODY_INACTIVITY_TIMEOUT` |
| `413 Content Too Large` | a body over `CHEZ_HTTP_MAX_BODY_BYTES`, or over a `read-whole-body` limit, or the extensions of a chunked body over 16 KiB |
| `414 URI Too Long` | a target over `CHEZ_HTTP_MAX_TARGET_BYTES` |
| `431 Request Header Fields Too Large` | headers, or the trailers of a chunked body, over one of the four header limits |
| `500 Internal Server Error` | your handler raised, or returned an answer that is listed above |
| `501 Not Implemented` | another coding before `chunked`, as in `Transfer-Encoding: gzip, chunked` |
| `505 HTTP Version Not Supported` | the opening line of HTTP/2, `PRI * HTTP/2.0`, or a version that is not 1.x: HTTP/0.9 (`GET /` with no version) or `HTTP/2.0` |

The server logs each of these responses, except the `301` and the `500`, as
one line. The line contains what refused the request and the address of the
client that sent the request (`-` if the address is unknown):

```text
request-refused 400 invalid-host 127.0.0.1
request-refused 400 invalid-header-token 127.0.0.1
```

For a malformed request, the line contains the error of the parser. A `500`
is logged as `handler-failed` or `invalid-response` instead.

When a request breaks more than one rule, the rule that the bytes of the
request break first decides the response. The way that the bytes arrived
does not matter. For example, a target that is over its limit and then has
a byte that no target may contain receives `414`, not `400`.

[Configuration](configuration.md) lists the limits.
