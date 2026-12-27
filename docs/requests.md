# Requests

The server checks every request before your handler runs. When the server
cannot accept a request, the server writes the response itself, and your
handler never sees the request. This page describes the two parts that the
server checks most closely: the request-target and the `Host` header.
[Configuration](configuration.md) describes the limits on sizes and times.
[Connections](connections.md) describes versions and keep-alive.

## The request-target

The request-target is the part of the request line after the method. In
`GET /search?q=1 HTTP/1.1`, the request-target is `/search?q=1`.

### Forms that the server accepts

| Form | Example | Used by |
|:--|:--|:--|
| origin | `/path?query` | every method but CONNECT |
| absolute | `http://example.com/path` | every method but CONNECT |
| authority | `example.com:443` | CONNECT, and only CONNECT |
| asterisk | `*` | OPTIONS, and only OPTIONS |

These are the four forms of RFC 9112. The bytes of a target must also be
valid by RFC 3986. Your handler receives the target exactly as the target
arrived.

### Percent-encoding is not decoded

The server accepts a valid percent-encoding, such as `%20` or `%00`, as
written. The server does not decode a percent-encoding, so
[your handler](handlers.md) sees `%00`, not a NUL byte, and `%2F`, not a
`/`. Decode the target yourself. Decide in your handler whether your route
allows a decoded NUL or a decoded slash.
[file-server.sps](../examples/file-server.sps) shows one way to decode. The
server refuses only a malformed percent-encoding, such as `%zz`.

### Targets that the server refuses with 400

- a byte that RFC 3986 does not allow without encoding, such as `"`, `<`,
  `{` or `^`;
- a malformed percent-encoding, such as `%zz`;
- a fragment (`#section`), which browsers never send;
- a user name or password in a full URL (`http://user:pw@host/`);
- an `http` or `https` URL with no host (`http:///path`, `http:path`), or a
  CONNECT target with no host (`:443`);
- `*` with any method but OPTIONS, or a CONNECT target that is not
  `host:port`.

A target longer than `CHEZ_HTTP_MAX_TARGET_BYTES` (8 KiB) receives
`414 URI Too Long` instead.

### The one redirect

Browsers send `[`, `]` and `|` without encoding them, so links like
`/search?ids[]=1` would fail. For these three characters, and only for
these, the server responds with `301 Moved Permanently` and the same target,
encoded:

```text
GET /search?ids[]=1        ->  301  Location: /search?ids%5B%5D=1
GET /maps?markers=red|blue ->  301  Location: /maps?markers=red%7Cblue
```

The browser follows the redirect, and your handler sees the encoded target.
The redirect is deliberately narrow:

- only for GET and HEAD, because a redirected POST can lose its body;
- only for brackets in the query, and pipes in the path or the query;
- never for a path that begins with `//`, because a browser would read such
  a path as another host;
- only when the encoded target is otherwise valid and within the target
  limit.

Every other item in the list above still receives 400.

After a 301, 400 or 414 the server closes the connection. The server does
this after every response that it writes itself. The server has not read the
remainder of the request, so the server cannot know where the next request
would begin.

## The Host header

Every HTTP/1.1 request states the site that it wants in a `Host` header,
such as `Host: example.com`. The server responds with `400 Bad Request` and
closes the connection when:

- an HTTP/1.1 request has no `Host` header;
- a request has more than one `Host` header;
- the value is not a host with an optional port, such as `a b`, `h:x` or
  `[::1`;
- the value contains a user name (`user@example.com`).

These are the rules of RFC 9112. An HTTP/1.0 request may omit `Host`. An
empty `Host:` is allowed. A client sends an empty `Host:` when the URL of
the client has no host.

To serve HTTP/1.1 requests that have no `Host`, set
`CHEZ_HTTP_REQUIRE_HOST=false` ([Configuration](configuration.md)). The
other rules always apply.

`request-host` returns the host that the request is for. The host comes
from an absolute target if the request has one, and otherwise from `Host`
([Handlers](handlers.md)).

## Methods

The method must be one of the 36 methods that the parser knows, in capital
letters: `GET`, `HEAD`, `POST`, `PUT`, `DELETE`, `OPTIONS`, `PATCH`, the
WebDAV methods and others. Any other method, such as `get` or `FOO`,
receives `400`. Your handler chooses which of the known methods a route
accepts. Answer `405` or `501` to the other methods.
