# How it works

This page describes the server from the socket to your handler. Read this
page when you want to know why the server behaves as it does, or when you
want to work on the server.

## Overview

```text
 socket ──bytes──▶ shell ──feed──▶ parser ──callbacks──▶ core
   ▲                 ▲                                    │
   │                 └──────────── actions ◀──────────────┘
   └──writes─────────┘       (write, call the handler, close, ...)
```

The server has two parts. This pattern is called *functional core,
imperative shell*:

- **The core** decides. The core is pure Scheme: it has no sockets, no clock
  and no I/O. The core takes an *event* ("these bytes arrived", "a write
  finished", "a tick passed") and returns a list of *actions* ("write these
  bytes", "call the handler", "close"). Every rule of HTTP that the server
  enforces is in the core.
- **The shell** acts. The shell turns libuv callbacks into events, passes
  the events to the core, and performs the actions that the core returns.

The core never uses the network. So the tests can send any events to the
core directly, byte by byte, and check every rule without a socket.

## One connection is a state machine

Each connection is a small record and a state, such as `idle`, `head`,
`body`, `handling`, `responding` or `lingering`. `conn-step` takes the state
and an event and returns the new state and the actions. The test suite
contains the whole table of states and transitions as data, and checks every
row separately.

The state is updated in place and is not copied, so a request costs little
memory. The core allocates about 1.8 KB for a GET from curl and 3.3 KB for
a GET from a browser. The whole server allocates about 5 KB for each GET
([Performance](performance.md)).

## Parsing

The bytes go to [chez-httparse](https://github.com/Kiyomi-Computation-Systems/chez-httparse),
an HTTP/1 parser. The parser is generated from the same description as
llhttp, the parser of Node.js, and is checked against the tests of llhttp.
The parser calls back for each part that it finds: the method, a part of the
URL, a header name, a part of the body. The core keeps these parts as
positions in the read buffer, not as copies. The core makes a string only
when your handler asks for one.

The core also checks what the parser accepts: the request-target against
the forms of RFC 9112, with
[uriparse](https://github.com/Kiyomi-Computation-Systems/uriparse); the
`Host` header; and the framing of the body. A request that the core refuses
receives its response from the core, and your handler never runs.

## The event loop

[chez-libuv](https://github.com/Kiyomi-Computation-Systems/chez-libuv) is
the binding to libuv, the event loop that Node.js uses. One loop, on one
thread, serves every connection. When a socket has bytes, libuv calls back,
the shell feeds the parser, the core returns actions, and the shell performs
the actions.

Your handler is called after the libuv callbacks for that turn have run, not
inside the callbacks. This order makes it possible for a handler to wait.

## Handlers that wait

When a handler answers `(awaiting thunk)`, the server runs the thunk on a
*coroutine*. A coroutine is a computation that can stop in the middle and
resume later. The coroutines are built on the `call/cc` of Chez. When the
thunk calls `await`, `sleep-ms` or `resolve`, the coroutine *parks*, and the
loop continues to serve other connections. When the event arrives, the
coroutine becomes ready, and the scheduler resumes the coroutine between two
turns of libuv. A parked handler uses less than 1 KB.

A handler that waits with `await-outside` is woken by another thread. The
`resume` call of that thread puts the value in a locked inbox and wakes the
loop through a libuv async handle. On the thread of the loop, the callback
of the handle empties the inbox and makes each coroutine ready.

## Timers

The server has one timer, which fires every `CHEZ_HTTP_TICK_MS` (250 ms).
The deadline of each connection (idle, header, body, write, linger) is in a
*timing wheel*. A timing wheel is a set of buckets, and each bucket is one
tick wide. So arming, moving and clearing a deadline costs nothing and
allocates nothing, and each tick looks only at the buckets that are due. For
this reason, a timeout acts up to one tick late, and never early.

## Writing

Your response becomes a list of parts: first the status line and the
headers, which the serializer writes, and then your body, which is copied
once. The server gathers the small writes of one turn into one write, so a
stream of small pieces costs few system calls. The server asks a streamed
body for the next piece only while the client reads fast enough (the write
water marks). So a slow client costs a bounded amount of memory.

## Shutting down

The listener has its own small pure core, `server-step`. `server-step`
accepts or refuses each connection that arrives. On a signal, `server-step`
tells every connection to finish. At the drain deadline, `server-step`
closes the connections that are still open. `serve` returns when the last
connection has closed.

## How it is tested

Every rule is checked from outside, against an oracle that is not the server:

- the request fixtures of llhttp and the connection streams of libhtp,
  vendored with their checksums, and fed with every way to split the bytes
  into reads;
- the strict-parsing tests of Kestrel, Apache httpd and lighttpd, the cases
  of AWS http-desync-guardian, and a set of request-smuggling vectors;
- real clients: curl, ApacheBench, vtest2 scripts, and an oha load test;
- the examples, each started as a separate process.

A check is kept only after it has been seen to fail when the code that it
guards is broken. [Building and testing](building.md) shows how to run the
checks.
