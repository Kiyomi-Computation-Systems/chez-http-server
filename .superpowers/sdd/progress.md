# chez-http-server — subagent-driven development ledger

`progress.md` is the spine; `global-constraints.md` binds every task brief. Read both before starting slice work. Close-outs are recorded here.

---

## Closed milestones

A closed milestone's entries live in its own `mN-progress.md`, beside its `mN-mutations.md`; M-1's are in `m0-progress.md`. They moved there verbatim on 2026-10-05, on the owner's form.

| Milestone | PRs | Closed by | `make test` on main at the close | Archive |
|---|---|---|---|---|
| M-1, planning | #1 | bb81cc1 (#1) | none: no Makefile yet | `m0-progress.md` |
| M0, the skeleton and pure records | #2–#5 | 592c2a0 (#5) | 5 suites, 55 expected passes | `m0-progress.md` |
| M1, the instrument, with no server | #6 | 6b80953 (#6) | 10 suites, 95 | `m1-progress.md` |
| M2, the pure connection core | #7–#30 | ae1ef45 (#30) | 21 suites, 401 | `m2-progress.md` |
| M3, the response path | #31–#45 | 4b65a98 (#45) | 27 suites, 706 | `m3-progress.md` |
| M4, the libuv shell and the first real server | #46–#57 | 21d041f (#57) | 35 suites, 891 | `m4-progress.md` |
| M5, timeouts and limits | #58–#68 | 06b7946 (#68) | 37 suites, 973 | `m5-progress.md` |
| M6, body streaming and backpressure | #69–#94 | d9949f6 (#94) | 44 suites, 1,439 | `m6-progress.md` |
| M7, the scheduler and awaiting handlers | #95–#105 | d3ad473 (#105) | 47 suites, 1,645 | `m7-progress.md` |
| M8, shutdown, hand-off, black-box and release | #106–#117 | fa9e745 (#117), tagged v0.1.0 | 50 suites, 1,882 | `m8-progress.md` |

## Tagged releases

A tagged release's entries, from the tag before it to its own, live in its own `vX.Y.Z-progress.md`: its work, its release, and its merge and tag. They move there verbatim at the next release, on the owner's form of 2026-10-09; v0.2.0's to v0.4.0's moved at v0.4.1's, v0.4.1's at v0.5.0's, v0.5.0's at v0.6.0's, v0.6.0's at v0.7.0's, v0.7.0's at v0.8.0's, v0.8.0's at v0.9.0's, v0.9.0's at v0.9.1's, v0.9.1's at v0.10.0's, v0.10.0's at v0.11.0's, v0.11.0's at v0.12.0's, and v0.12.0's at v0.13.0's. This file keeps the entries since the last release archived.

| Release | PRs | Tagged on | `make test` on main at the tag | Archive |
|---|---|---|---|---|
| v0.2.0 | #118–#130 | 1c86771 (#130) | 51 suites, 1,949 | `v0.2.0-progress.md` |
| v0.3.0 | #131–#133 | 5528fa4 (#133) | 51 suites, 1,957 | `v0.3.0-progress.md` |
| v0.4.0 | #134–#151 | 388ec43 (#151) | 51 suites, 1,983 | `v0.4.0-progress.md` |
| v0.4.1 | #152–#160 | 520f70e (#160) | 51 suites, 1,989 | `v0.4.1-progress.md` |
| v0.5.0 | #161–#173 | 02ef95d (#173) | 51 suites, 1,999 | `v0.5.0-progress.md` |
| v0.6.0 | #174–#184 | 47c787d (#184) | 51 suites, 2,115 | `v0.6.0-progress.md` |
| v0.7.0 | #185–#191 | a9f0ef5 (#191) | 51 suites, 2,128 | `v0.7.0-progress.md` |
| v0.8.0 | #192–#213 | a996eef (#213) | 53 suites, 2,181 | `v0.8.0-progress.md` |
| v0.9.0 | #214–#240 | d928e41 (#240) | 57 suites, 2,507 | `v0.9.0-progress.md` |
| v0.9.1 | #241–#248 | b7381a0 (#248) | 57 suites, 2,527 | `v0.9.1-progress.md` |
| v0.10.0 | #249–#254 | 5c16f64 (#254) | 57 suites, 2,536 | `v0.10.0-progress.md` |
| v0.11.0 | #255–#259 | f1d2220 (#259) | 57 suites, 2,536 | `v0.11.0-progress.md` |
| v0.12.0 | #260–#264 | bba2ba6 (#264) | 59 suites, 2,622 | `v0.12.0-progress.md` |

---

