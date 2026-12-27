# Configuration

Every setting comes from an environment variable, as the
[twelve-factor app](https://12factor.net/config) recommends. The address
where the server listens, and every limit in the tables below, has a default
that you can override. A few protocol limits are fixed. The sections below
state which limits are fixed.

- Timeouts are in whole **seconds**. The tick is in milliseconds. Sizes and
  counts are in their own unit.
- A number is written with the digits `0` to `9` and nothing else: `0080` is
  80, but `-1`, `+80`, `#x50`, `80.0` and `160/2` are malformed.
- A variable that is unset or empty keeps the default.
- A malformed value is refused, not ignored. `serve` raises an
  `&http-server-config-error` that identifies the variable, before the
  server listens.

## Where the server listens

| Variable | Default | What it sets |
|:--|:--|:--|
| `CHEZ_HTTP_HOST` | `127.0.0.1` | the IP address to listen on |
| `CHEZ_HTTP_PORT` | `8080` | the port, 0 to 65535; `0` uses any free port |

By default the server listens on this machine only, so nothing outside the
machine can reach the server until you change the setting. In a container,
set `CHEZ_HTTP_HOST=0.0.0.0` (or `::` for both IPv6 and IPv4). The host must
be an IP address: a name such as `localhost` is refused. Platforms that set
`PORT` (Heroku, Cloud Run, Render, Fly) need you to pass it on:
`CHEZ_HTTP_PORT=$PORT`. The first log line of the server shows where the
server listens, with the port that it received: `listening 127.0.0.1 8080`.

## Limits

| Variable | Default | What it limits |
|:--|:--|:--|
| `CHEZ_HTTP_READ_HEADER_TIMEOUT` | 60 s | time to receive the whole request head |
| `CHEZ_HTTP_IDLE_TIMEOUT` | 75 s | keep-alive idle time between requests |
| `CHEZ_HTTP_BODY_INACTIVITY_TIMEOUT` | 60 s | longest gap between body reads |
| `CHEZ_HTTP_LINGER_TIMEOUT` | 30 s | how long a close waits for the client |
| `CHEZ_HTTP_WRITE_TIMEOUT` | 60 s | time for each write to complete |
| `CHEZ_HTTP_DRAIN_TIMEOUT` | 10 s | time that a shutdown allows connections to end |
| `CHEZ_HTTP_TICK_MS` | 250 ms | how often deadlines are checked |
| `CHEZ_HTTP_MAX_HEADER_BYTES` | 16384 | all header names and values together |
| `CHEZ_HTTP_MAX_HEADER_COUNT` | 100 | number of headers |
| `CHEZ_HTTP_MAX_HEADER_FIELD_BYTES` | 8192 | one header name |
| `CHEZ_HTTP_MAX_HEADER_VALUE_BYTES` | 8192 | one header value |
| `CHEZ_HTTP_MAX_TARGET_BYTES` | 8192 | size of the request-target |
| `CHEZ_HTTP_MAX_BODY_BYTES` | unbounded | every request body (`unbounded`: none) |
| `CHEZ_HTTP_READ_BUFFER_SIZE` | 16384 | per-connection read buffer |
| `CHEZ_HTTP_MAX_CONNECTIONS` | 10000 | connections open at the same time |
| `CHEZ_HTTP_BACKLOG` | 511 | connections waiting to be accepted |
| `CHEZ_HTTP_REQUIRE_HOST` | true | HTTP/1.1 requests must send `Host` |
| `CHEZ_HTTP_WRITE_HIGH_WATER` | 262144 | bytes unsent before a stream waits |
| `CHEZ_HTTP_WRITE_LOW_WATER` | 65536 | bytes unsent when the stream continues |
| `CHEZ_HTTP_LISTENER_WATCH_TURNS` | 1024 | loop turns with no new connection before the listener is checked |

These are bounded defaults in the style of nginx: every wait and every
buffer has an end.

### Timeouts

[Connections](connections.md) describes what happens to a client that
exceeds a timeout, and to the connections that are still open at a shutdown.

`CHEZ_HTTP_TICK_MS` is the only duration in **milliseconds**, because its
default, 250 ms, cannot be written in whole seconds. The value must be from
1 to 1000. The server checks deadlines once in each tick. So a timeout acts
at most one tick, and therefore at most one second, after the timeout
passes.

### Sizes

- A request that exceeds any of the four header limits receives `431`. A
  request whose target exceeds its limit receives `414`. A request whose
  body exceeds `CHEZ_HTTP_MAX_BODY_BYTES` receives `413`. In every case the
  connection closes.
- `read-whole-body` has its own limit, 1 MiB unless you pass another limit
  ([Bodies and streaming](bodies.md)).
- The limit of a header value, and the limit of the header section, also
  count the spaces or tabs before the value. In `Accept: */*` the value is
  4 bytes: the space and `*/*`.
- A chunked body can carry headers after its last chunk (trailers). The
  trailers are subject to the same four header limits, counted separately
  from the headers. Trailers that exceed a limit receive `431`.
- **Fixed:** a chunk can carry extensions after its size (`5;name=value`).
  The extensions of one body may total 16 KiB. A body with more receives
  `413`. A chunk size may have 16 hex digits, including leading zeros. A
  chunk size with more receives `400`.
- **Fixed:** before a request line the server skips up to 4 bytes of empty
  lines (two CRLFs). Between the parts of the request line the server
  accepts one space each. More of either receives `400`.

[Requests](requests.md) describes the other rules for a target.

### Connections

- A connection that arrives while `CHEZ_HTTP_MAX_CONNECTIONS` connections
  are open is closed immediately. The server logs the first refusal
  (`refusing`). When a connection is accepted again, or when the server
  stops, the server logs the number of refused connections (`refused`). So
  there are two lines, however many connections are refused.
- Each open connection uses a file descriptor, so set the open-file limit of
  the process (`ulimit -n`) above `CHEZ_HTTP_MAX_CONNECTIONS`. A server that
  has no free descriptors closes new connections immediately, without a log
  line.
- Each idle connection uses about 17 KiB of memory. Most of that memory is
  the read buffer of the connection (`CHEZ_HTTP_READ_BUFFER_SIZE`, 16 KiB).
  So 10,000 open connections use about 170 MB
  ([Performance](performance.md)).
- `CHEZ_HTTP_BACKLOG` is the number of connections that the kernel keeps
  waiting for the server to accept them, at most 2147483647. The kernel may
  apply a lower limit (`somaxconn`).
- `CHEZ_HTTP_REQUIRE_HOST` is `true` or `false`, and nothing else. With
  `false`, the server serves an HTTP/1.1 request that has no `Host`, and
  does not respond with `400`. The other `Host` rules always apply
  ([Requests](requests.md)).

### Streaming

The two water marks limit a streamed response
([Bodies and streaming](bodies.md)). The server asks the producer for the
next piece only while at most `CHEZ_HTTP_WRITE_HIGH_WATER` bytes are written
and not yet taken by the client. Above that amount, the server waits until
at most `CHEZ_HTTP_WRITE_LOW_WATER` bytes are written and not yet taken. The
server also waits when 64 pieces are outstanding, until 16 pieces are
outstanding. Each piece costs the server work whatever its size, and the
count limits that work. Those two counts are fixed. A low water mark above
the high water mark is refused at startup.

## Configuring from code

`serve` reads the environment of the process by default. The optional second
argument of `serve` replaces the environment: a procedure that takes the
name of a variable and returns its value, or `#f` for unset
([Handlers](handlers.md#when-the-server-will-not-start)).

The limits are in the pure library `(http-server limits)`. The shell reads
the environment once and passes the values to the core. For this reason the
tests can exercise every limit without any environment.
