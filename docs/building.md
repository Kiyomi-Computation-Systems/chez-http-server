# Building and testing

This page describes how to work on the server itself: how to build it, how
to run the tests, and what the tests check. To use the server in a project,
[Installing](installing.md) is enough.

## Build

```sh
git clone --recursive https://github.com/Kiyomi-Computation-Systems/chez-http-server.git
cd chez-http-server
make build
```

`make help` lists every target. The targets that you will use most:

| Target | Effect |
|:--|:--|
| `make build` | builds the chez-libuv shim and assembles the library path |
| `make test` | runs every suite, `tests/test-*.sps` |
| `make run PROGRAM=... [ARGS="..."]` | runs a program on the library path |
| `make dev` | starts a Chez REPL with everything on the library path |
| `make check-pins` | checks that every submodule is at its pinned commit, and that `Akku.manifest` specifies the same versions |
| `make prod` | rebuilds the shim optimized and runs the suite on it |
| `make clean` | removes build artifacts |

## Test

```sh
make test
```

For the test run you also need the clients that the suites run against the
server: **curl** and **ab** (`apache2-utils` on Linux). The build of vtest2
needs **python3** and **awk**, and **pcre2** and **zlib** where `pkg-config`
can find them (`brew install pcre2`, or `apt install libpcre2-dev
zlib1g-dev`). `make test` builds **vtest2** from its pinned source and
downloads **oha**, verified by its sha256, the first time that `make test`
runs.

To run one suite:

```sh
make test TESTS=tests/test-examples.sps
```

Every suite exits with one of four statuses: `0` means that all checks
passed, `1` that a check failed, `2` that the suite itself broke or ran no
check, and `3` that a vendored file no longer matches its recorded checksum.
`make test` runs all suites, continues after a failure, and reports
`ALL SUITES PASSED` only when every suite passed.

## What the suites check

| Kind | Checks | Against |
|:--|:--|:--|
| the pure core | every row of the transition table of the connection, the limits, the serializer, targets, `Host` | the table written as data, RFC 9110 and 9112 |
| the parser corpora | how the server responds to each request, whatever way its bytes are split into reads | the fixtures of llhttp, the streams of libhtp |
| strictness and robustness | which requests are refused, and with which response | the tests of Kestrel, Apache httpd and lighttpd; AWS http-desync-guardian; request-smuggling vectors |
| the shell | sockets, timeouts, backpressure, drain, upgrades | a real libuv loop on loopback |
| real clients | that what the clients see is correct | curl, ApacheBench, vtest2 scripts, an oha load test |
| allocation | the bytes that a request allocates | a ceiling: the suite fails above it |
| the examples | that each example responds as its page describes | each example started as a separate process |

By default the corpus suites try a sample of the ways to split each input.
`CORPUS=full make test` tries every split.

The vendored corpora are in `test/vendor/`. Each corpus has a `PROVENANCE`
file that states its source and the sha256 of every file. Never edit the
corpora by hand. `make corpus-refresh` copies a corpus again from an
upstream checkout.

## In Docker