**#265, AN ACCEPT THAT FAILS IS TRIED AGAIN, on `fix/accept-retry` in a worktree from 33e3188 (2026-12-11),** on the owner's "Create a work tree and start". Decision 0042. Independent of #263's branch, `fix/listener-spin`, which is local and unpushed: this one builds on chez-libuv v0.11.0.
- **Baseline, Linux x86_64 through `scripts/guix-env`, on 33e3188:** `make test`, 59 suites, 2,622 expected passes, `ALL SUITES PASSED`, a GET 5,142 B.
- **Reproduced first:** with the shell accepting through a procedure it holds (`shell-accept-through!`, private, no behaviour changed) and that procedure raising ENOMEM once without calling `uv-accept!`, `tests/test-accept-retry.sps` failed four checks: the connection never served, a client after it never served, the same at three failures, and no accept owed.
- **Built:** `accept!` marks the shell, `shell-accept-owed?`, and starts the tick timer; `tick!` calls `accept-again!` while one is owed and keeps the timer running; a connection taken is adopted, EAGAIN ends the debt, any other failure stays owed and unlogged; `listener-close!` ends it. CHANGELOG.md says so.
- **The suite:** 16 expected passes: failed once before `uv_accept`, served, logged once, and a later client served; failed three times, served at the fourth, logged once; failed after `uv_accept`, the debt ended by EAGAIN, a later client served; every accept failing, the shutdown stops and leaves nothing.
- **Watched to fail:** 11 mutations, 10 killed. The survivor was a branch of `accept-again!` for a listener no longer open, which the close's ending of the debt makes unreachable; the branch is removed.
- **The gate, Linux x86_64 through `scripts/guix-env`:** `make test`, 60 suites, 2,638 expected passes, `ALL SUITES PASSED`, a GET 5,141 B; `check-imports`, `check-close-ownership`, `check-help` and `check-site` green.
- **Will conflict with `fix/listener-spin`** in `shell.sls`'s `accept!`, whose comment that branch rewrote, in `listener-close!`, in CHANGELOG.md and here; whichever merges second resolves it by hand.

NEXT: the PR's CI, then the closing ritual when the owner asks. Not run: macOS, Windows.

MERGED to main on 2026-12-12, on the owner's "Do ritual on 266": **#266, an accept that fails is tried again at each tick** (the entry above), closing #265.
- **CI.** The PR's head, 6ab87df, passed both jobs, 48805406888, read with the PR mergeable and clean: the linux job's log shows `accept-retry` run, `ALL SUITES PASSED`, a GET 5,158 B. Main's run on the squash, 49001835579 (81525ce), passed both jobs: `ALL SUITES PASSED`, a GET 5,143 B. Each linux log has 62 `expected passes` lines summing 2,731, which is `make test`'s 60 suites and 2,638 here plus site-unit's 76 and site-render-unit's 17, by the sum and not by reading the steps.
- **The merge.** 6ab87df squashed as 81525ce with the head's SHA given to the merge; its tree is the tested head's, 5bd0d35. Main caught up in the worktree, since the main checkout holds `fix/listener-spin` and its uncommitted pin; `fix/accept-retry` deleted on the remote, then locally.
- **Reflection.**
  1. **A review's side finding can be the older bug.** The read-only review of #263's fix asked what the watch does when libuv has stopped polling. Following it into `uv__server_io` and `uv-accept!` showed a dead listener that predates the watch and that the watch cannot see when idle. It got its own issue and a fix in the accept path, not a patch on the watch.
  2. **When a fault cannot be provoked, inject at the call that fails, and let the real library make the state.** No allocation here can be made to fail. A procedure that raises in place of `uv-accept!`, without calling it, leaves libuv holding the connection for real, so the test failed on main for the reason the bug exists.
  3. **A survivor can be code to delete.** The one mutant that lived was a guard for a listener no longer open, unreachable once the close ends the debt. Removing it left nothing untested.
  4. **A mutation script must say when its edit did not apply.** On #263's branch eight "survivors" were the unmutated file run again. The scripts since fail loudly on an edit that matches nothing.
