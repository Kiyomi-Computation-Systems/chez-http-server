# chez-http-server

An HTTP/1.1 server for [Chez Scheme](https://cisco.github.io/ChezScheme/),
built on [libuv](https://libuv.org), the event loop under Node.js.

You write a *handler*. A handler is a procedure that takes a request and
returns a response. The server does everything else. The server reads
requests from the network, checks the requests, calls your handler, and
writes your answer. The server also keeps connections alive, closes the
connections that stall, and shuts down cleanly when asked.

💡 These pages are Markdown files in the [docs](../docs) directory of the
repository.

## A first example

```scheme
(import (rnrs) (http-server))

(serve
 (lambda (request)
   (make-response 200 #f '()
                  (string->utf8
                   (string-append "You asked for " (request-path request) "\n")))))
```

Save the program as `hello.sps`, start it with `make run PROGRAM=hello.sps`,
and send a request:

```text
$ curl http://127.0.0.1:8080/hello
You asked for /hello
```

Press Ctrl-C. The server finishes its current work and then stops.

## Five ideas to keep in mind

- **A handler is a procedure.** A handler takes a request and returns a
  response. There are no routes, middleware or classes to learn. Use `cond`
  on the path.
- **One request at a time per connection.** The next request on a connection
  waits until your handler has answered the current request. Other
  connections continue.
- **Your handler runs on the event loop.** Answer quickly. To wait for
  something (another request, a timer, a DNS lookup, or your own thread),
  answer with `awaiting`. The server then runs your code in a place where
  the code may wait.
- **Nothing is decoded for you.** You receive the path and the headers
  exactly as they arrived. For example, `/a%20b` stays `/a%20b`. Bodies
  arrive as bytes.
- **Everything is bounded.** Every timeout and size limit has a safe
  default, and you can change each default with an environment variable. A
  client cannot make the server wait forever or use unlimited memory.

## What it is not

The server speaks HTTP/1.1 and HTTP/1.0 over plain TCP. For TLS (`https://`)
and HTTP/2, put the server behind a proxy such as Caddy or nginx (see
[Deploying](deploying.md)). For WebSockets, use
[chez-websocket](https://github.com/Kiyomi-Computation-Systems/chez-websocket),
which is built on the upgrades of this server.

## Read next

- [Installing](installing.md): what you need, how to build, and how to use
  the server from your own project, from a checkout or with Akku.
- [Quickstart](quickstart.md): a first server, step by step.
- [Examples](examples.md): small servers to copy from, including a file
  server like `python3 -m http.server`.
- [Handlers](handlers.md): reading a request and answering it.
- [Bodies and streaming](bodies.md): reading uploads and streaming downloads.
- [Waiting](waiting.md): handlers that wait for events, times and lookups.
- [Upgrades](upgrades.md): taking over a connection for another protocol.
- [Testing handlers](testing.md): running a handler, including its waits,
  against a scripted client, with no socket and with a clock that your test
  controls.
- [Requests](requests.md): which requests the server accepts, and which
  requests the server refuses before your handler runs.
- [Responses](responses.md): what the server adds to your response, and
  the responses that the server writes itself.
- [Connections](connections.md): keep-alive, slow clients, closing and
  shutting down.
- [Configuration](configuration.md): every setting and its default.
- [Deploying](deploying.md): running the server in production, behind a
  proxy.
- [How it works](how-it-works.md): the design, from the event loop to your
  handler.
- [Performance](performance.md): the cost of the server in time and memory.
- [API reference](reference.md): every exported name, one entry each.
- [Building and testing](building.md): working on the server itself, on
  your machine, in Docker or with Guix.
