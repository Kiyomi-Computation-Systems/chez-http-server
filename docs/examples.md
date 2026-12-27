# Examples

The [examples](../examples) directory of the repository contains small
servers. Each server is one file and shows one thing. Run an example from
the checkout after `make build`:

```sh
make run PROGRAM=examples/hello.sps
```

Each example listens on `127.0.0.1:8080` unless `CHEZ_HTTP_HOST` and
`CHEZ_HTTP_PORT` are set to other values. Each example stops on Ctrl-C. The
test suite starts every example and checks the responses, so the examples
continue to work.

| Example | Shows | Try it |
|:--|:--|:--|
| [hello.sps](../examples/hello.sps) | the smallest server | `curl 127.0.0.1:8080/` |
| [echo.sps](../examples/echo.sps) | reading a request and the body | `curl --data hi 127.0.0.1:8080/` |
| [stream.sps](../examples/stream.sps) | streaming a response, and server-sent events | `curl -N '127.0.0.1:8080/ticks?n=5&ms=1000'` |
| [long-poll.sps](../examples/long-poll.sps) | a handler that waits for another request | `curl 127.0.0.1:8080/wait`, then `curl --data hi 127.0.0.1:8080/send` |
| [worker.sps](../examples/worker.sps) | slow work on a separate thread, while the server continues to serve | `curl '127.0.0.1:8080/sum?n=1000000000'`, and `curl 127.0.0.1:8080/` meanwhile |
| [file-server.sps](../examples/file-server.sps) | serving a directory, like `python3 -m http.server` | see the next section |

## A file server like the Python file server

Python includes a file server that many people use:
`python3 -m http.server`. `file-server.sps` does the same job:

```sh
make run PROGRAM=examples/file-server.sps ARGS="8000 --directory ."
```

Open `http://127.0.0.1:8000/` in a browser to see the list of the
directory. The command line of `file-server.sps` follows the command line
of the Python file server:

```text
chez --program examples/file-server.sps [PORT] [--bind ADDRESS] [--directory DIR]
```

What the file server does:

- The file server serves the files under the directory to `GET` and `HEAD`
  requests. A request with any other method receives `501 Not Implemented`.
- For a directory that has an `index.html`, the file server sends that page.
  For a directory that has no `index.html`, the file server sends a list of
  the directory, in which each name is a link.
- A request for a directory without the trailing slash, such as `/docs`, is
  redirected (`301`) to `/docs/`. The relative links in the page of the
  directory then work.
- The `Content-Type` of a file comes from the extension of the file: `.html`
  is `text/html`, `.png` is `image/png`, and so on. A file with an unknown
  extension is `application/octet-stream`.
- Every file is sent with its `Content-Length`. A file of up to 1 MiB is
  read whole. A bigger file is streamed in 64 KiB pieces as a sized body, so
  a very large file is never in memory whole.
- The file server removes `.` and `..` from a path, as the Python file
  server does, so no request can reach outside the directory.

How the file server differs from the Python file server:

- The file server listens on `127.0.0.1` unless you pass `--bind 0.0.0.0`.
  The Python file server listens on every address, so anyone on your network
  can read the directory.
- The file server keeps connections alive (HTTP/1.1). The Python file server
  responds in HTTP/1.0 unless you pass `--protocol HTTP/1.1`, so the Python
  file server closes each connection after one response.
- The file server sends no `Last-Modified` and ignores `If-Modified-Since`.
  So a browser fetches a file again and does not reuse its cached copy.

Like the Python file server, `file-server.sps` is for local use. The file
server serves everything in the directory, including symbolic links, to
anyone who can connect. [Performance](performance.md) compares the two file
servers.

## Reading the examples

Start with `hello.sps`, and then read `echo.sps`. `stream.sps` and
`long-poll.sps` introduce producers and `awaiting`, which
[Bodies and streaming](bodies.md) and [Waiting](waiting.md) explain.
`worker.sps` passes slow work to a separate thread with `await-outside`.
`file-server.sps` combines these parts: routing on the path, reading files,
streaming big files, and building an HTML page.