- **Open:** no PR is open. `fix/listener-spin` (#263, #262) is local and unpushed, its pin waiting for chez-libuv 0.12.0 on the Akku index; it now needs a rebase onto 81525ce, with conflicts in `accept!`, `listener-close!`, CHANGELOG.md and this file. The #265 fix is under `[Unreleased]`.

NEXT: rebase `fix/listener-spin` onto main; `akku lock` once chez-libuv 0.12.0 is listed, then its pin commit and PR, when the owner asks. The rest is carried from the entries above.

**CHEZ-LIBUV v0.12.0 PINNED, on `chore/pin-chez-libuv-v0.12.0` (2026-12-14),** on the owner's "Push and open pr", the pin on a branch and PR of its own so that its commit survives the squash, with #263's fix stacked on it.
- **The tag:** `v0.12.0`, tag object 742a66e on 2c5b084, fetched from chez-libuv's remote and its signature verified here on 2026-12-10. It adds `uv-fileno` and prepare handles, `uv-prepare-start!` taking a stride counted in the shim; its session reports what existing calls allocate unchanged from v0.11.0. The shim is rebuilt by `make build`.
- **Moved:** the gitlink, the Makefile's `LIBUV_PIN`, `Akku.manifest`'s `^0.12.0`, `global-constraints.md`'s dependency line, and `tests/test-integration.sps`'s comment. docs/performance.md keeps v0.11.0: its figures were measured on it.
- **Not moved: `Akku.lock`.** chez-libuv 0.12.0 was submitted to the Akku index on 2026-12-10 and is not listed, so `akku lock` cannot name it, and `make check-pins` fails on that line alone: "Akku.lock locks chez-libuv at … 0.11.0 … not at 0.12.0". CI's `make test` fails on it until the lock is added to this commit's branch.
- **The gate here:** not run on this branch alone. On #263's branch, which holds the same pin under its fix, `make -o check-pins test` passed, 63 suites and 2,707 expected passes, Linux x86_64 through `scripts/guix-env`, on 2026-12-12.

- **`Akku.lock` moved (2026-12-26),** on the owner's "Start the pin move": the index lists chez-libuv 0.12.0 beside 0.11.0 and its archive answers 200. `akku lock` resolved 0.12.0; the file keeps its layout, with chez-libuv's url and sha256 (5ab6f013…859d, the archive's own, hashed here) swapped. `make check-akku-lock`, `make check-pins` (every `akku ok` line, chez-libuv at 0.12.0 in all three places) and `make check-akku` (27 libraries, the hook's shim, hello.sps answering) pass on Darwin arm64.
- **`make test` on this branch, Darwin arm64:** 60 suites, 2,637 expected passes, one failure, in `tests/test-accept-retry.sps`: "a connection whose accept failed after uv_accept is closed". It is not the pin's: the same tree run against chez-libuv v0.11.0's libraries and shim fails the same check, 3 of 3, as v0.12.0 does 10 of 10. The check came with #266, whose gate ran on Linux.

NEXT: this branch's CI and the ritual, when the owner asks; then #263's PR, rebased onto main. Open: the accept-retry check on macOS.

**#263, A DEAD LISTENER ON UNIX IS FOUND, on `fix/listener-spin` (2026-12-10),** on the owner's "We'll do 263". Decision 0041; decision 0040 (#262) resumed with it. Committed as 883158c, on the owner's "commit the fix now", the pin left out; not pushed.
- **The branch** is `feat/serve-returns-why`'s commit rebased onto 33e3188 (7fb5ed3), so #262's reason and its Linux check ride with it; the original branch is kept.
- **Probed first:** `poll(2)` on a healthy listener between turns answers nothing, and on one shut down for reading POLLHUP at every probe, the loop at 398 ms of CPU in 400; `accept(2)` there answers EINVAL, and on a listener nothing waits on EAGAIN. `poll`, `accept`, `close`, Chez's errno and `uv_err_name` are all bound in the process without loading a library (Linux x86_64, `ta6le`).
- **DECIDED by form or word, the owner's:** the turn counter, over a probe timer, after "what's the callback load in the turn counter?" (measured: C calling Scheme 89–94 ns, a whole turn with one callback 713–739 ns); "One accept(2) (Recommended)", over a fixed reason; "1024, a limit (Recommended)", over a constant.
- **chez-libuv, briefed from here through a tmux session of its own:** `uv-fileno`, then prepare handles. Its session measured a callback at about 400 B and 230 ns a call, which a callback every turn would add to each request, so the stride was asked for: `(uv-prepare-start! prepare callback every)`, turns counted in the C shim, a skipped turn 0 B. Released as v0.12.0, tag object 742a66e on 2c5b084, its signature verified here; its `src/` is the branch commit's the work was built on (1972772), byte for byte.
- **Built:** `(http-server listener-watch)`, pure: arrivals, windows, a probe's answer and an accept's, to `listening`, `suspect`, `stalled` or `failed`. `(http-server private listener-probe)`: `listener-ready?` and `listener-accept!`, and `listener-probe-supported?`, #f on Windows. The shell keeps a prepare handle with its listener, started with the limits' `listener-watch-turns` (1024, `CHEZ_HTTP_LISTENER_WATCH_TURNS`, 1 to 4294967295), closed with it, read by `shell-listener-watch`. docs/connections.md, docs/configuration.md and CHANGELOG.md say so.
- **Suites:** `tests/test-listener-watch.sps` 18 expected passes; `tests/test-listener-probe.sps` 6, its listener on a loop never run and its client on a second; `tests/test-limits.sps` 61; `tests/test-serve.sps` 41, #262's Linux check now passing; `tests/test-clients.sps` holds a quiet loop to three handles, the listener, its watch and the timer, where it held two.
- **Watched to fail:** 18 mutations of the verdicts, 6 of the limit, 4 of the shell's wiring (the watch not closed, a failure not told, a stall ignored, the wrong errno), each reddening a named check; 7 of the probe, of which one was the same code written twice (the poll's count and its events), now written once, and one, the taken connection left open, first hung the suite and now fails by name, its waits capped by turns that do not block.
- **The gate, Linux x86_64 through `scripts/guix-env`, at chez-libuv v0.12.0:** `make -o check-pins test`, 61 suites, 2,675 expected passes, `ALL SUITES PASSED`, a GET 5,127 B (5,141 B on the branch commit); `check-imports`, `check-close-ownership`, `check-help` and `check-site` green. `make check-pins` fails on one line: `Akku.lock` locks chez-libuv 0.11.0.
- **The pin is half moved, uncommitted:** the gitlink (staged), the Makefile's `LIBUV_PIN` and `Akku.manifest`'s `^0.12.0`. `Akku.lock` waits for chez-libuv 0.12.0 on the Akku index, submitted 2026-12-10 and not listed; this host has no `akku` on its path.
- **Not run:** macOS, Windows. **Not checked through a running server:** the shell's accept taking a connection, and an arrival clearing a window.

