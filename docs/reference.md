# API reference

This page has one entry for everything that `(http-server)` exports. At the
end, this page has one entry for everything that `(http-server testing)`
exports, for testing a handler. Types are written in the style of Typed
Racket: `Nat` is an exact non-negative integer, `[x]` is an optional
argument, and `(U a b)` is either of the two.

```scheme
(import (rnrs) (http-server))
```

Shared types:

```text
Headers  = (Listof (Pair Bytevector Bytevector))
Body     = (U Bytevector #f Producer SizedBody)
Producer = (-> (U Bytevector Eof))
Answer   = (U Response BodyReader Awaiting)
```

## The server

### serve

```text
serve : (Request -> (U Answer Switch)) [(String -> (U String #f))]
        -> (U 'shutdown (List 'listener-failed Symbol))
```

Starts the server with this handler and runs until the server has drained.
`serve` returns the reason for the stop: `'shutdown` after `SIGTERM` or
`SIGINT`, or `(listener-failed errno)` if the listener failed. The errno is
written as in the log, such as `EINVAL`. The optional second argument looks
up settings and replaces the environment of the process. `serve` raises
`&http-server-config-error` for a malformed setting. See
[Handlers](handlers.md), [Configuration](configuration.md) and, for how to
exit with the returned value, [Deploying](deploying.md).

### &http-server-error, http-server-error?

An `&error`: the condition type of the errors of the server itself.
`http-server-error? : Any -> Boolean`.

### &http-server-config-error, http-server-config-error?

An `&http-server-error`: a setting is malformed. `serve` raises this
condition before the server listens. The condition identifies the variable.
`http-server-config-error? : Any -> Boolean`.

## Reading a request

