# Connections

This page describes a connection from its first byte to its close: how
requests take turns, which versions are served, what happens to a slow
client, and how the server shuts down.

## One request at a time

A client can send many requests over one connection. The server responds to
the requests in order, one at a time:

1. The server reads a request.
2. While your handler runs, the server reads only to notice that the client
   leaves. If the next request arrives during that time, the server keeps
   the request for later and stops reading.
3. The server writes your response.
4. The server continues to read, starting with any bytes that the client
   already sent.

A client may send several requests without waiting for the responses
(pipelining). The server still responds to these requests one at a time, in
the order in which they were sent.

After a response is done, the server calls every procedure that the code of
that request registered with `request-on-done!`. The server does this before
it calls the handler of the next request
([Handlers](handlers.md#when-the-response-is-done)).

If the client closes the connection while your handler runs, a handler that
waits is told ([Waiting](waiting.md)). A client that sent more requests
before it closed still receives every response, and then the connection
closes.

After a request that asks to close the connection (`Connection: close`, or
HTTP/1.0 without `Connection: keep-alive`), the server writes the response
and closes the connection. The server ignores anything that the client sent
after that request.

## Versions

- **HTTP/1.1 and HTTP/1.0** are served. An HTTP/1.0 request that uses
  `Transfer-Encoding` receives `400 Bad Request`, and the connection closes.
  HTTP/1.0 has no `Transfer-Encoding`, so the end of such a body cannot be
  trusted.
- **A later 1.x**, such as `HTTP/1.2`, is served as HTTP/1.1. Your handler
  still reads the version that the client sent: `request-http-minor` returns
  `2`.
- **The opening line of HTTP/2** (`PRI * HTTP/2.0`) receives `505 HTTP
  Version Not Supported`. Any version that is not 1.x also receives `505`:
  HTTP/0.9 (a request line with no version, such as `GET /`), `HTTP/2.0` or
  `HTTP/3.0`. The connection closes after the response.
- **A version that the server cannot read**, such as `HTTP/1.x`, receives
  `400 Bad Request`.

For HTTP/2 and HTTP/3, run a proxy in front of the server
([Deploying](deploying.md)).

## Switching protocols

A request can ask to switch the connection to another protocol: a WebSocket
handshake (`Connection: upgrade` with `Upgrade: websocket`), `Upgrade: h2c`,
or the `CONNECT host:port` of a proxy. Your handler can accept an HTTP/1.1
upgrade that has no body, and then speak the new protocol itself
([Upgrades](upgrades.md)). Otherwise the server handles such a request like
any other request, and then closes the connection. The server ignores
anything that the client sent after that request.

## Clients that stall

The server stops waiting for a client that stalls:

- the server closes a kept-alive connection that has no new request for
  `CHEZ_HTTP_IDLE_TIMEOUT` (75 s);
- a request whose headers take longer than `CHEZ_HTTP_READ_HEADER_TIMEOUT`,
  or whose body pauses longer than `CHEZ_HTTP_BODY_INACTIVITY_TIMEOUT` (60 s
  each), receives `408 Request Timeout`, and the connection closes;
- the server closes a client that stops reading, after a write has waited
  `CHEZ_HTTP_WRITE_TIMEOUT` (60 s). The server sends no response, because
  nothing more can be written to that client.

A client that sends `Expect: 100-continue` waits for `100 Continue` before
the client sends its body. The server sends `100 Continue` when your handler
starts to read the body ([Bodies and streaming](bodies.md)), and the body
timeout starts at that moment.

## How the server closes a connection

When the server closes a connection after a response, the server closes the
connection gently:

1. The server tells the client that the server has finished writing.
2. The server continues to read, and discards whatever the client still
   sends.
3. The server closes when the client also closes, or when
   `CHEZ_HTTP_LINGER_TIMEOUT` (30 s) has passed.

If the server closed immediately while the client was still sending, the
operating system would reset the connection. A client that is still
uploading would then see an error instead of the response, and the end of a
long response could be lost.

A connection that a taker has taken (a WebSocket, for example) closes in the
same way when the taker calls `transport-close!`, so the client reads the
final bytes of the taker. From that call on, a write that the close waits
for also has `CHEZ_HTTP_WRITE_TIMEOUT`.

## When the server shuts down

Send the process `SIGTERM` (which Docker, Kubernetes and systemd send) or
`SIGINT` (Ctrl-C), and the server *drains*:

1. The server stops accepting connections.
2. The server closes idle keep-alive connections immediately. A client opens
   a new connection when the client next needs one.
3. The server finishes each request that is in progress. If the response has
   not started yet, the response contains `Connection: close`. The
   connection then closes gently, as described above.
4. The server tells each connection that a handler took (an upgrade) to
   finish, through the drain callback of the taker, and waits for the
   connection to close.
5. After `CHEZ_HTTP_DRAIN_TIMEOUT` (10 s) the server immediately closes
   every connection that is still open.
6. When no connection is left, `serve` returns `'shutdown`.

The server logs `draining` with the connections that it waits for,
`drain-timeout` if step 5 closed any connection, and `stopped` at the end. A
second signal changes nothing. The server watches for both signals before
it logs `listening`, so a signal that is sent at the moment when that line
appears also drains the server. If the listener fails, the server logs
`listener-failed` with the error, and drains in the same way. `serve` then
returns `(listener-failed errno)`. So a program can exit with a failure, and
the supervisor of the program can start it again
([Deploying](deploying.md)).

On Linux and macOS, libuv does not report a listener that stops accepting,
so the server watches for this case. If a connection waits on the listener
while `CHEZ_HTTP_LISTENER_WATCH_TURNS` turns of the loop pass twice with no
accepted connection, the server tries one accept itself. An error from that
accept is the failure of the listener, with three exceptions: the error only
reports that no connection waits, that the call was interrupted, or that the
process has no free file descriptors. An error that belongs to that one
connection, such as a refusal by a firewall, is a failure only when it
happens twice in a row. An idle server is not woken for this check. If that
accept does accept a connection, the server closes the connection and logs
`listener-probe-accepted`.