- **The review** (read-only, Opus, ~248k tokens, 58 tool calls, ~15 min), one finding reproduced by its probe, the rest reasoned:
  1. **Fixed.** `shell-listen!` started the watch before it read the port, so a raise from the port's read closed the listener and left the prepare handle started on a closed descriptor: the reviewer's LD_PRELOAD shim failing `getsockname` gave `listener-failed EBADF` on a shell that should listen again, or a prepare handle left live after the shutdown. The watch now starts last, and `listener-watch!` reads the descriptor before it makes the handle. Read here in the source; its probe was not rerun.
  2. **Fixed: checks that passed with the wiring wrong.** `tests/test-listener-watch-shell.sps`, 9 expected passes: the handle kept while listening and gone after; five clients at once with a window of one turn, each answered 200, the log naming no connection taken and no failure; on Linux a dead listener found within 150 turns at a window of 50, not within 150 at one of 1,000, and within 2,500. Six mutations, each killed: the stride a constant 1,024, the stride 1, an accept on `suspect`, the arrival not told, the watch not cleared at the close, no watch at all.
  3. **Fixed: wording.** docs/connections.md names the errnos that are not a failure; CHANGELOG.md and the watch's header say libuv sheds only while it holds its spare descriptor; the limits' header names chez-libuv's handle.
  4. **Fixed, on the owner's "Take 1":** a healthy Linux listener can stall when libuv drops an accept error that belongs to one connection (ENETDOWN, EPROTO, ENOPROTOOPT, EHOSTDOWN, ENONET, EHOSTUNREACH, EOPNOTSUPP, ENETUNREACH, EPERM from a firewall, which accept(2) says to treat as EAGAIN), and if the shell's own accept then meets another, the verdict is `failed`. Two rare events at once. Such an errno is now asked again once, `suspect`, and has `failed` if the next stall's accept answers one too with no arrival, no probe finding the listener not ready and no accept clearing it between; EINTR is asked again however often, and does not part the two. The second answer failing is added here, not the reviewer's: a firewall refusing every connection would otherwise spin for ever. `tests/test-listener-watch.sps` 18 → 25; 19 mutations, each killed (eight of the errno ones first reported as survivors by a script that ran the unmutated file when its edit did not apply, then rerun by one that says so).
  5. **Filed as #265, on the owner's "Yes file issue and fix comment" (2026-12-11), and `accept!`'s comment corrected,** which said libuv had closed the descriptor and the listener listened on in every case; read in libuv 1.52.1's `uv__server_io` and `uv_accept` and chez-libuv v0.12.0's `uv-accept!`, nothing run: a listener libuv has stopped polling, after a `uv-accept!` that failed before `uv_accept`, is answered `accepted` at every stall and never `failed`; and a dead listener in a process at its descriptor limit answers EMFILE until a descriptor frees.
  6. **Left:** `poll`'s count is `unsigned int` on macOS and bound `unsigned-long`, the same on amd64 and arm64 for a count of 1; the probe's suite runs its client on a second loop, against the constraint's "clients on the same loop", since its listener's loop must not run.
- **The gate after the review's fixes, Linux x86_64 through `scripts/guix-env`, at chez-libuv v0.12.0:** `make -o check-pins test`, 62 suites, 2,684 expected passes, `ALL SUITES PASSED`, a GET 5,141 B; `check-imports`, `check-close-ownership`, `check-help` and `check-site` green.