With [Docker](https://www.docker.com) installed, one script provides every
tool that the build, the tests and the docs site need. You do not install
any of these tools on your machine:

```sh
scripts/docker-env make test    # run one command
scripts/docker-env              # or open a shell
```

The command runs in a container built from `docker/dev.Dockerfile`: the
Ubuntu release and the packages that CI uses, and Chez Scheme 10.4.1 built
from source.

- **The first run is slow.** The first run builds the image, and most of
  that time is compiling Chez, which takes a few minutes. Later runs start
  in about a second. The image is rebuilt only when `docker/dev.Dockerfile`
  or the Chez version changes.
- **A fresh clone needs nothing else.** The container has network access, so
  `make test` clones the submodules and fetches oha itself.
- **The container mounts this checkout and nothing else from your machine.**
  In a linked worktree, the container also mounts the `.git` of the main
  repository. The container has no git config except the config of the
  repository, no keys, no tokens, and no environment variables except the
  variables of the terminal and your Docker proxy settings. Edit, commit and
  push outside the container. The container runs as your user, so the files
  that it writes belong to you.
- **The container is not a sandbox.** The container can reach the network,
  including the services of your own machine. Your machine later runs what
  the container writes into the checkout, including `.git`.
- **To reach a server that runs in the container, pass a port with `-p`.**
  `scripts/docker-env -p 8080 make run PROGRAM=examples/hello.sps` serves
  on 127.0.0.1:8080 of your machine, and `curl http://127.0.0.1:8080/` from
  outside the container prints `Hello`. `-p` also sets the port inside the
  container. So for another port pass `-p 3000`, and do not set
  `CHEZ_HTTP_PORT`.
- **Set a variable inside the container** with `env`, after `-p`:
  `scripts/docker-env -p 8080 env CHEZ_HTTP_DRAIN_TIMEOUT=5 make run PROGRAM=examples/hello.sps`.
- **Use one toolchain at a time.** The container shares `build/` with your
  machine, and each toolchain records paths that the other toolchains do not
  have. Run `make clean` when you switch between the Docker container, the
  tools of your machine and the Guix container.

`make check-docker`, which you run outside the container, tests the script.
Then it checks the container from inside: the tools, Chez and libuv at their
minimum versions, the isolation, and then `make test` and `make check-site`.
Finally it serves an example through `-p` and sends a request to the example
from your machine.

## On a Guix host

With [Guix](https://guix.gnu.org) installed, one script provides every tool
that the build, the tests and the docs site need. You do not install any of
these tools into your system:

```sh
scripts/guix-env make test    # run one command
scripts/guix-env              # or open a shell
```

The command runs in a container built from the Guix commit that is pinned in
`channels.scm` and from the packages in `manifest.scm`: Chez Scheme 10.4.1,
libuv 1.52.1, gcc, curl, ab, the build requirements of vtest2, and
cmark-gfm.

- **The first run is slow.** Guix fetches its pinned commit and the
  packages, and then builds Chez from source. The Chez build alone takes
  about two minutes. Later runs start in a few seconds, so run several
  commands in one call:
  `scripts/guix-env sh -c 'make test && make check-site'`.
- **A fresh clone needs nothing else.** The container has network access, so
  `make test` clones the submodules and fetches oha itself.
- **The container sees this checkout and nothing else from your home
  directory.** In a linked worktree, the container also sees the `.git` of
  the main repository. The container has no git identity, no keys and no
  tokens. Edit, commit and push outside the container.
- **The container sets `CHEZ` and `CC`,** so you do not need `CHEZ=`.
- **A server that runs in the container is reachable on your machine.** The
  container shares the network of your machine. So after
  `scripts/guix-env make run PROGRAM=examples/hello.sps`,
  `curl http://127.0.0.1:8080/` from outside the container prints `Hello`.
- **Your environment stays outside the container,** except `TERM`,
  `COLORTERM` and `LANG`. Set a variable inside the container instead:
  `scripts/guix-env env CHEZ_HTTP_PORT=3000 make run PROGRAM=examples/hello.sps`.

`make check-guix`, which you run outside the container, tests the script.
Then it checks the container from inside: the pinned tools, Chez and libuv
at their minimum versions, the isolation, and finally `make test` and
`make check-site`. To move the pin, change the commit in `channels.scm`
(`guix describe -f channels` prints your current commit) and run
`make check-guix`.

## The docs site

These pages are rendered to a small static site:

```sh
make site          # writes build/site/; open build/site/index.html
make check-site    # every page listed, every link and anchor resolving
```

`build-site.sps` and the libraries in `site/` build the site, through
[chez-cmark-gfm](https://github.com/Kiyomi-Computation-Systems/chez-cmark-gfm).
chez-cmark-gfm needs the system library **cmark-gfm**
(`brew install cmark-gfm`, or `apt install cmark-gfm`). The first time,
`make site` fetches chez-cmark-gfm at the version that `Akku.lock` pins.
Alternatively `make site` uses `.akku/` after `akku install`. `akku install`
also installs the dependencies of the server and builds the chez-libuv shim.
`make check-akku-lock` checks that `Akku.lock` is what `akku lock` produces
from `Akku.manifest`. Add a new page to `docs/` and to `site/pages.sls`,
which sets the order of the navigation. `make check-site` fails until the
page is in both places.

Each release tag publishes the site to
[GitHub Pages](https://kiyomi-computation-systems.github.io/chez-http-server/),
through `.github/workflows/pages.yml`, after `make check-site` passes. You
can also run that workflow by hand from the Actions tab. That job has only
Chez and cmark-gfm: `make check-site` clones only chez-srfi and builds no
shim. The `site` job of CI builds the site in the same way on every pull
request.

## The Akku package

`Akku.manifest` also makes the server an [Akku](https://akkuscm.org)
package: the libraries under `src/`, which depend on chez-libuv,
chez-httparse, chez-uri (the uriparse repository) and byte-machine. Each
range starts at the version that is vendored under `vendor/`, which is the
version that the suites ran against. A later patch release also satisfies
the range. `make check-pins` fails when a range, a vendored copy and
`Akku.lock` disagree. So a pin moves in all three together: the submodule,
its range, and then `akku lock`. `make check-pins` also fails when the
version of the package is not the latest release in `CHANGELOG.md`, so
update the version in `Akku.manifest` with each release.

`make check-akku` needs akku. `make check-akku` checks `Akku.lock` with
`make check-akku-lock`. Then it installs this checkout into a scratch
project as a user of the server would, with the dependencies that
`Akku.lock` locks. It checks that exactly the libraries of `src/` are
installed, that the install hook of chez-libuv builds the shim, and that
`examples/hello.sps` responds with only the library path of Akku.

## Project rules

- **Functional core, imperative shell.** Rules go in the pure libraries
  under `src/http-server/`, which do not import libuv. Effects go in
  `src/http-server/private/`. `make check-imports` enforces this separation.
  The facade, `src/http-server.sls`, and the testing library,
  `src/http-server/testing.sls`, are built on both parts.
- **A test is finished when it has been seen to fail.** Break the code that
  the test guards, watch the check fail, and then restore the code.
- **Every exported procedure has a signature comment**, in the style of
  Typed Racket: `;; reason-status : Symbol -> Nat`.
- **Comments describe the code as it is**, not the history of the code.

CI runs `make test` and `make check-site` on Linux for every pull request.
[CONTRIBUTING.md](../CONTRIBUTING.md) describes the other requirements for a
pull request.