Every string that these procedures return, including header names, has one
character for each byte of the request (Latin-1), and is made at the time of
the call. The addresses and ports belong to the connection, not to the
request. Each is `#f` when the server cannot determine it. See
[Handlers](handlers.md#reading-the-request).

| Name | Type | Returns |
|:--|:--|:--|
| `request?` | `Any -> Boolean` | whether the value is a request |
| `request-method` | `Request -> Symbol` | the method, such as `GET` |
| `request-path` | `Request -> String` | the path, not decoded |
| `request-query` | `Request -> (U String #f)` | the text after the first `?`, or `#f` |
| `request-header` | `Request String -> (U String #f)` | the first header of that name, in any case |
| `request-header-values` | `Request String -> (Listof String)` | every header of that name, in order |
| `request-header-list` | `Request -> (Listof (Pair String String))` | every header, with its name as sent, in order |
| `request-host` | `Request -> String` | the host that the request is for, `""` if none |
| `request-http-major` | `Request -> Nat` | the first number of the version that the request states, always `1` |
| `request-http-minor` | `Request -> Nat` | the second number of the version: `2` for `HTTP/1.2`, which is served as HTTP/1.1 |
| `request-has-body?` | `Request -> Boolean` | whether a body follows the head: chunked, or a `Content-Length` above 0 |
| `request-remote-address` | `Request -> (U String #f)` | the address of the other end of the connection, such as `"192.0.2.7"` |
| `request-remote-port` | `Request -> (U Nat #f)` | the port of the other end |
| `request-local-address` | `Request -> (U String #f)` | the address that the connection arrived on |
| `request-local-port` | `Request -> (U Nat #f)` | the port that the connection arrived on |

## Reading a body

See [Bodies and streaming](bodies.md).

### read-body

```text
read-body : (Bytevector Nat Nat -> Any) (-> Response) -> BodyReader
```

A reader. The first procedure receives each piece of the body as
`bv[start, end)` as the piece arrives. The second procedure is called at the
end of the body and returns the response.

### read-whole-body

```text
read-whole-body : (Bytevector -> Response) [(U Nat #f)] -> BodyReader
```

A reader that collects the whole body, up to the limit (1 MiB by default),
and calls the procedure with the body. A request with a bigger body receives
`413`.

## Answering

### make-response

```text
make-response : Nat (U Bytevector #f) Headers Body -> Response
```

A response: status (200 to 599), reason phrase (`#f` for the usual phrase),
headers, body. See [Responses](responses.md).

### response?

`Any -> Boolean`.

### sized-body

```text
sized-body : Nat Producer -> SizedBody
```

A body of that many bytes, with its `Content-Length`. The producer makes the
body while the body is sent. See
[Bodies and streaming](bodies.md#streaming-with-a-length).

### request-on-done!

```text
request-on-done! : Request (Symbol -> Any) -> Void
```

Registers a procedure that the server calls once. The server calls it
immediately after the response to the request is done, or after the code of
the request that waits has stopped. The procedure receives `written`,
`client-closed` or `failed`. The procedures run in order, newest first. A procedure
that is registered after the response is done runs immediately, in the
caller. See [Handlers](handlers.md#when-the-response-is-done).

## Waiting

See [Waiting](waiting.md). The waits below work only inside a thunk that is
passed to `awaiting`, or inside a reader or a producer that the thunk
answers with.

| Name | Type | Effect |
|:--|:--|:--|
| `awaiting` | `(-> Answer) -> Awaiting` | an answer that runs the thunk in a place where the thunk may wait |
| `await` | `((Any -> Void) -> Any) -> Any` | passes a `resume` to `register`, waits for a call of `resume`, and returns the value that `resume` was called with |
| `await-outside` | `((Any -> Boolean) -> Any) -> Any` | like `await`, but any thread may call `resume`, and `resume` returns whether it posted the value |
| `sleep-ms` | `Nat -> Void` | waits that many milliseconds |
| `with-deadline` | `Nat (-> (Values Any ...)) -> (Values Any ...)` | runs the thunk; the waits of the thunk raise `&deadline-passed` after that many milliseconds |
| `resolve` | `String -> (Listof String)` | returns the addresses of the host, as strings |
| `next-body-piece` | `[(U Nat #f)] -> (U Bytevector Eof)` | returns the next piece of the body, or the eof object at the end of the body; the limit of the first call applies to every call. Works only in the `awaiting` thunk, before the thunk answers |
| `body-input-port` | `[(U Nat #f)] -> BinaryInputPort` | returns a port whose reads pull the body, with the given limit |

Conditions. Each condition is an `&error`:

| Name | Raised when | Check |
|:--|:--|:--|
| `&deadline-passed` | the deadline of a `with-deadline` passed during a wait | `deadline-passed? : Any -> Boolean` |
| `&client-closed` | the client closed or reset the connection | `client-closed? : Any -> Boolean` |
| `&resolve-error` | a name did not resolve | `resolve-error? : Any -> Boolean` |
| `&body-failed` | a pulled body failed: it exceeded a limit, was malformed, stalled, or had trailers that exceeded a header limit | `body-failed? : Any -> Boolean` |

`resolve-error-reason : ResolveError -> Symbol` returns the reason why a
lookup failed: `EAI_NONAME` and the other codes of the resolver, or
`invalid-name`.

`body-failed-reason : BodyFailed -> Symbol` returns the reason why a body
failed, such as `body-too-large`, `body-timeout` or `invalid-chunk-size`.
`body-failed-status : BodyFailed -> Nat` returns the status that the server
responds with if the condition propagates.

## Upgrades

See [Upgrades](upgrades.md).

### switch-protocols

```text
switch-protocols : Headers (Transport Bytevector -> Any) -> Switch
```

An answer that accepts an HTTP/1.1 upgrade. The server writes `101` with
these headers, and then calls the procedure with the transport and the bytes
that the server had already read after the request.

### The transport

| Name | Type |
|:--|:--|
| `transport?` | `Any -> Boolean` |
| `transport-write!` | `Transport Bytevector [Nat Nat] [(U #f ((U #f Symbol) -> Any))] -> Any` |
| `transport-read-start!` | `Transport (Bytevector Nat Nat -> Any) (Symbol -> Any) -> Any` |
| `transport-read-stop!` | `Transport -> Any` |
| `transport-close!` | `Transport -> Any` |
| `transport-abort!` | `Transport -> Any` |
| `transport-deadline!` | `Transport (U Nat #f) [(-> Any)] -> Any` |
| `transport-on-drain!` | `Transport (-> Any) -> Any` |
| `transport-on-close!` | `Transport (-> Any) -> Any` |

### make-transport

```text
make-transport : write read-start read-stop close deadline on-drain on-close [abort]
                 -> Transport
```

Your own transport, for testing a taker without a server. Each argument is
the procedure that the matching call above calls. Without `abort`,
`transport-abort!` on that transport is refused.

## Testing: `(http-server testing)`

A host that runs a handler for a scripted client, including the waits of the
handler, with no socket and with a clock that the test controls. Each call
that has an effect (a connect, a send, a close, a reset, an advance, a
lookup result or a stop of posts) runs everything that follows from the call
before the call returns. See [Testing handlers](testing.md).

```scheme
(import (rnrs) (http-server) (http-server testing))
```

### make-test-host

```text
make-test-host : (Request -> (U Answer Switch)) [(String -> (U String #f))] -> TestHost
```

A host for the handler that `serve` would receive, with its clock at 0 ms.
The optional second argument supplies the settings, like the second argument
of `serve`. Without it every setting has its default. Raises
`&http-server-config-error` for a malformed setting, as `serve` does before
the server listens. A `CHEZ_HTTP_HOST` that is not an IP address is not
refused. Only `serve` refuses such a value, when `serve` listens.

### The host

| Name | Type | Effect |
|:--|:--|:--|
| `test-host?` | `Any -> Boolean` | whether the value is a host |
| `test-host-connect!` | `TestHost -> TestClient` | returns a new client, connected now |
| `test-host-now` | `TestHost -> Nat` | the clock, in milliseconds |
| `test-host-advance!` | `TestHost Nat -> Void` | moves the clock forward, and fires each sleep, deadline and timeout at its time |
| `test-host-lookups` | `TestHost -> (Listof String)` | the names that `resolve` waits on, oldest first |
| `test-host-answer!` | `TestHost String (U (Listof String) Symbol) -> Void` | supplies the result of the oldest lookup of the name: its addresses, or the reason why it fails, such as `EAI_NONAME` |
| `test-host-posted` | `TestHost -> Nat` | the number of values that the `resume` of `await-outside` posted and that wait to be delivered |
| `test-host-stop-posts!` | `TestHost -> Void` | stops accepting posts, like a server that stops: after this call, each `resume` that was already provided returns `#f` |
| `test-host-log` | `TestHost -> (Listof (Pair Symbol (Listof Any)))` | what the server logged, in order, each entry as `(what . details)` |
| `test-host-waiting` | `TestHost -> (Listof TestClient)` | the clients whose handler still waits |

### The client

| Name | Type | Effect |
|:--|:--|:--|
| `test-client?` | `Any -> Boolean` | whether the value is a client |
| `test-client-send!` | `TestClient Bytevector -> Void` | sends the bytes exactly as they are on the connection |
| `test-client-close!` | `TestClient -> Void` | closes the side of the client |
| `test-client-reset!` | `TestClient -> Void` | resets the connection |
| `test-client-responses` | `TestClient -> (Listof TestResponse)` | the responses that the client read, in order |
| `test-client-received` | `TestClient -> Bytevector` | every byte that the client read |
| `test-client-connection-closed?` | `TestClient -> Boolean` | whether the server has ended the connection |
| `test-client-waiting?` | `TestClient -> Boolean` | whether the handler of the client still waits |

### A response read

| Name | Type | Returns |
|:--|:--|:--|
| `test-response?` | `Any -> Boolean` | whether the value is a response that a client read |
| `test-response-status` | `TestResponse -> Nat` | the status |
| `test-response-reason` | `TestResponse -> Bytevector` | the reason phrase |
| `test-response-headers` | `TestResponse -> Headers` | every header, in order |
| `test-response-header` | `TestResponse String -> (U Bytevector #f)` | the first header of that name, in any case, or `#f` |
| `test-response-body` | `TestResponse -> Bytevector` | the body, de-chunked |
| `test-response-bytes` | `TestResponse -> Bytevector` | the response as the client received it |
| `test-response-complete?` | `TestResponse -> Boolean` | whether the whole response has arrived |