- **Rebased onto 487c4c8 (2026-12-12),** on the owner's word, after #266: the five commits are now bc24a07, 94bcc15, 5d48c34, e6e9f89 and 2601b98, the uncommitted pin set aside as a commit for the rebase and put back. Conflicts, each resolved by hand: `shell.sls`'s exports, record fields and constructor (both kept: the accept's two fields, then the watch), `listener-close!` (the debt ended, then the watch closed, then the listener), and `accept!`'s comment (main's, which says more, so 2601b98 now holds only its records); CHANGELOG.md and this file (both kept, main's first). **The gate after it, Linux x86_64 through `scripts/guix-env`, at chez-libuv v0.12.0:** `make -o check-pins test`, 63 suites, 2,707 expected passes, `ALL SUITES PASSED`, a GET 5,157 B; `check-imports`, `check-close-ownership`, `check-help` and `check-site` green; `make check-pins` still fails on `Akku.lock` alone.

- **Stacked on the pin (2026-12-14),** on the owner's "Push and open pr": the pin left this branch's working tree for `chore/pin-chez-libuv-v0.12.0` (3e08d0f), and the six commits were rebased onto it, the ledger's conflict resolved by hand at four of them and CHANGELOG.md's two `Changed` headings made one. The pin is its PR, this branch another whose base is the pin's branch.

- **Rebased onto the pin's lock (2026-12-26),** on the owner's "do it", after the pin's branch gained 236e5db (`Akku.lock` at chez-libuv 0.12.0) and #268 showed a conflict: the seven commits were rebased onto it, this file's conflict resolved by hand at one of them (both kept, the pin's lines first); `Akku.lock` and the code merged clean, and the tree differs from the branch before it by 236e5db's two files alone. **The gate after it, Linux x86_64 through `scripts/guix-env`:** `make check-pins` passes, every `akku ok` line, chez-libuv at 0.12.0 in all three places; `make test`, `ALL SUITES PASSED`.

NEXT: #267's CI and ritual, then this PR's base moved to main, and its ritual, when the owner asks. #262's docs are written (decision 0040's item 3): docs/deploying.md's exit by the reason, docs/connections.md and docs/reference.md's `serve`, and CHANGELOG.md; `check-site` green. The review's findings are all fixed, filed or recorded. The rest is carried from the entry above.

MERGED to main on 2026-12-26, on the owner's "do rituals": **#267, the pin of chez-libuv v0.12.0,** as e76d374, then **#268, a dead listener on Unix is found and `serve` returns why it stopped** (the entries above), as 8079745, closing #263 and #262.
- **Two PRs,** so the pin, its range and its lock land on a commit of their own under the squash. #267's two commits (the pin, then the lock) are that one commit.
- **CI.** #267's head, 236e5db, passed both jobs (51969985163); main's run on e76d374 passed (52017268544). #268's head after the last rebase, d078b91, passed both jobs (52017324931); main's run on 8079745 passed both (52017692677). The logs' counts were not read.
- **The merges.** #267 squashed first, its branch kept until #268 was retargeted to main; `fix/listener-spin` rebased onto e76d374 with `--onto`, its tree the same as before the rebase, and pushed with a lease on the remote's tip; then squashed, 8079745's tree being d078b91's (687ce82). Both branches deleted on the remote, `fix/listener-spin` locally. #262 closed by hand.
- **Reflection.**
  1. **A stacked PR conflicts in this file whenever its base moves,** since both entries end where the next begins. One conflict, resolved once, by keeping both; the check that the rebased tree differs from the old one by the base's commit alone is what makes the resolution trusted.
  2. **"Closes #A and #B" closes only #A.** Each issue needs its own keyword.
  3. **`gh pr merge` refuses a draft,** and says so only at the merge. Both PRs were marked ready here, at the ritual.
- **Open:** no PR is open. The local branch `chore/pin-chez-libuv-v0.12.0` (3e08d0f) is held by the worktree `.claude/worktrees/issue-265-accept-retry`, whose `vendor/chez-libuv` differs from its gitlink; neither was touched. `feat/serve-returns-why` is kept, local. The accept-retry check fails on macOS arm64, with no issue filed. The pin, the watch and `serve`'s reason are under `[Unreleased]`.

NEXT: a release, when the owner asks. The rest is carried from the entries above.

**THE ACCEPT-RETRY CHECK TAKES A RESET FOR A CLOSE, on `test/accept-retry-reset` in a worktree from 487c4c8 (2026-12-26),** on the owner's "Fix it on a branch". Tests only; found while gating the chez-libuv v0.12.0 pin on macOS.
- **The red, Darwin arm64, on 487c4c8:** `tests/test-accept-retry.sps`, 15 passes and one failure, "a connection whose accept failed after uv_accept is closed", every run, the same against chez-libuv v0.11.0 and v0.12.0. A probe of the check's own rig printed the client's end as `ECONNRESET`, 0 bytes read, `accept-failed ENOMEM` logged once: the connection was closed, with the client's request unread, and macOS answered its peer with a reset where Linux gave the end of the stream. The check waited for `eof` alone and ran out its 2,000 turns.
- **Changed:** the check waits for the stream to end and expects `(satisfied closed 0)`, `closed` being `eof` or `ECONNRESET`, any other end shown as itself; the suite's header says why, by RFC 9293 §3.10.4.
- **Watched to fail:** on 487c4c8 as above; then three mutants of the suite, each failing the check by name: the failing accept not closing its client (a second row, the loop's live handles, fails too), the accept not failing (the logged-once row fails too), and `closed` taking `eof` alone.
- **The gate, Darwin arm64:** the suite 16 passes, 5 of 5; `make test`, 60 suites, 2,638 expected passes, `ALL SUITES PASSED`.
- **Rebased onto 8079745 (2026-12-26),** after #267 and #268 merged and #269 conflicted here: both entries kept, the suite's change applying as it was. Darwin arm64, chez-libuv v0.12.0: the suite 16 passes; `make test`, 63 suites, 2,700 expected passes and two failures, both in `tests/test-listener-probe.sps`, which came with #268 and is not this branch's: after the client's connect completes, the listener's poll answers not ready and its accept EAGAIN, `(#f EAGAIN #f)` for `(#t accepted #f)`, and the client's stream has not ended.

NEXT: #269's CI, then its ritual, when the owner asks. Open: `tests/test-listener-probe.sps` on macOS. Not run: Linux, Windows.

MERGED to main on 2026-12-26, on the owner's "do closing ritual on 269": **#269, a reset counts as the lost connection's close in accept-retry** (the entry above).
- **CI.** The PR's head, cac9c5f, passed both jobs, 52018382966, read with the PR mergeable and clean: the linux job's log shows `accept-retry` run and `ALL SUITES PASSED`.
- **The merge.** cac9c5f squashed as aefde79 with the head's SHA given to the merge; its tree is the tested head's, 0218c72. The main checkout, on a clean `main` ten commits behind, was fast-forwarded to it and its chez-libuv checkout moved to v0.12.0 (its shim is not rebuilt: `make build` there). `test/accept-retry-reset` deleted on the remote, then locally.
- **`make test` on aefde79, Darwin arm64:** 63 suites, 2,701 expected passes and one failure, `tests/test-listener-probe.sps`'s ready row, which is #270's to fix.
- **Reflection.**
  1. **A gate that ran on one system says nothing of the next.** #266's and #268's suites were green on Linux and red on macOS from their first merge, one every run and one 24 runs of 30. Each PR's "Not run: macOS" line was the place to look; the pin's gate on macOS is what found them.
  2. **Ask the socket before blaming the code under test.** Both reds were what the kernel does and the suite did not allow for: a reset for a close with bytes unread, and a connection queued after its connect completes. Printing the check's own values, then the same question in plain Python sockets, settled each in minutes and kept `src/` untouched.
  3. **Main can move twice under an open PR.** #269 was rebased for #267 and #268, then again for their reflect, each a conflict in this file alone. Fetch right before the push, and expect the ledger's tail to be where two branches meet.
- **Open:** #270, the listener-probe suite's wait, green or not on Linux unread here; it conflicts with this file and needs a rebase that keeps both entries.

NEXT: #270's rebase, CI and ritual, when the owner asks. The rest is carried from the entries above.

**THE LISTENER-PROBE SUITE WAITS FOR THE LISTENER TO BE READY, on `test/listener-probe-ready-wait` in a worktree from 887e637 (2026-12-26),** on the owner's "Fix it on a branch". Tests only; found on macOS while gating #269 on the new main.
- **The red, Darwin arm64, on 887e637:** `tests/test-listener-probe.sps` failed 24 of 30 runs, two checks: "one a connection waits on is ready; its accept takes it; then it is not ready" answered `(#f EAGAIN #f)`, and, the connection never taken, its client's stream never ended.
- **The cause, measured:** on macOS a loopback connection reaches the listener's queue after the client's connect has completed. Through the probe, the first poll after the connect callback said not ready in 4 of 5 trials and ready 2 to 18 µs later; plain sockets in Python, no libuv, the same in 3 of 3, ready about 35 µs later. The probe is right, and the shell, which acts only on a listener ready at two windows running and takes EAGAIN for nothing to do, is not touched by it.
- **Changed:** after the client has connected the suite polls the listener until it is ready, 100,000 polls at most, then makes the same check; the header says why.
- **Watched to fail:** on 887e637 as above; then three mutants of `listener-probe.sls`, shadowed on the library path, each failing the rows predicted: `listener-ready?` never true (the ready row), always true (the not-ready row and the ready row), and an accept that does not close what it took (the end-of-stream row).
- **The gate, Darwin arm64:** the suite 5 passes, 100 of 100; `make test`, 63 suites, 2,701 expected passes and one failure, `tests/test-accept-retry.sps`'s reset, which is #269's to fix.
- **Rebased onto 469887e (2026-12-26),** on the owner's "Rebase and push", after #269 merged and its reflect met this entry in this file: both kept, the suite's change applying as it was. CI on the first head, 5358cdf, passed both jobs on Linux. Darwin arm64 on the rebased tree, the first with both suites' fixes: `make test`, 63 suites, 2,702 expected passes, `ALL SUITES PASSED`.

NEXT: #270's CI on the rebased head, then its ritual, when the owner asks. Not run: Windows.

MERGED to main on 2026-12-26, on the owner's "do closing ritual on 270": **#270, the listener-probe suite waits for the listener to be ready** (the entry above).
- **CI.** The PR's rebased head, 4d537df, passed both jobs, 52023570215, read with the PR mergeable and clean: the linux job's log shows `listener-probe` at 6 expected passes and `ALL SUITES PASSED`. Main's run on #269's reflect, 52022846953 (469887e), passed; the one on its squash, aefde79, reads cancelled, superseded by it.
- **The merge.** 4d537df squashed as 7377c07 with the head's SHA given to the merge; its tree is the tested head's, 9a08ce7. The main checkout was fast-forwarded to it; `test/listener-probe-ready-wait` deleted on the remote, then locally.
- **`make test` on 7377c07, Darwin arm64:** 63 suites, 2,702 expected passes, `ALL SUITES PASSED`: main is green on macOS again, with #269's and #270's suites both in.
- **Reflection.**
  1. **Test the fixes together before the last one merges.** Each branch alone still showed the other's red, so neither gate could say main would pass. The rebase of the second onto the first was the first tree to hold both, and its `make test` is the one that counts.
  2. **A wait in a test may use the thing under test, if a mutant of it still fails by name.** The suite waits on `listener-ready?` itself. A probe that never answers ready runs the wait out and fails the ready row; one that always does fails the not-ready row before the wait is reached.
  3. **Do not cut a push's output to its last line.** The first leased push answered an error whose reason `tail -1` dropped; the same push went through when run again. What failed is not known.
- **Open:** no PR is open.

NEXT: carried from the entries above: `akku publish` 0.12.0 when the owner asks, and the rest.

**0.13.0'S RELEASE, on `chore/release-v0.13.0` (2026-12-26),** on the owner's "start it", after "we need to tag and release 0.13.0 to pickup the libuv updates and fixes". Main was at 6a93932; `make test` there, Linux x86_64, 63 suites, 2,707 expected passes, and the owner's word that macOS passes locally.
- **Why 0.13.0, and not 0.12.1:** `[Unreleased]` adds `serve`'s reason and `CHEZ_HTTP_LISTENER_WATCH_TURNS`, and `make-limits` takes a twentieth field, which a caller building limits by position must give.
- **CHANGELOG.md:** `[Unreleased]` became `[0.13.0] - 2026-12-26`, with an intro: the fifteenth release, of fourteen tags; the dead listener found, the accept tried again, `serve`'s reason, the new limit, chez-libuv v0.12.0. A fresh, empty `[Unreleased]`, and the compare links. `Akku.manifest` names 0.13.0.
- **What a caller sees, read from each library's `export` form at v0.12.0 and here,** the public libraries being those outside `private/`, 21 then and 22 now: `(http-server limits)` gains `limits-listener-watch-turns`; `(http-server server)` gains `server-reason`; `(http-server listener-watch)` is new, with seven names; nothing is removed (288 names then, 297 now). Since v0.12.0 `Akku.lock` and the Makefile's `LIBUV_PIN` moved, to chez-libuv 0.12.0; `.gitmodules` did not.
- **v0.12.0's entries archived:** lines 44–111 at 6a93932, from #260 to #264 through 0.12.0's tag and GitHub Release, moved verbatim to `v0.12.0-progress.md`. A script that reverses the split rebuilt 6a93932's `progress.md` byte for byte. Four mutants each failed it, by a script that refuses an edit that did not apply: a line of the block dropped, a character inside it changed, two of its lines swapped, a line left behind. One in the archive's header, which is not moved text, survived, as it should. The tagged releases' table gains v0.12.0's row.
- **The gate, Linux x86_64 through `scripts/guix-env`, on the release tree:** `make check-pins` (every pin, and "chez-http-server 0.13.0 is CHANGELOG.md's latest release"), `check-notice`, `check-help`, `check-imports`, `check-site-deps`, `check-site` and `check-close-ownership` green; `make test`, 63 suites, 2,707 expected passes, `ALL SUITES PASSED`. On the host, with akku 1.2.0 on the path: `make check-akku-lock` passes (5 projects).
- **Not passed here: `make check-akku`.** Run on the host twice, it stopped at chez-libuv's install hook, "pkg-config finds no libuv 1.48.0 or newer", the second time inside `guix shell libuv pkg-config gcc-toolchain` too. The host has no libuv for a consumer's build, and the container, which has one, has no akku. Not a finding about the package.
- **macOS, reported by the owner's session there on request, not run here:** Darwin arm64, Chez 10.4.1, libuv 1.52.1 from Homebrew, akku 1.2.0, on d361f0b detached in a scratch worktree, each run once. `make test`: 63 suites, 2,702 expected passes, `ALL SUITES PASSED`; the five fewer than Linux's 2,707 were not accounted for. `make check-akku-lock` passes. `make check-akku` passes: "chez-http-server 0.13.0: 29 libraries from src/, its 4 dependencies from Akku.lock, chez-libuv's shim built by its hook, and hello.sps answered on Akku's library path".
- **0.12.0 is not on the Akku index,** read from `Akku-index.scm` on 2026-12-26: chez-http-server at 0.9.1 and 0.11.0, chez-libuv at 0.11.0 and 0.12.0. **Akku on this host:** `/gnu/store/cqfwpy061p11ypyz6ibdqm6m9qb1ydy0-akku-1.2.0/bin/akku`, and the wrapper `~/src/circuit/scripts/akku`; neither is on the path, which is what "no `akku`" in the entries above saw.

NEXT: this PR's CI; then the closing ritual, the signed tag `v0.13.0` on the squash after main's run on it, a GitHub Release from `[0.13.0]`, and `akku publish`, of 0.12.0 from its tag and of 0.13.0 from its own, each when the owner asks. The rest is carried from the entries above.

MERGED to main on 2026-12-26, on the owner's "do it" to the ritual, the tag and the GitHub Release, asked together: **#271, 0.13.0's release** (the entry above).
- **CI.** The PR's head, 17d13d7, passed both jobs (52028184284), read with the PR mergeable and clean. Main's run on the squash, 52031903229 (2282f96), passed both jobs before the tag: the linux log shows 63 suites, `ALL SUITES PASSED`, and "chez-http-server 0.13.0 is CHANGELOG.md's latest release".
- **The merge.** 17d13d7 squashed as 2282f96 with `--match-head-commit` on the full SHA; its tree is the tested head's, a8bdaee. #272, stacked on the release's branch, was retargeted to main and rebased onto the squash with `--onto`, its tree unchanged (766ccca), before `chore/release-v0.13.0` was deleted on the remote, then locally. Main caught up by fast-forward, its submodules at their pins.
- **The tag:** `v0.13.0` (object 527b97b) on 2282f96, annotated and signed with the release key, the release key's address as the tagger's. `git verify-tag --raw`: `GOODSIG 9EBA259B8EAC5130`, `VALIDSIG CC2923E50902E936049B696B9EBA259B8EAC5130`. Its message is in v0.12.0's form: "chez-http-server v0.13.0 — a listener that stops accepting is found", then a paragraph from `[0.13.0]`'s intro. Checked absent locally and on origin first, then pushed alone. The tagger's day, 2026-12-26 local, is `[0.13.0]`'s date.
- **Pages:** the tag's push ran `pages.yml`, 52032222403, which passed. The index answers 200 and its one link into this repository names `blob/v0.13.0/`; the configuration page carries `CHEZ_HTTP_LISTENER_WATCH_TURNS`. The other pages were not read.
- **The GitHub Release:** "chez-http-server v0.13.0 — a listener that stops accepting is found", from the tag with `--verify-tag`, not a draft or prerelease, and the repository's latest. Its notes are `[0.13.0]` between the docs-site line and a link to the v0.12.0...v0.13.0 diff, by a recipe that first rebuilt v0.12.0's published body (1,935 characters and its final newline).
- **Not published to Akku:** neither 0.12.0 nor 0.13.0, each waiting on the owner's word.
- **Reflection.**
  1. **"No akku on this host" was a PATH lookup, twice.** The entries above already named a build of it in the store, and a sibling checkout has a wrapper. A tool is missing when the ledger and the disk say so, not when `command -v` does.
  2. **A check the release host cannot run is a hole to close, not a line to write.** `make check-akku` was first recorded as not run; the owner's macOS session ran it on request, and #272 puts akku in the container so the next release runs it on Linux.
  3. **A new container profile strands what was built in the old one.** `build/vtest` named the old profile in its RUNPATH and exited 127. The stamp said the binary was current; only running it said it was dead.
- **Open:** #272, on main's tip, CI green. The Docker container has no akku.

NEXT: `akku publish` of 0.12.0 from its tag and of 0.13.0 from its own, from a fresh clone with the release key, and #272's ritual, each when the owner asks. The rest is carried from the entries above.

**0.13.0 SUBMITTED to Akku (2026-12-26),** on the owner's "lets publish to akku"; **0.12.0 is not to be submitted,** on the owner's "dont submit 0.12.0".
- **From a fresh clone at the tag** (HEAD 2282f96, the tag's signature the release key's, the tree clean), with akku 1.2.0 from the store and a `gpg` wrapper first on `PATH` naming the release key, its probe signature the release key's. Run under `LANG=en_US.UTF-8`.
- **The dry run's entry, answered "n":** chez-http-server 0.13.0, the https git location, tag v0.13.0, revision 2282f9679af0f20c86d04e023ea3264345f8eb8c, depends chez-libuv `^0.12.0`, chez-httparse `^0.6.0`, chez-uri `^0.9.0`, byte-machine `^0.9.0`, depends/dev chez-cmark-gfm `^2.0.0`.
- **Its leftover `.akku` removed, then "y":** "Queued" for the `.akku`, its `.sig` and `.key`; `gpg --verify` of the pair: `VALIDSIG CC2923E50902E936049B696B9EBA259B8EAC5130`.
- **Not listed yet, and not polled:** the index held chez-http-server at 0.9.1 and 0.11.0 earlier today. A listing has taken from hours to days.

NEXT: once the owner says 0.13.0 is listed, the install check from the index in a throwaway project; #272's ritual, when the owner asks. The rest is carried from the entries above, less `akku publish` 0.12.0.

**THE DOCS IN PLAINER LANGUAGE, #273 AND #274 MERGED (2026-12-27),** on the owner's "Do closing ritual". A language-only sweep for readers whose first language is not English and for machine translation: no code block, command line, signature, version or clone line changed.
- **#273, squash 3f76414** (tree equal to its tested head d116557): `CONTRIBUTING.md` gains "Writing docs", the rules, accepted by the owner's "Accept as recommended"; `README.org`, `examples/README.org` and the docs pages README, quickstart, examples, installing, how-it-works, requests and responses follow them. Eight headings renamed; the one inbound link, in `docs/waiting.md`, moved with its heading.
- **#274, squash e49a199** (tree equal to its tested head 963bc25, rebased onto 3f76414 with the tree unchanged): handlers, bodies, waiting, upgrades, testing, connections, configuration, deploying, performance, building and the API reference, on the owner's "Accept, start PR B". Eight headings renamed, none with an inbound link.
- **Two facts corrected against the source in #274:** python3 and awk are needs of the vtest2 build (`tests/build-vtest.sh`), not test clients; a config error identifies its variable, for most settings as an irritant and not in its message (`src/http-server/limits.sls`).
- **Gates:** `make test` on macOS arm64 at each PR's head, `make check-site` and `make check-help`; CI `linux` and `site` green on each head, and main's run on 3f76414 green before #274 merged. A fresh reviewer compared old and new text sentence by sentence before each PR; its findings, each a narrowed or shifted meaning, were fixed before the PR opened.
- **Reflect:**
  1. **A plainer sentence can be a narrower one.** Most findings were a general statement rewritten as one of its cases ("the producer is never called" became a HEAD-only statement; `check-imports` became libuv only). Splitting a sentence needs each half checked against the source, not against the old sentence.
  2. **The rewrite found two statements that were already wrong.** Both read naturally in the old text; stating them as subject, verb and object made the claim checkable.
  3. **No test reads README.org's links or CONTRIBUTING's anchors into `docs/building.md`.** They were checked by hand.
- **Left:** `tests/site-unit.sps` keeps the old heading "A file server, like Python's" as a slug row (still a valid row); `AGENTS.md` does not carry the writing rules; no `CHANGELOG.md` entry. Branches deleted on the remote and locally; the main checkout's `main` is not caught up from this worktree.
- **Open:** #272.

NEXT: carried from the entry above.
