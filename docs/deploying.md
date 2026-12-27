# Deploying

The server speaks plain HTTP/1.1 and is designed to run behind a reverse
proxy that handles TLS and HTTP/2. This page describes the proxy, the
process around the server, and the settings that you may want to change.

## Behind a proxy

Run the server on `127.0.0.1`, and let the proxy accept the connections from
the internet:

```text
client ──https, HTTP/2──▶ proxy ──http, HTTP/1.1──▶ chez-http-server (127.0.0.1:8080)
```

[Caddy](https://caddyserver.com) obtains a certificate and proxies in two
lines:

```text
example.com {
	reverse_proxy 127.0.0.1:8080
}
```

With nginx, ask for HTTP/1.1 to the upstream so that connections are kept
alive. Pass upgrades on if your handler accepts upgrades:

```nginx
location / {
    proxy_pass http://127.0.0.1:8080;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header Upgrade $http_upgrade;     # for WebSockets
    proxy_set_header Connection $connection_upgrade;
}
```

(`$connection_upgrade` comes from the usual
`map $http_upgrade $connection_upgrade` block: `upgrade` when the client
asked for an upgrade, `""` otherwise.)

Things to know:

- **Speak HTTP/1.1 to the server, not h2c.** The server responds to the
  opening line of HTTP/2 with `505`.
- **The address of the client is in a header.** Behind a proxy,
  `request-remote-address` returns the address of the proxy. Read
  `X-Forwarded-For` (Caddy and the nginx block above set it) only when
  `request-remote-address` returns the address of your proxy. Use the last
  address in `X-Forwarded-For`, which is the address that your proxy added.
  Anyone who can reach the server can send that header, and a client can
  write the addresses before the last address.
- **The server checks `Host`.** Pass the `Host` of the client on (Caddy does
  this by default). Otherwise the server may refuse a value that it cannot
  read as a host.
- **A proxy reload can close upgraded connections.** A Caddy reload closes
  them, so WebSocket clients should reconnect.
- **The server notices a client that leaves.** When a client drops its
  connection to the proxy, the proxy closes its connection to the server,
  and a handler that waits is told ([Waiting](waiting.md)).

## The process

The server is a single process with one event loop. Run the server under
the supervisor of your services:

- **Listen where the supervisor specifies.** In a container, set
  `CHEZ_HTTP_HOST=0.0.0.0`. On a platform that assigns a port to you, pass
  the port on: `CHEZ_HTTP_PORT=$PORT`.
- **Stop the server with `SIGTERM`.** The server drains: it stops accepting,
  finishes the requests in progress, and exits when they are done or when
  `CHEZ_HTTP_DRAIN_TIMEOUT` (10 s) has passed
  ([Connections](connections.md)). Allow more time than that before a
  `SIGKILL`. `docker stop` waits 10 s by default, so either pass `-t 15` or
  set `CHEZ_HTTP_DRAIN_TIMEOUT=8`. Kubernetes waits 30 s by default.
- **Raise the open-file limit** above `CHEZ_HTTP_MAX_CONNECTIONS` (10,000),
  because each connection is a file descriptor. Under systemd, set
  `LimitNOFILE=`.
- **Read the logs from standard output.** The server writes one line for
  each event (`listening`, `request-refused`, `handler-failed`, `draining`,
  `stopped`, ...), and writes nothing to files. In the value that a handler
  raised, a line break or other control character is written as a space,
  and a record is written as its type, never as its fields. So each event
  stays on one short line.
- **Add a health route yourself.** The server has no built-in health route.
  A `/health` branch in your handler that answers `200` is enough for a load
  balancer or a container health check.

An outline of a systemd unit:

```ini
[Service]
WorkingDirectory=/srv/app
# the five library folders, as Installing lists them
Environment=CHEZSCHEMELIBDIRS=/srv/app/chez-http-server/src:/srv/app/chez-http-server/vendor/chez-libuv/src:...
Environment=CHEZ_HTTP_PORT=8080
ExecStart=/usr/bin/chez --program /srv/app/server.sps
Restart=on-failure
LimitNOFILE=16384
TimeoutStopSec=15
```

`Restart=on-failure` restarts a process that exits with a failure. A
program that ends in `(serve handler)` exits 0 whatever the reason for the
stop. `serve` returns the reason for the stop, so end the program with that
value:

```scheme
(exit (if (eq? (serve handler) 'shutdown) 0 1))
```

A `SIGTERM` then exits 0, and the process stays stopped. A listener that
failed exits 1, and the process is started again. The `restart: on-failure`
of Docker reads the exit status in the same way.

## Settings to review

The defaults are safe for most sites. Change a default when you know the
reason:

| Setting | When |
|:--|:--|
| `CHEZ_HTTP_MAX_BODY_BYTES` | you accept uploads: set the limit to the size that you accept |
| `CHEZ_HTTP_IDLE_TIMEOUT` | the proxy keeps idle connections longer than 75 s: make this timeout longer than the timeout of the proxy |
| `CHEZ_HTTP_MAX_CONNECTIONS` | you expect more than 10,000 connections at the same time, or you have less memory (about 17 KiB for each connection) |
| `CHEZ_HTTP_DRAIN_TIMEOUT` | your requests or upgrades need more time to finish when you deploy |

[Configuration](configuration.md) lists every setting.
