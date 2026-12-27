# Contributing to chez-http-server

Thank you for helping. A **small fix** needs only the checks below. A small
fix is a typo, a doc fix, or a bug with a test that shows the bug. **Bigger
work** starts as an issue, so that the design is agreed before the code is
written. Bigger work is a new export, a new dependency, or a change to what
the server accepts or refuses. Request-smuggling vectors and the strict tests
of other servers check what the server accepts and refuses. For that reason,
a change to what the server accepts or refuses is a design decision, not a
fix.

## Setup

You need Chez Scheme 10.4.1 or newer (threaded), libuv 1.48 or newer, and a
C compiler. [docs/building.md](docs/building.md) lists the other
requirements, including the clients that the tests run.

```sh
git clone --recursive https://github.com/Kiyomi-Computation-Systems/chez-http-server.git
cd chez-http-server
make test
```

`make help` lists every target.

If you do not have the toolchain, `scripts/docker-env make test` runs the
tests in a container that has the whole toolchain. The script runs any other
target in the same way. On a Guix host, `scripts/guix-env make test` does
the same ([In Docker](docs/building.md#in-docker),
[On a Guix host](docs/building.md#on-a-guix-host)).

## The checks

CI runs these checks on every pull request, on Linux. Every check must pass:

- `make test`: every suite passes (`ALL SUITES PASSED`).
- `make check-pins`: each submodule is at its pinned commit, and
  `Akku.manifest` and `Akku.lock` specify the same versions.
- `make check-notice`: NOTICE lists every submodule and test corpus.
- `make check-submodules`: `make submodules` still follows a pin when the
  pin moves.
- `make check-site-deps` and `make check-site`: the docs site builds, and
  every link and anchor in the site resolves.
- `make check-help`: every target has a description in `make help`.

The containers have everything that these checks need, including cmark-gfm,
which the docs site uses.

## When you change…

- **A submodule pin:** move the pin, the range for it in `Akku.manifest`,
  and `Akku.lock` together, in one commit that changes nothing else.
  `akku lock` writes `Akku.lock`. `make check-pins` fails until all three
  agree. Where akku is installed, `make check-akku` installs the package as
  a user would install it.
- **Third-party code or a test corpus:** add its name and its license to
  NOTICE. Never edit files under `test/vendor/` by hand.
  `make corpus-refresh` copies a corpus from upstream again.
- **The Makefile:** add a `## ` description to each new target, so that
  `make help` lists the target.
- **`docs/`:** these pages are for people who use the server. Keep each page
  short and plain, and follow the rules in [Writing docs](#writing-docs).
  Add a new page to `docs/` and to `site/pages.sls`, which sets the order of
  the navigation. `make check-site` fails until the page is in both places.
- **The containers:** run `make check-guix` after you change `channels.scm`,
  `manifest.scm` or `scripts/guix-env*`. Run `make check-docker` after you
  change `docker/dev.Dockerfile` or `scripts/docker-env*`. Both checks run
  on the host, not inside a container.

## Code

- Libraries are R6RS `.sls` files under `src/`. Each library contains its
  own code. There are no shared include files.
- **Functional core, imperative shell.** The rules go in the pure libraries
  under `src/http-server/`. The pure libraries do not import libuv. Sockets,
  timers and other effects go in `src/http-server/private/`.
  `make check-imports` fails when a pure library imports libuv or a library
  from `private/`. `make test` also runs this check. The facade, `src/http-server.sls`, and the testing
  library, `src/http-server/testing.sls`, are built on both parts.
- Each export has a comment that states its type, in the style of Typed
  Racket: `;; awaiting : (-> Answer) -> Awaiting`.
- R6RS forbids assignment to an exported variable, so use procedures to
  reach mutable state.
- The server runs on macOS and Linux, on x86-64 and arm64. Keep the code
  portable to Windows also. chez-libuv does not support Windows yet. CI runs
  on Linux only, so state in the pull request where you tested.
- Comments and docs describe what the code does and why, in the present
  tense. Comments and docs do not cite issues, pull requests, plans or
  dates. That history belongs in commits and CHANGELOG.md.

## Writing docs

Many readers are not native English speakers, and many read a machine
translation. These rules apply to `README.org`, this file and `docs/`:

- A procedure *returns* a value and *raises* a condition. You *set* a
  variable. A page *describes* something. A client *receives* a status, and
  the server *responds with* a status.
- A handler *answers*. Use "answer" only for what a handler returns to the
  server.
- Write one idea per sentence. Every sentence has a subject and a verb. Aim
  for 25 words or fewer.
- Repeat the noun. Write "Python's server", not "Python's". Do not use "it"
  when the noun is in an earlier sentence.
- Do not use idioms. Write "immediately", not "at once".
- Use one word for one thing: *limit* (not cap or bound), *header* (not
  field or line), *setting* (and *environment variable* for the way to set
  one), *taker* (not take-over), *piece* for a part of a body (*chunk* only
  for chunked framing).
- Do not use contractions. Write "cannot" and "do not".

## Tests

- Write the test first, and watch the test fail before you make it pass. A
  test that passes whether the code is right or wrong is worse than no
  test.
- A change in behavior comes with a test that fails without the change.
- A suite is `tests/test-<name>.sps`, written with SRFI-64. A suite runs
  through `run-suite` from `(testing)`, which exits with the status that
  `make test` reads. `make test TESTS=tests/test-<name>.sps` runs only that
  suite.
- To run a handler in a suite, including the waits of the handler, use
  `(http-server testing)` ([docs/testing.md](docs/testing.md)). The suites
  of the core use the fake shell below that library, `(fake-shell)`, and
  send the events of the core to the fake shell.
- Test what the code does, never what a comment states.

## Pull requests

- Commit messages and PR titles follow
  [Conventional Commits](https://www.conventionalcommits.org): `feat:`,
  `fix:`, `docs:`, `test:`, `refactor:`, `chore:`.
- Use branch names such as `feat/<slug>`, `fix/<slug>` and `docs/<slug>`.
- Pull requests are squash-merged, so the PR title becomes the title of the
  commit.
- A change that users can see gets an entry under `## [Unreleased]` in
  [CHANGELOG.md](CHANGELOG.md).

## How the project is developed

Feature work starts as a design in `.plans/`. Each lasting decision gets a
numbered record in `.plans/decisions/`. [AGENTS.md](AGENTS.md) contains all
the rules of the project. Please follow these rules for features. Small
fixes do not have to follow them.

## Security

Do not open a public issue for a suspected vulnerability.
[SECURITY.md](SECURITY.md) describes how to report a vulnerability
privately.
