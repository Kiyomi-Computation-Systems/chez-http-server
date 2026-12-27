# Installing

chez-http-server is a set of R6RS libraries. The server has one native
part: the small C *shim* of chez-libuv. Build the shim once on each machine
with `make build`. Then put five directories on the library path of Chez and
import `(http-server)`. [Akku](#with-akku) can do both steps for you.

The server runs on macOS and Linux, on x86-64 and arm64. Windows is not
supported yet, because chez-libuv does not support Windows. chez-libuv is
the libuv binding that the server runs on.

## What you need

- **Chez Scheme 10.4.1 or newer, threaded.** The threaded build is the
  default build of Chez. The examples on this page call the binary `chez`.
  If your binary is `scheme`, add `CHEZ=scheme` to each `make` command.
- **libuv 1.48 or newer**, where `pkg-config` can find it:
  `brew install libuv` on macOS, `apt install libuv1-dev` on Ubuntu 24.04 or
  newer. If there is no libuv, or only an older libuv (Debian 12 has 1.44),
  the build compiles a copy of libuv that is pinned in chez-libuv. That
  copy needs CMake 3.10 or newer.
- **A C compiler and `make`.**

To build and try the server without installing these requirements, use a
container. `scripts/docker-env` with Docker, or `scripts/guix-env` on a Guix
host, runs a command in a container that has all the requirements. Put the
script before `make build` and `make run` in the sections below, as in
`scripts/docker-env make build`. With Docker, `make run` also needs
`-p 8080` before it, so that `curl` can reach the server. To use the server
from your own project, you still need the requirements in the list. See
[In Docker](building.md#in-docker) and
[On a Guix host](building.md#on-a-guix-host).

## Build it

```sh
git clone --recursive https://github.com/Kiyomi-Computation-Systems/chez-http-server.git
cd chez-http-server
make build
```

`--recursive` fetches the dependencies. The dependencies are pinned git
submodules under `vendor/`: chez-libuv, chez-httparse (which contains
byte-machine), uriparse, and, for the tests, chez-srfi and vtest2.
`make build` compiles the shim and prints the library path that the build
uses.

Check that the build works:

```sh
make run PROGRAM=examples/hello.sps
```

Then, in another terminal, `curl http://127.0.0.1:8080/` prints `Hello`.
Press Ctrl-C to stop the server.

## Use it from your own project

Put these five directories of the checkout on `CHEZSCHEMELIBDIRS`,
separated by colons:

| Directory                                 | Contains                       |
|:------------------------------------------|:-------------------------------|
| `src`                                     | the server, `(http-server)`    |
| `vendor/chez-libuv/src`                   | `(libuv)`, the event loop      |
| `vendor/chez-httparse/src`                | the HTTP parser                |
| `vendor/chez-httparse/vendor/byte-machine/src` | the runtime of the parser |
| `vendor/uriparse/src`                     | the URL validator              |

For a checkout at `~/src/chez-http-server`:

```sh
H=~/src/chez-http-server
export CHEZSCHEMELIBDIRS="$H/src:$H/vendor/chez-libuv/src:$H/vendor/chez-httparse/src:$H/vendor/chez-httparse/vendor/byte-machine/src:$H/vendor/uriparse/src"
chez --program my-server.sps
```

A common setup is to add chez-http-server to your own repository as a git
submodule, pinned to a release tag, and to set the library path in your
`Makefile`.

## With Akku

In a project that uses [Akku](https://akkuscm.org), `akku install` fetches
the server and its four dependencies (chez-libuv, chez-httparse, chez-uri and
byte-machine), and builds the shim into the `.akku/ffi` directory of your
project. The [Akku index](https://akkuscm.org/packages/chez-http-server/)
can be behind the newest release. `akku show chez-http-server` shows the
version that the index has.

```sh
akku update             # fetches the index
akku install chez-http-server
. .akku/bin/activate    # puts .akku/lib on Chez's library path
chez --program my-server.sps
```

An Akku install needs the requirements in the list above, except CMake.
libuv must be 1.48 or newer where `pkg-config` can find it, because an Akku
install has no copy of libuv to use instead. The path of your project must
not contain spaces or any of `$ : % ' " \`. If the shim does not build,
`.akku/ffi/chez-libuv-install.log` contains the reason.

Run Akku in a UTF-8 locale, such as `LANG=en_US.UTF-8`. If `LANG` is not
set, Akku writes each non-ASCII character of the files that it installs as
question marks. In these packages, only comments contain such characters,
so the server still runs.

[The installing page of chez-libuv](https://github.com/Kiyomi-Computation-Systems/chez-libuv/blob/main/docs/installing.md#akku)
has more details.

## Check the pins

`make check-pins` checks that every submodule is at the commit that this
release was tested with, and that `Akku.manifest` asks for the same
versions. Run `make check-pins` after you pull, or after you move a
submodule.

## Next

- [Quickstart](quickstart.md): write a first server.
- [Building and testing](building.md): run the test suite.
