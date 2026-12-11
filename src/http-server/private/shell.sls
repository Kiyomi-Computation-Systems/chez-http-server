#!r6rs
;;; (http-server private shell) — the direct libuv shell.
;;;
;;; The core is pure; this is where its actions happen.  A SHELL holds what
;;; every connection on one loop shares: the handler, the limits, the clock
;;; and the Date line made from it, the log, and the connection table.  A
;;; CONNECTION is one accepted TCP handle, the core's state in the adapter's
;;; context, a parser on the adapter's one binding list, and the closures
;;; chez-libuv calls, each of which turns what happened into one of the core's
;;; events and dispatches it.  None runs application code but the handler's
;;; call, its reader's and its producer's, and none captures a continuation.
;;;
;;; THE MESSAGE LOOP is (http-server private fake-shell)'s.  Actions run
;;; after the outermost dispatch, in order, from one queue; a dispatch made
;;; while the queue drains, or while the parser feeds, only queues.  Once the
;;; queue is empty, the drain sends the writes held (WRITE BATCHING, below),
;;; and runs on while that queues more.  `depth` counts the drain and a feed
;;; inside it.  An action run anywhere but the outermost drain is a VIOLATION,
;;; recorded: byte-machine poisons a parser whose callback escapes, and
;;; chez-libuv defers the raise, so the one action answered inside a parser
;;; callback is `reply-parser`, which the adapter answers without reaching the
;;; queue.
;;;
;;; THE ACTIONS, performed:
;;;   feed-parser     parser-feed!, counted in the depth and in the phase
;;;                   'in-parser (the scheduler's, below), then its result
;;;                   as `parser-result`
;;;   resume-parser   parser-resume!
;;;   call-handler    the handler called after libuv's turn, from the
;;;                   scheduler's drain: its answer, a response or a reader,
;;;                   as `handler-responded`, or, if the handler raises,
;;;                   `handler-failed`, logged; or, if it answers `awaiting`,
;;;                   its thunk run on a coroutine and the thunk's answer as
;;;                   `handler-responded`, on credit (A HANDLER THAT WAITS,
;;;                   below)
;;;   deliver-body    the piece to the reader the core is handing the body to
;;;                   (conn-body-reader), or, if it raises, `handler-failed`,
;;;                   logged; to the pull, when the body is pulled
;;;                   (conn-body-pulled?); with neither, nothing
;;;   deliver-body-end  the reader's end: its response as `handler-responded`,
;;;                   or, if it raises, `handler-failed`, logged; the pull's
;;;   deliver-body-failed  the pull's failure
;;;   notify-producer the producer a streamed response is written from
;;;                   (conn-producer), called for its next piece, the
;;;                   drain's first call once the writes held have gone out
;;;                   (WRITE BATCHING): its answer as
;;;                   `handler-body-chunk` or `handler-body-end`
;;;                   (producer-event), or, if it raises or answers neither,
;;;                   `handler-failed`, logged; with no producer, nothing
;;;   write           the segments, the Date slot filled from the clock:
;;;                   held for the turn's one write if under 4,096 bytes
;;;                   (WRITE BATCHING, below), or else one uv-write*! of
;;;                   their own; the completion reports `write-completed`
;;;                   with the action's byte count, which is all it keeps: a
;;;                   held write's bytes were copied as it was held, and
;;;                   chez-libuv copies the segments at the call, a span of
;;;                   a bytevector, `(bv start end)`, among them
;;;   read-stop/-start  uv-read-stop! and uv-read-start!, when reading
;;;                   changes; the first start, at adoption, fixes the read
;;;                   buffer at the limits' read-buffer-size
;;;   shutdown        uv-shutdown!, the write side, after the writes held;
;;;                   its completion reports `shutdown-completed`
;;;   close           connection-close!, through handle-close! (below), after
;;;                   the writes held; the close's callback takes the
;;;                   connection out of the table and reports `closed`
;;;   log             the shell's log
;;;   arm-deadline    the connection's entry in the wheel, at the loop's now
;;;                   plus the kind's limit (below)
;;;   disarm-deadline its entry taken out of the wheel
;;;   hand-off        the switch's take-over called with the stream, as a
;;;                   transport, and a copy of the bytes handed over (THE
;;;                   DOOR, below)
;;;   response-done   each procedure the request's code registered told how
;;;                   its response ended, in the order the core hands them,
;;;                   newest first, from the scheduler's drain after libuv's
;;;                   turn, through the shell's own queue, so a server that
;;;                   stops first tells them as `serve` returns
;;;                   (shell-call-deferred!): what each returns is dropped,
;;;                   and one that raises is logged `on-done-failed`, the rest
;;;                   still told (THE RUN LOOP, below); a wait in one is
;;;                   refused, as anywhere no coroutine runs.  A switch's are
;;;                   told in place, before its take-over.  While a call into
;;;                   the request's code runs on a coroutine (A HANDLER THAT
;;;                   WAITS, below), they are told once the connection's
;;;                   calls have ended, so nothing they let go is still in use
;;; A shell made on credit answers with each handler's answer and `credit`,
;;; and a streaming reader's credit reaches the core through
;;; connection-body-credit!, which no action asks for.  The server never makes
;;; one: the checks do.  A handler that waits is answered on credit on any
;;; shell, its streaming reader credited as it takes each piece (A HANDLER
;;; THAT WAITS, below).
;;;
;;; DEADLINES.  The shell keeps the deadlines of its connections in one wheel,
;;; (http-server wheel), in which each connection keeps one entry, made as it
;;; is adopted.  A deadline is armed at the loop's now, `uv_now`, which never
;;; steps, plus the kind's limit (limits-deadline-ms), never by the wall clock
;;; the Date is made from.  The first is armed as the connection is adopted,
;;; its idle one: the core starts it in idle with that deadline recorded, and
;;; asks for the next ones.  libuv reads the loop's clock once a turn, and
;;; what runs in the turn holds the loop, a handler above all, so the shell
;;; brings the clock up to date (uv-update-time!) as it adopts a connection,
;;; and before each arm and each write, whose Date the loop's time dates: in
;;; run!, ahead of the action's trace.  Like every chez-libuv verb the shell
;;; calls, uv-update-time! is refused off the loop's thread
;;; (`&uv-wrong-thread`), and the shell runs only on it.  ONE TIMER TICKS THEM
;;; ALL, every tick-ms: made when a deadline is first armed, stopped by the
;;; first firing that finds the wheel empty while the server does not drain
;;; (THE DRAIN, below), so an idle server sleeps, started again by the next
;;; arm or drain, and closed once the shell has stopped listening and no
;;; connection is left.  Each time it fires, the wheel is advanced to the
;;; loop's now, each connection whose deadline has passed is ticked, `(tick
;;; now)`, and the server is told the time, as its events say.  A connection
;;; is ticked the first time the timer fires at or after its deadline: never
;;; before it, and within tick-ms of it when the loop runs on time.  A
;;; connection that leaves with no step of the core, closed by handle-close!
;;; or dropped by the reconciliation, is taken out of the wheel there, and one
;;; closing is armed no more.
;;;
;;; THE LISTENER is the server's: `server-step` decides, and the shell
;;; performs.  Each connection the listener takes is offered to the server
;;; with the count of connections open, the table's size, and is served, or
;;; refused and closed at once: none is left waiting on the listener, and none
;;; left open with no one to close it.  A shutdown, or a listener that fails,
;;; closes the listener, and a shell whose server has stopped listening never
;;; listens again.
;;;
;;; THE DRAIN.  A shutdown, or a listener that fails, is told to the server
;;; with the loop's time, brought up to date, and the connections open; so is
;;; each connection's close, with those left, and each one the reconciliation
;;; drops (THE RUN LOOP, below).  The server asks for the connections to be
;;; told to finish, `finish-all`, each dispatched `shutdown-requested`; and at
;;; its deadline for each still open to be closed at once, `force-close-all`,
;;; each through handle-close!.  While the server drains, the timer runs
;;; whatever the wheel holds, so the server is told the time even when no
;;; connection has a deadline armed: one whose handler waits arms none.  A
;;; shell asked to watch the process's signals (shell-watch-signals!) asks the
;;; server to shut down at SIGTERM or SIGINT, through a signal handle each.
;;;
;;; THE DOOR.  Once a switch's 101 is written the core hands the stream over,
;;; and the shell calls the switch's take-over with a transport, (http-server
;;; transport)'s record of verbs, over the connection, which stays in the
;;; table: it counts against max-connections, and its close is
;;; handle-close!'s.  The verbs: a write is one uv-write*! of its own, copied
;;; at the call, never held for the turn's write, its callback told #f or the
;;; errno once it completes; one asked for once the close has been, or the
;;; handle's, is not written, and its callback is told ECANCELED after the
;;; turn, or, the server stopping first, as `serve` returns
;;; (shell-call-deferred!).  Reading starts libuv's reads again with the
;;; taker's callbacks, its end reported once: a stream that has ended starts
;;; none, and the end the core read as the 101 was written, handed over with
;;; the stream, is told to the taker's read-start after the turn.  The close
;;; is staged, as a connection's after its response is: the taker is read
;;; nothing more, but the stream reads on, dropping each read; once no write
;;; is outstanding the write side is shut, and the stream lingers, the linger
;;; deadline armed in the taker's deadline's place, until the client ends, a
;;; read fails or that deadline passes.  A client that has ended is closed
;;; once the writes are out, with no half-close.  From the close on, the
;;; taker's read-stop is ignored, and once the stream lingers its deadline
;;; too.  Until then each write the close waits for has write-timeout-ms, as
;;; the server's own writes have, from the close and again from each write's
;;; end, and the stream is aborted past it.  The abort closes the handle at
;;; once, at any stage, as a taker's raise does, libuv cancelling each write.
;;; The deadline is the connection's one entry in the wheel, armed at the
;;; loop's time brought up to date, as a connection's are, and the timer, as
;;; it fires, calls it for a connection taken where it ticks any other; while
;;; the close's write bound is armed too, the entry is armed at the earlier of
;;; the two, and the later is armed again once the earlier has passed.  The
;;; drain, `finish-all`, runs a taker's drain call, once, where it tells any
;;; other connection to finish, and runs at once one registered while the
;;; server drains; the drain waits for the stream's close, and its deadline
;;; closes it, as any connection.  Its close's callback, whoever closed it,
;;; tells the core, `closed`, then calls the taker's close call, and one
;;; registered after it is run at once.  The taker's code runs in place, in
;;; these callbacks, as a reader's does, and each call into it is guarded,
;;; what it returns dropped: one that raises is logged `taker-failed`, and its
;;; stream closed.
;;;
;;; ONE PROCEDURE CLOSES EVERY HANDLE: handle-close!, the one uv-close! call
;;; (tests/test-close-ownership.sps reads the source to hold it), for a
;;; connection's handle, the listener, and one the server refused.  What a
;;; close does follows the handle, not the caller: chez-libuv runs the
;;; callback of a handle's first close alone, and every close passes the same
;;; one, so a connection's close takes it out of the table and reports
;;; `closed` whoever asked for it.
;;;
;;; WRITE BATCHING.  A write under 4,096 bytes is held: its bytes are copied
;;; at once, behind those held before it, into the connection's chunks, each
;;; new one twice the last's length or the write's, so none is copied again.
;;; What is held goes out as one write once the drain has emptied the queue,
;;; and first when the core asks for a shutdown or a close, or writes 4,096
;;; bytes or more, so the bytes keep the order the core wrote them in.  So a
;;; turn's small pieces of a streamed response, up to the 64 writes the core
;;; lets a stream have outstanding, are one write request of libuv's, where
;;; each would be one, with its `uv_write_t` and its completion.  What is held
;;; goes out too before the drain first calls a producer, so a stream's head
;;; never waits for its pieces: a producer slow to make them delays them, a
;;; turn at a time, but not the head.  The copy is made as a write is held,
;;; not as the turn's write is issued: a producer may hand out one bytevector
;;; again, refilled (docs/bodies.md).  A larger write is copied by
;;; chez-libuv at the call.  The completion reports `write-completed` for each
;;; write it carried, with its byte count, in the order written.
;;;
;;; A TRANSPORT FAILURE IS A `read-error`: a read's error, and a write's or a
;;; shutdown's, whether chez-libuv raises it at the call or reports it at the
;;; completion.  A failed write is settled too, as `write-completed` with each
;;; byte count it carried, once the one `read-error` has closed the
;;; connection; the core settles a write a close cut short in `closing`.  A
;;; write the close itself cancels is reported the same way.
;;;
;;; A BUG CLOSES ITS CONNECTION.  Whatever raises out of a connection's
;;; outermost dispatch drops the actions still queued, and the writes held,
;;; and one of them may have been the close, or the read that would have seen
;;; the client go: the connection is closed before the raise goes on to
;;; chez-libuv and the run loop.  An adoption that fails is closed the same
;;; way.
;;;
;;; THE DATE is made once a second.  The shell's clock is read when a second
;;; of the loop's own time has passed, libuv's milliseconds, brought up to
;;; date before the write (DEADLINES, above); between readings the second is
;;; the last reading plus the loop's time since.  So a response reads the
;;; shell's clock once a second at most.
;;;
;;; THE SCHEDULER.  Each loop has one, (http-server private scheduler)'s, made
;;; by the first shell on it and shared by every shell on it: its turn is its
;;; drain and then one uv-run of the loop, the poll.  A connection's handler
;;; is called from that drain, after libuv's turn: a turn's requests are all
;;; read before any is answered, and no handler runs inside a libuv callback.
;;; A run loop turns it, `shell-turn!`, which guards the turn as the run loop
;;; guards a run (below), taking whatever the drain raises, where no
;;; chez-libuv catches it, as a callback's raise; `loop-turn!` turns it with
;;; no guard.  A handler whose connection has closed before the drain reaches
;;; its call is not called.
;;;
;;; A HANDLER THAT WAITS answers `(awaiting thunk)`, (http-server awaiting)'s.
;;; The thunk runs on a coroutine of its own, so it may wait, and what it
;;; returns is the answer, dispatched on credit, once it has ended, from the
;;; drain: a response or a reader, or awaiting again, which waits again; a
;;; raise is `handler-failed`, logged.  Until the next request's handler is
;;; called, the connection's calls into the handler's code, its reader's
;;; pieces and end and its producer, are each made on a coroutine too, one at
;;; a time, in order (call-waiting!), each event its call brings dispatched
;;; from the drain once it has ended: a streaming reader's piece is credited
;;; once the reader has taken it, so reading waits while it does.  Every other
;;; reader and producer is called in place.  Code on those coroutines waits
;;; with (http-server private waits)'s verbs: the loop's scheduler keeps the
;;; loop's waits, made with the log of the first shell on the loop, which
;;; records a late resume as `late-resume` (R4), and given the loop's clock
;;; and a timer of their own for the sleeps and deadlines, one a loop, closed
;;; with the tick timer by a shell that serves no more (loop-clock!), the
;;; loop's resolver (loop-resolver!), and its inbox opener (loop-outside!).
;;; An outside wait's resume, which any thread may call, posts to the waits'
;;; inbox and sends its wake, on an async handle, one an inbox, made by the
;;; outside wait that opens it; the handle's callback, in the poll, hands
;;; over what was posted, which only wakes.  A send that meets the handle
;;; closed answers #f, never raising.  The last shell on the loop to serve
;;; no more closes the inbox, and its handle through handle-close!
;;; (release-timer!), while the others' outside waits go on: every resume of
;;; it answers #f from then on, as one does whose send met a handle a
;;; teardown closed.  An outside wait once no shell on the loop serves opens
;;; no handle, and its resume answers #f.  A wait goes on when its connection
;;; closes: what it then answers is dropped, and the connection makes no more
;;; calls.  But a close the client makes, its end or a reset, the core tells
;;; as `client-closed`: the request's notice, given to each coroutine its code
;;; runs on, is closed, so the wait its code is in, or else its next, raises
;;; `&client-closed`, once.  A raise of it that the code lets out is no
;;; failure: `handler-failed` is dispatched for the core, which answers
;;; nothing, and is not logged.  The coroutine the handler's thunk runs on,
;;; and those of the thunks it answers `awaiting` with in turn, are the
;;; notice's puller, so the code there may pull the body (the waits library's
;;; `next-body-piece`): the loop's waits are given the shell's puller, which
;;; dispatches the pull's begin, `(body-pulled cap)`, and its credit,
;;; `(body-credit n)`, in place, on the coroutine, unless the connection is
;;; closing.  The core's pieces, end and failure for a pulled body go to the
;;; notice's pull, in place.  A pull's failure the code lets out is no
;;; failure either: the core answers it with the failure's status, and it is
;;; not logged.  A connection's close tells its request's notice, so a pull
;;; not ended raises `&client-closed`.
;;;
;;; THE RUN LOOP.  chez-libuv catches whatever a callback raises, and raises
;;; it again from uv-run composed with `&uv-callback-error`; a raise out of
;;; the drain, a handler call's dispatch, is taken as one.  A raise out of a
;;; procedure told a response's end is that procedure's failure, logged
;;; `on-done-failed` by the shell telling it, whichever shell's run loop
;;; takes it: the loop's teller, shared by every shell on the loop as its
;;; scheduler is, names that shell and the procedures it has still to tell,
;;; which are told then.  So too a raise out of a handler is its failure,
;;; logged `handler-failed` by the shell that called it, whichever shell's
;;; run loop takes it: the loop's caller, shared alike, names the handler's
;;; connection.  A
;;; `&byte-machine-contract` in it is a bug that has poisoned a parser:
;;; logged, the table reconciled, and raised again.  Any other callback error
;;; is logged, the table reconciled, and the loop runs on.
;;; `&byte-machine-contract` derives from `&condition`, not `&error`, but the
;;; composition makes every callback's raise an `&error`, so what keeps a
;;; poisoned parser fatal is that its arm comes before the callback-error arm.
;;; The run loop's own logging cannot take the failure's place: a log that
;;; raises there is ignored.
(library (http-server private shell)
  (export make-shell shell? shell-listen! shell-adopt! shell-shutdown! shell-run! shell-turn!
          shell-run-turns!
          shell-watch-signals! shell-call-deferred!
          loop-turn!
          shell-connections shell-server shell-listener shell-listener-watch shell-timer shell-signals
          shell-deadlines
          shell-accept-through! shell-accept-owed?
          shell-scheduler
          shell-waits-timed
          connection? connection-state connection-tcp connection-violations
          connection-deadline
          connection-close! connection-body-credit!
          wall-clock)
  (import (rnrs)
          (only (chezscheme) current-time time-second time-nanosecond make-ephemeron-eq-hashtable
                call/1cc)
          (libuv)
          (byte-machine runtime)
          (only (byte-machine private conditions) byte-machine-contract-condition?)
          (only (http-server connection) make-conn-state conn-phase conn-body-reader conn-body-pulled?
                conn-producer producer-event)
          (only (http-server request) make-addresses)
          (only (http-server body) body-reader-on-piece body-reader-on-end body-reader-whole?)
          (only (http-server awaiting) awaiting? awaiting-thunk client-closed? body-failed?)
          (only (http-server limits)
                limits-read-buffer-size limits-backlog limits-tick-ms limits-deadline-ms
                limits-listener-watch-turns)
          (http-server wheel)
          (http-server listener-watch)
          (http-server private listener-probe)
          (only (http-server private scheduler)
                make-scheduler scheduler-turn! scheduler-turn-abandoned! scheduler-call! scheduler-spawn!
                scheduler-phase scheduler-feed-begin! scheduler-feed-end! scheduler-waits)
          (only (http-server private waits)
                make-waits waits-clock! waits-fire! waits-timed waits-resolver! waits-outside!
                waits-outside-close! make-notice notice-attach! notice-close! notice-closed?
                notice-puller! notice-closing! notice-body-failure
                waits-puller! pull-piece! pull-end! pull-fail!)
          (only (http-server server) make-server-state server-step server-phase)
          (only (http-server serializer) date-line)
          (only (http-server transport) make-transport)
          (http-server private adapter))

  ;; make-shell :
  ;;   UvLoop (Request -> Response) Limits (-> Nat) (Symbol (Listof Any) -> Any)
  ;;   [(U #f (Connection Symbol Any -> Any)) [Boolean]] -> Shell
  ;; A shell on `loop`: the handler every connection calls, the limits every
  ;; connection is held to and the server's cap and backlog, the clock
  ;; (milliseconds since the epoch, read at most once a second for the
  ;; Date), and the log, called with what happened and its details.  It
  ;; serves what it is offered (shell-adopt!), and listens when it is asked
  ;; to (shell-listen!).  The optional trace is called with each event a
  ;; connection dispatches and each action it runs, as (connection 'event
  ;; datum) and (connection 'action datum), and with each event the server
  ;; steps and each action of its the shell performs, as (shell 'server-event
  ;; datum) and (shell 'server-action datum).  The datum is the event or the
  ;; action itself, not a copy: a trace that keeps it keeps what it holds, a
  ;; response's body among them.  Once a stream is taken (THE DOOR), each
  ;; event libuv brings it is traced as (connection 'door datum): a read,
  ;; `(stream-read bv start end)`, whether the taker's or dropped while its
  ;; close lingers; the end of its reads, `(stream-end why)`, 'eof or the
  ;; errno; a write's completion, `(stream-wrote why)`, #f or the errno; and
  ;; its wheel entry passing, `(stream-passed now)`.  And two stages of its
  ;; close: the half-close as the close lingers, `(stream-shut)`, and the
  ;; handle's close begun, `(stream-close)`.  The cross-shell contract test
  ;; replays the events into the fake's door, and holds the stages to the
  ;; fake's.  Made `on-credit?`, the shell answers with each handler's
  ;; answer and `credit`, `(handler-responded answer credit)`: a streaming
  ;; reader it answers then owes credit for the pieces it is handed, and
  ;; reading waits for connection-body-credit!.
  ;; shell? : Any -> Boolean
  ;; shell-server : Shell -> ServerState — the server's state
  ;; shell-listener : Shell -> (U #f UvTcp)
  ;;   the listener the shell last made, open or closed, or #f if none
  ;; shell-accept-owed? : Shell -> Boolean
  ;;   whether an accept of its listener's failed and has not been tried
  ;;   again to an end: a connection taken, or libuv holding none
  ;; shell-listener-watch : Shell -> (U #f UvPrepare)
  ;;   the prepare handle its listener is watched through, while it listens
  ;;   where the socket can be asked; #f before, after, and elsewhere
  ;; shell-timer : Shell -> (U #f UvTimer)
  ;;   the one timer that ticks its connections' deadlines, running or
  ;;   stopped, from the first deadline armed until the shell has stopped
  ;;   listening and has no connection left; #f before and after
  ;; shell-signals : Shell -> (Listof UvSignal)
  ;;   the signal handles it watches the process's signals through, from
  ;;   shell-watch-signals! until it serves no more; open or closed
  ;; shell-scheduler : Shell -> Scheduler — its loop's (loop-scheduler)
  ;; The limits' tick-ms is its wheel's bucket, and one below 1 is an
  ;; assertion violation (make-wheel's).
  (define-record-type (shell %make-shell shell?)
    (fields loop handler limits clock log trace on-credit? table wheel scheduler
            waits-kept                         ; the box of its loop's waits' timer (loop-clock!)
            outside-kept                       ; its loop's inbox's handle and serving shells (loop-outside!)
            teller                             ; its loop's teller (loop-teller)
            caller                             ; its loop's caller (loop-caller)
            (mutable server)
            (mutable serving?)                  ; counted among its loop's serving shells
            (mutable listener)
            (mutable accept)                    ; what it accepts through, uv-accept! (shell-accept-through!)
            (mutable accept-owed?)              ; an accept failed, and libuv may hold its connection
            (mutable watch)                     ; its listener's watch (listener-watch!), or #f
            (mutable signals)                   ; the signal handles it watches through
            (mutable timer) (mutable ticking?)  ; the timer, and whether it runs
            (mutable read-at) (mutable read-ms)       ; the clock's last reading, and when
            (mutable date-second) (mutable date-line)
            (mutable deferred-front) (mutable deferred-back))) ; a taker's calls deferred to a turn

  (define make-shell
    (case-lambda
      ((loop handler limits clock log) (make-shell loop handler limits clock log #f #f))
      ((loop handler limits clock log trace) (make-shell loop handler limits clock log trace #f))
      ((loop handler limits clock log trace on-credit?)
       (let* ((s (loop-scheduler loop log))
              (kept (hashtable-ref waits-timers loop #f))
              (outside (hashtable-ref outside-wakes loop #f))
              (sh (%make-shell loop handler limits clock log trace (and on-credit? #t) (make-eq-hashtable)
                               (make-wheel (limits-tick-ms limits)) s kept outside (loop-teller loop)
                               (loop-caller loop) (make-server-state 'listening 0 limits #f) #t
                               #f uv-accept! #f #f '() #f #f #f #f #f #f '() '())))
         (vector-set! outside 1 (fx+ (vector-ref outside 1) 1))
         sh))))

  ;; loop-teller : UvLoop -> (Vector (U #f (Listof (Symbol -> Any))) (U #f Symbol) (U #f Shell))
  ;; The loop's teller, made the first time it is asked for and shared by
  ;; every shell on the loop, as its scheduler is: while a shell tells how a
  ;; response ended (tell!), the procedures it has still to tell, how the
  ;; response ended, and the shell; otherwise #f first.  Kept in an
  ;; ephemeron table, so a loop let go takes it with it.
  (define tellers (make-ephemeron-eq-hashtable))
  (define (loop-teller loop)
    (or (hashtable-ref tellers loop #f)
        (let ((t (vector #f #f #f)))
          (hashtable-set! tellers loop t)
          t)))

  ;; loop-caller : UvLoop -> (Vector (U #f Connection))
  ;; The loop's caller, made the first time it is asked for and shared by
  ;; every shell on the loop, as its scheduler is: while a shell's handler
  ;; and its answer run (call-handler!), the connection it was called for,
  ;; whose shell is the calling one; otherwise #f.  Kept in an ephemeron
  ;; table, so a loop let go takes it with it.
  (define callers (make-ephemeron-eq-hashtable))
  (define (loop-caller loop)
    (or (hashtable-ref callers loop #f)
        (let ((c (vector #f)))
          (hashtable-set! callers loop c)
          c)))

  ;; loop-scheduler : UvLoop [(Symbol (Listof Any) -> Any)] -> Scheduler
  ;; The loop's scheduler, made the first time it is asked for: its poll is
  ;; one uv-run of the loop.  Asked for with `log`, by a shell, it keeps the
  ;; loop's waits, made with the first such log (A HANDLER THAT WAITS, the
  ;; header).  Kept in an ephemeron table, so a loop let go takes its
  ;; scheduler with it, though the scheduler's poll holds the loop.
  (define schedulers (make-ephemeron-eq-hashtable))
  (define loop-scheduler
    (case-lambda
      ((loop)
       (or (hashtable-ref schedulers loop #f)
           (let ((s (make-scheduler (lambda (mode) (uv-run loop mode)))))
             (hashtable-set! schedulers loop s)
             s)))
      ((loop log)
       (let ((s (loop-scheduler loop)))
         (unless (scheduler-waits s)
           (let ((w (make-waits s log)))
             (loop-clock! loop w)
             (loop-resolver! loop w)
             (loop-outside! loop w)
             (waits-puller! w pull-begun! pull-credited!)))
         s))))

  ;; loop-clock! : UvLoop Waits -> Void
  ;; Give the loop's waits the loop's clock, brought up to date each time it
  ;; is read, as the shell's deadlines are (DEADLINES, the header), and a
  ;; timer of their own, made the first time it is started, whose callback
  ;; fires them.  Like the tick timer, it is stopped while they have nothing
  ;; armed, so an idle loop sleeps, and closed by a shell on the loop that
  ;; serves no more (release-waits-timer!).  It is kept in `waits-timers`,
  ;; the loop's, as `#(timer)`, or `#(#f)` while it has none.
  (define waits-timers (make-ephemeron-eq-hashtable))
  (define (loop-clock! loop w)
    (let ((kept (vector #f))
          (fire (lambda (t) (waits-fire! w))))
      (hashtable-set! waits-timers loop kept)
      (waits-clock! w
                    (lambda () (uv-update-time! loop) (uv-now loop))
                    (lambda (ms)
                      (unless (vector-ref kept 0) (vector-set! kept 0 (make-uv-timer loop)))
                      (uv-timer-start! (vector-ref kept 0) fire ms 0))
                    (lambda () (let ((timer (vector-ref kept 0)))
                                 (when timer (uv-timer-stop! timer)))))))

  ;; pull-begun! : Connection (U Nat #f) -> Boolean
  ;; The code of the connection's request pulls its body, with `cap`:
  ;; `(body-pulled cap)`, dispatched in place, unless the connection is
  ;; closing.
  (define (pull-begun! c cap)
    (and (not (connection-closing? c))
         (begin (dispatch! c (list 'body-pulled cap)) #t)))

  ;; pull-credited! : Connection Nat -> Void
  ;; The pull has taken `n` more bytes of what it was handed: `(body-credit
  ;; n)`, dispatched in place, unless the connection is closing.
  (define (pull-credited! c n)
    (unless (connection-closing? c)
      (dispatch! c (list 'body-credit n))))

  ;; loop-resolver! : UvLoop Waits -> Void
  ;; Give the loop's waits the loop's resolver: a lookup through
  ;; uv-getaddrinfo!, for stream sockets alone, so that each address a host
  ;; has is answered once, as libuv renders it; a failure by its errno name,
  ;; such as EAI_NONAME.  A name refused at the call (refused-name?) is
  ;; answered `invalid-name` at once, so a lookup raises nothing of
  ;; chez-libuv's on the coroutine that asks it.  The refusal is caught by a
  ;; handler that jumps out on a one-shot continuation: on a coroutine, a
  ;; `guard` would cost far more.  The callback is the library's own, and
  ;; only answers, which only wakes (R1).  A cancel is uv-cancel!'s, best
  ;; effort: a lookup libuv has begun answers anyway.
  (define (loop-resolver! loop w)
    (waits-resolver! w
                     (lambda (host answer!)
                       (call/1cc
                        (lambda (k)
                          (with-exception-handler
                           (lambda (e)
                             (unless (refused-name? e) (raise-continuable e))
                             (answer! 'invalid-name '())
                             (k #f))
                           (lambda ()
                             (uv-getaddrinfo!
                              loop host #f '((socktype . stream))
                              (lambda (err results) (looked-up! answer! err results))))))))
                     (lambda (request) (uv-cancel! request))))

  ;; looked-up! :
  ;;   ((U Symbol #f) (Listof String) -> Any) (U Condition #f) (Listof UvAddrinfo) -> Any
  ;; A lookup's answer, through `answer!`: its error's errno name, such as
  ;; EAI_NONAME, or its addresses as libuv renders them.
  (define (looked-up! answer! err results)
    (if err
        (answer! (errno err) '())
        (answer! #f (map uv-addrinfo-address results))))

  ;; refused-name? : Any -> Boolean
  ;; Whether uv-getaddrinfo! refused the name at the call: libuv's EINVAL,
  ;; for a name empty or over 255 octets, or chez-libuv's own refusal, for
  ;; one with a NUL in it.
  (define (refused-name? e)
    (or (uv-invalid-argument? e)
        (and (uv-errno-error? e) (eq? (uv-errno-error-errno e) 'EINVAL))))

  ;; loop-outside! : UvLoop Waits -> Void
  ;; Give the loop's waits the loop's inbox opener (A HANDLER THAT WAITS, the
  ;; header).  An outside wait that finds no inbox open calls it, on the
  ;; loop's thread, and it makes the inbox's wake: an async handle of its
  ;; own, whose callback, in the poll, delivers what the inbox queued, which
  ;; only wakes coroutines and logs late resumes (R1); a raise from it
  ;; reaches the run loop as any callback's does.  It answers `wake!`, a
  ;; send on that handle (async-sent?), which any thread may call.  Once no
  ;; shell on the loop serves, the loop takes no posts: it makes nothing and
  ;; answers #f, so the waits leave that inbox closed, and nothing is left
  ;; open that no shell would close.  Kept in `outside-wakes`, the loop's,
  ;; as `#(async serving)`: the handle, the last one made, since only the
  ;; latest inbox can be open, or #f once a shell has closed it
  ;; (release-outside!); and how many shells on the loop serve.  A shell is
  ;; counted as it is made, where it begins to serve, and no longer the first
  ;; time release-timer!, which every way a shell stops reaches, finds it
  ;; serving no more, once and for all: no connection left and not
  ;; listening, which it never listens again.
  (define outside-wakes (make-ephemeron-eq-hashtable))
  (define (loop-outside! loop w)
    (let ((kept (vector #f 0)))
      (hashtable-set! outside-wakes loop kept)
      (waits-outside! w
                      (lambda (deliver!)
                        (and (fx>? (vector-ref kept 1) 0)
                             (let ((a (make-uv-async loop (lambda (handle) (deliver!)))))
                               (vector-set! kept 0 a)
                               (lambda () (async-sent? a))))))))

  ;; async-sent? : UvAsync -> Boolean
  ;; Send on `a`, from any thread: #t once sent, or #f if the send raised, as
  ;; it does once `a` has closed (`&uv-handle-closed`), a teardown's close
  ;; among them.  Its other refusals, of a handle whose pointer is gone or a
  ;; failure of libuv's own, mean no wake was sent as well.  It never
  ;; raises: the waits call it holding the inbox's mutex, which a raise
  ;; would leave held, so every post after it would wait for ever.  The
  ;; raise is caught by a handler that jumps out on a one-shot continuation,
  ;; as loop-resolver!'s refusal is, not by a `guard`, which captures two
  ;; and makes a thunk of the body's values: this runs under the mutex that
  ;; every post and the delivery take, and on a coroutine when `register`
  ;; itself calls `resume`.
  (define (async-sent? a)
    (call/1cc
     (lambda (k)
       (with-exception-handler
        (lambda (e) (k #f))
        (lambda () (uv-async-send! a) #t)))))

  ;; shell-waits-timed : Shell -> Nat — how many sleeps and deadlines the
  ;; waits of its loop have armed.
  (define (shell-waits-timed sh) (waits-timed (scheduler-waits (shell-scheduler sh))))

  ;; wall-clock : -> Nat — milliseconds since the epoch, UTC: a shell's clock.
  (define (wall-clock)
    (let ((t (current-time 'time-utc)))
      (+ (* 1000 (time-second t)) (div (time-nanosecond t) 1000000))))

  ;; shell-connections : Shell -> (Listof Connection)
  ;; The connections adopted and not yet closed.  The table maps each one's
  ;; handle to it.
  (define (shell-connections sh)
    (let-values (((handles connections) (hashtable-entries (shell-table sh))))
      (vector->list connections)))

  ;; connection? : Any -> Boolean
  ;; connection-tcp : Connection -> UvTcp
  ;; connection-violations : Connection -> (Listof Action)
  ;;   actions run anywhere but the outermost drain, newest first
  (define-record-type (connection make-connection connection?)
    (fields shell tcp
            (mutable ctx) (mutable parser)
            (mutable front) (mutable back)    ; the queue: front in order, back reversed
            (mutable depth)                   ; the drain, and a feed inside it
            (mutable violations)
            (mutable reading?)
            (mutable closing?)
            (mutable on-data) (mutable on-eof) (mutable on-error)
            (mutable entry)                   ; its deadline's, in the shell's wheel
            (mutable held)                    ; the writes held: their byte counts, newest first
            (mutable chunk) (mutable chunk-end) ; the last chunk they fill, or #f, and where they end in it
            (mutable chunks)                  ; the chunks before it, as spans, newest first
            (mutable producer-called?)        ; whether the drain has called a producer yet
            (mutable waits?)                  ; whether the request's handler answered awaiting
            (mutable calls)                   ; its calls on coroutines to make, in order
            (mutable calling?)                ; whether one of them runs
            (mutable notice)                  ; the request's notice of its client's close, or #f
            (mutable done-later)              ; endings to tell once its calls end, oldest first
            (mutable taker)                   ; once handed off, its taker's (THE DOOR)
            (mutable puller)))                ; the handler's thunk to be the notice's puller, or #f

  ;; connection-state : Connection -> ConnState — the core's state.
  (define (connection-state c) (conn-context-state (connection-ctx c)))

  ;; connection-deadline : Connection -> (U Nat #f)
  ;; The loop's time its deadline passes at, or #f while none is armed.
  (define (connection-deadline c) (wheel-entry-deadline (connection-entry c)))

  ;; shell-deadlines : Shell -> Nat — how many of its connections have a
  ;; deadline armed.
  (define (shell-deadlines sh) (wheel-count (shell-wheel sh)))

  ;; --- the listener -------------------------------------------------------------

  ;; shell-listen! : Shell String Nat -> Nat
  ;; Listen on `host`, an IPv4 or IPv6 literal, and `port`, with the limits'
  ;; backlog, offering each connection the listener takes to the server: the
  ;; port it listens on, the kernel's choice for port 0.  A shell listens on
  ;; one listener at a time, and not at all once its server has stopped
  ;; listening; either is an assertion violation.  A listener that cannot
  ;; listen is closed, the raise goes on, and the shell may listen again.
  ;; An error the listener reports in place of a connection means it has
  ;; stopped (libuv 1.52.1 reports one only on Windows, src/win/tcp.c): the
  ;; server is told, `listener-failed`, and shuts down.  On Unix libuv drops a
  ;; failed accept itself, and when descriptors run out it sheds load by
  ;; accepting and closing whatever waits (src/unix/stream.c), so there the
  ;; shell watches the listener itself (listener-watch!).
  (define (shell-listen! sh host port)
    (unless (eq? (server-phase (shell-server sh)) 'listening)
      (assertion-violation 'shell-listen! "the server has stopped listening" sh))
    (let ((listener (shell-listener sh)))
      (when (and listener (uv-handle-open? listener))
        (assertion-violation 'shell-listen! "the shell listens already" sh)))
    (let ((tcp (make-uv-tcp (shell-loop sh))))
      (shell-listener-set! sh tcp)
      (closing-on-raise sh tcp
        (lambda ()
          (uv-tcp-bind! tcp host port)
          (uv-listen! tcp (limits-backlog (shell-limits sh))
                      (lambda (err)
                        (cond (err (stopping! sh (list 'listener-failed (errno err))))
                              (else
                               (let ((w (shell-watch sh)))
                                 (when w (listener-watch-arrived! (vector-ref w 1))))
                               (let ((client (accept! sh tcp)))
                                 (when client (shell-adopt! sh client)))))))
          (let ((port (uv-tcp-getsockname-port tcp)))
            (listener-watch! sh tcp)     ; last: nothing after it can raise and leave it behind
            port)))))

  (define (shell-listener-watch sh)
    (let ((w (shell-watch sh))) (and w (vector-ref w 0))))

  ;; listener-watch! : Shell UvTcp -> Void
  ;; Watch a listener that listens, where the socket can be asked (Unix): a
  ;; prepare handle whose callback runs once each limits' listener-watch-turns
  ;; turns of the loop, the turns between counted by libuv's side and never
  ;; reaching Scheme, and a listener watch.  A loop that blocks takes no
  ;; turns, so an idle server is not woken.  The shell keeps the handle, the
  ;; watch and the listener's descriptor, which is libuv's and lasts as long
  ;; as the listener is open.  A handle whose start raises is closed, and
  ;; the raise goes on.
  (define (listener-watch! sh tcp)
    (when (listener-probe-supported?)
      (let* ((fd (uv-fileno tcp)) (prepare (make-uv-prepare (shell-loop sh))))
        (closing-on-raise sh prepare
          (lambda ()
            (uv-prepare-start! prepare (lambda (p) (listener-window! sh))
                               (limits-listener-watch-turns (shell-limits sh)))))
        (shell-watch-set! sh (vector prepare (make-listener-watch) fd)))))

  ;; listener-window! : Shell -> Void
  ;; A window of the loop's turns has passed.  If no connection arrived in
  ;; it, the socket is asked whether one waits; one found waiting at two
  ;; windows in a row was passed over by a whole window of turns, so libuv's
  ;; accepts are failing, and the shell accepts once itself to learn why.
  ;; An errno that is the listener's failure is the server's
  ;; `listener-failed`.  A connection that accept took is closed, logged as
  ;; `listener-probe-accepted`: the listener listens after all.
  (define (listener-window! sh)
    (let ((w (shell-watch sh)))
      (when w
        (let ((watch (vector-ref w 1)) (fd (vector-ref w 2)))
          (when (and (listener-watch-window! watch)
                     (eq? (listener-watch-probed! watch (listener-ready? fd)) 'stalled))
            (let ((answer (listener-accept! fd)))
              (case (listener-watch-accepted! watch answer)
                ((failed) (stopping! sh (list 'listener-failed answer)))
                (else (when (eq? answer 'accepted)
                        (log! sh 'listener-probe-accepted '()))))))))))

  ;; accept! : Shell UvTcp -> (U UvTcp #f)
  ;; The connection the listener has taken, or #f, logged as `accept-failed`,
  ;; if it could not be opened.  Where libuv's uv_accept failed, libuv has
  ;; closed the connection's descriptor and listens on (libuv 1.52.1,
  ;; src/unix/stream.c).  Where the accept failed before uv_accept, as
  ;; chez-libuv's does when it cannot make the client's handle, libuv still
  ;; holds the connection, and on Unix polls the listener no more until one
  ;; is accepted (uv__server_io).  The condition does not say which, so
  ;; either way the shell owes an accept, and tries again at its next tick
  ;; (accept-again!), the timer started for it.
  (define (accept! sh listener)
    (guard (e ((transport-condition? e)
               (log! sh 'accept-failed (list (errno e)))
               (shell-accept-owed?-set! sh #t)
               (start-ticking! sh)
               #f))
      ((shell-accept sh) listener)))

  ;; accept-again! : Shell -> Void
  ;; Try the accept the shell owes, at a tick.  A connection libuv held is
  ;; offered to the server as any other, and libuv polls the listener again.
  ;; EAGAIN is libuv holding none: nothing is owed.  Any other failure is
  ;; owed still, and tried at the next tick, unlogged: its first was.  An
  ;; accept is owed only while the listener is open: its close ends the debt
  ;; (listener-close!).
  (define (accept-again! sh)
    (let ((client (guard (e ((transport-condition? e)
                             (when (eq? (errno e) 'EAGAIN) (shell-accept-owed?-set! sh #f))
                             #f))
                    ((shell-accept sh) (shell-listener sh)))))
      (when client
        (shell-accept-owed?-set! sh #f)
        (shell-adopt! sh client))))

  ;; shell-accept-through! : Shell (UvTcp -> UvTcp) -> Void
  ;; Have the shell accept through `accept`, in place of uv-accept!: a
  ;; procedure from the listener to the connection it has taken, which
  ;; raises as uv-accept! does.  A test's way to fail an accept.
  (define (shell-accept-through! sh accept)
    (shell-accept-set! sh accept))

  ;; shell-shutdown! : Shell -> Void
  ;; Ask the server to shut down: it stops listening, refuses what it is
  ;; offered after, and drains (THE DRAIN, the header).
  (define (shell-shutdown! sh)
    (stopping! sh (list 'shutdown-requested)))

  ;; stopping! : Shell (Listof Any) -> Void
  ;; Tell the server it is to stop listening, as `head`, the event's kind
  ;; and its own fields, then the loop's time, brought up to date, and the
  ;; connections open.
  (define (stopping! sh head)
    (let ((loop (shell-loop sh)))
      (uv-update-time! loop)
      (server-dispatch! sh (append head (list (uv-now loop) (hashtable-size (shell-table sh)))))))

  ;; shell-watch-signals! : Shell -> Void
  ;; Ask the server to shut down when the process is sent SIGTERM or SIGINT,
  ;; through a signal handle each, closed once the shell serves no more
  ;; (release-timer!).  Once the last watch of SIGINT has closed, the process
  ;; ends at the next one: chez-libuv leaves its default disposition, not
  ;; Chez's keyboard interrupt.  A shell watches once, while it listens;
  ;; anything else is an assertion violation.  A handle whose start raises is
  ;; closed, and the raise goes on.
  (define (shell-watch-signals! sh)
    (unless (eq? (server-phase (shell-server sh)) 'listening)
      (assertion-violation 'shell-watch-signals! "the server has stopped listening" sh))
    (unless (null? (shell-signals sh))
      (assertion-violation 'shell-watch-signals! "the shell watches signals already" sh))
    (for-each (lambda (name)
                (let ((h (make-uv-signal (shell-loop sh))))
                  (shell-signals-set! sh (cons h (shell-signals sh)))
                  (closing-on-raise sh h
                    (lambda () (uv-signal-start! h name (lambda (signal) (shell-shutdown! sh)))))))
              '(sigterm sigint)))

  ;; shell-adopt! : Shell UvTcp -> (U Connection #f)
  ;; Offer an accepted TCP handle to the server, with the count of
  ;; connections open: served, as a connection, while fewer than the limits'
  ;; max-connections are, or refused, closed at once, answering #f, when that
  ;; many are or the server drains.  The server answers first, `accept` or
  ;; `refuse`, and anything else is an assertion violation.  If anything
  ;; raises before the handle is served, it is closed, so none is left open
  ;; with no one to close it; what the server asks for after its answer, a
  ;; log, runs once the handle is served or closed.
  (define (shell-adopt! sh tcp)
    (let-values (((served rest)
                  (closing-on-raise sh tcp
                    (lambda ()
                      (let ((actions (server-step! sh (list 'connection-arrived
                                                            (hashtable-size (shell-table sh))))))
                        (case (and (pair? actions) (caar actions))
                          ((accept)
                           (server-trace! sh 'server-action (car actions))
                           (values (serve! sh tcp) (cdr actions)))
                          ((refuse)
                           (server-trace! sh 'server-action (car actions))
                           (handle-close! sh tcp)
                           (values #f (cdr actions)))
                          (else (assertion-violation 'shell-adopt!
                                  "the server answered an arrival with neither accept nor refuse"
                                  actions))))))))
      (run-server-actions! sh rest)
      served))

  ;; server-step! : Shell Event -> (Listof Action)
  ;; Step the server with one event, keep the state it leaves, and answer the
  ;; actions it asks for.
  (define (server-step! sh event)
    (server-trace! sh 'server-event event)
    (let-values (((s actions) (server-step (shell-server sh) event)))
      (shell-server-set! sh s)
      actions))

  ;; server-trace! : Shell Symbol Any -> Void
  (define (server-trace! sh kind datum)
    (let ((trace (shell-trace sh)))
      (when trace (trace sh kind datum))))

  ;; server-dispatch! : Shell Event -> Void — an event that brings no handle.
  ;; A server that has stopped listening, with no connection left, takes the
  ;; timer with it (release-timer!).
  (define (server-dispatch! sh event)
    (run-server-actions! sh (server-step! sh event))
    (release-timer! sh))

  ;; run-server-actions! : Shell (Listof Action) -> Void — in order.
  (define (run-server-actions! sh actions)
    (unless (null? actions)
      (server-run! sh (car actions))
      (run-server-actions! sh (cdr actions))))

  ;; server-run! : Shell Action -> Void
  ;; A server action that brings no handle: close the listener; tell each
  ;; connection to finish, the timer started, to run while the server
  ;; drains (THE DRAIN, the header); close each connection; or log.  An
  ;; arrival's `accept` or `refuse` is taken with its handle, in
  ;; shell-adopt!; anything else here is an assertion violation, so an
  ;; action the shell cannot perform is never dropped.
  (define (server-run! sh a)
    (server-trace! sh 'server-action a)
    (case (car a)
      ((close-listener) (listener-close! sh))
      ((finish-all)
       (start-ticking! sh)
       (each-connection! sh (lambda (c)
                              (if (connection-taker c)
                                  (taker-drain! c)
                                  (dispatch! c '(shutdown-requested))))))
      ((force-close-all) (each-connection! sh connection-close!))
      ((log) (log! sh (cadr a) (cddr a)))
      (else (assertion-violation 'server-run! "not an action the shell performs here" a))))

  ;; each-connection! : Shell (Connection -> Any) -> Void
  ;; `proc` for each connection open, each under its own guard, so one that
  ;; raises keeps none of the rest from its turn; its dispatch has closed
  ;; it.  Once every one has had it, the raise kept goes on (kept-raise).
  (define (each-connection! sh proc)
    (let ((raised #f))
      (for-each (lambda (c) (guard (e (#t (set! raised (kept-raise raised e)))) (proc c)))
                (shell-connections sh))
      (when raised (raise raised))))

  ;; kept-raise : (U #f Condition) Condition -> Condition
  ;; Of the raise kept from calls made in turn and a new one, the one to
  ;; raise once all are made: the first, unless the new one is a
  ;; byte-machine contract condition and the first is not, since the run
  ;; loop keeps those fatal (THE RUN LOOP, the header).
  (define (kept-raise kept e)
    (if (or (not kept)
            (and (byte-machine-contract-condition? e) (not (byte-machine-contract-condition? kept))))
        e
        kept))

  ;; listener-close! : Shell -> Void
  ;; Close the listener, if the shell has one, and first its watch's handle:
  ;; the descriptor the watch asks is the listener's, and is gone with it.
  ;; The listener's close closes a connection libuv held for it, so the
  ;; shell owes no accept.
  (define (listener-close! sh)
    (shell-accept-owed?-set! sh #f)
    (let ((w (shell-watch sh)))
      (when w
        (shell-watch-set! sh #f)
        (handle-close! sh (vector-ref w 0))))
    (let ((tcp (shell-listener sh)))
      (when tcp (handle-close! sh tcp))))

  ;; serve! : Shell UvTcp -> Connection
  ;; Serve an accepted TCP handle: the core in idle, holding the connection's
  ;; addresses (connection-addresses), a parser of its own, the
  ;; connection in the table, its idle deadline armed at the loop's time
  ;; brought up to date, Nagle's algorithm off, and reading started with the
  ;; limits' buffer.  Nagle's algorithm would hold a response's last partial
  ;; segment until the client acknowledged the ones before it, and the shell
  ;; writes each response whole, in one write; a socket that refuses the
  ;; option has already failed, which reading will report.  A start that
  ;; raises goes on to shell-adopt!, which closes the handle.
  (define (serve! sh tcp)
    (let ((c (make-connection sh tcp #f #f '() '() 0 '() #f #f #f #f #f #f '() #f 0 '() #f #f '() #f #f '() #f #f)))
      (connection-entry-set! c (make-wheel-entry c))
      (connection-ctx-set! c (make-conn-context
                              (make-conn-state 'idle 'idle #f 0 0 #f #f (shell-limits sh)
                                               (connection-addresses tcp))
                              (lambda (actions) (enqueue! c actions))))
      (connection-parser-set! c (make-conn-parser (connection-ctx c)))
      (connection-on-data-set! c (lambda (bv start end) (dispatch! c (list 'bytes-arrived bv start end))))
      (connection-on-eof-set! c (lambda () (dispatch! c '(eof))))
      (connection-on-error-set! c (lambda (e) (dispatch! c (list 'read-error (errno e)))))
      (hashtable-set! (shell-table sh) tcp c)
      (uv-update-time! (shell-loop sh))
      (arm! c 'idle)
      (guard (e ((transport-condition? e) (values)))
        (uv-tcp-nodelay! tcp #t))
      (uv-read-start! tcp (connection-on-data c) (connection-on-eof c) (connection-on-error c)
                      (limits-read-buffer-size (shell-limits sh)))
      (connection-reading?-set! c #t)
      c))

  ;; connection-addresses : UvTcp -> Addresses
  ;; Both ends of an accepted connection, read once, as it is served, which
  ;; every request on it holds: the peer's, uv-tcp-peer-address's, and this
  ;; end's, the one it came in on, uv-tcp-sockname-address's.  An end whose
  ;; read fails is #f, address and port, and the connection is served all
  ;; the same: a peer that has reset the connection already has no address
  ;; to read, and reading will report the reset.
  (define (connection-addresses tcp)
    (let-values (((remote-address remote-port) (end-of tcp uv-tcp-peer-address))
                 ((local-address local-port) (end-of tcp uv-tcp-sockname-address)))
      (make-addresses remote-address remote-port local-address local-port)))

  ;; end-of : UvTcp (UvTcp -> (values (U String #f) Nat)) -> (values (U String #f) (U Nat #f))
  ;; One end of `tcp` as `read` reads it, or #f twice if the read fails.
  (define (end-of tcp read)
    (guard (e ((transport-condition? e) (values #f #f)))
      (read tcp)))

  ;; --- the message loop ---------------------------------------------------------

  ;; dispatch! : Connection Event -> Void
  ;; Step the core with one event and queue its actions, then drain the queue
  ;; unless a drain or a feed is under way (dispatch-outermost!).
  (define (dispatch! c event)
    (if (fx=? (connection-depth c) 0)
        (dispatch-outermost! c event)
        (step! c event)))

  ;; dispatch-outermost! : Connection Event -> Void
  ;; The step and the drain under one handler, which, if anything raises,
  ;; abandons the drain (abandon-drain!), closes the connection and raises
  ;; again, at the raise, before any unwinding.  A guard and a dynamic-wind
  ;; around the drain cost about 500 B a dispatch, three a request; the
  ;; handler, with-exception-handler's, about 200, and no more where the
  ;; stack is deep, since it captures no continuation.
  (define (dispatch-outermost! c event)
    (let ((phase (scheduler-phase)))
      (with-exception-handler
       (lambda (e)
         (abandon-drain! c phase)
         (handle-close! (connection-shell c) (connection-tcp c))
         (raise e))
       (lambda () (step! c event) (drain! c)))))

  ;; step! : Connection Event -> Void — the core's step, its actions queued.
  (define (step! c event)
    (trace! c 'event event)
    (enqueue! c (conn-context-step! (connection-ctx c) event)))

  ;; closing-on-raise : Shell UvHandle (-> Any ...) -> Any ...
  ;; Run `thunk`; if it raises, close the handle and raise again.
  (define (closing-on-raise sh h thunk)
    (guard (e (#t (handle-close! sh h) (raise e)))
      (thunk)))

  ;; enqueue! : Connection (Listof Action) -> Void — behind what is queued.
  (define (enqueue! c actions)
    (connection-back-set! c (fold-left (lambda (acc a) (cons a acc)) (connection-back c) actions)))

  ;; dequeue! : Connection -> (U #f Action) — the oldest queued action.
  (define (dequeue! c)
    (when (null? (connection-front c))
      (connection-front-set! c (reverse (connection-back c)))
      (connection-back-set! c '()))
    (let ((front (connection-front c)))
      (and (pair? front)
           (begin (connection-front-set! c (cdr front)) (car front)))))

  ;; drain! : Connection -> Void
  ;; Run the queue, in order, and once it is empty send the writes held
  ;; (flush!), until nothing is queued or held: a write that fails at the
  ;; call queues what its failure dispatches.  A drain starts having called
  ;; no producer (run!'s `notify-producer`).  It runs only from the
  ;; outermost dispatch, at depth 0, whose handler abandons it if anything
  ;; raises (abandon-drain!); ended so, it has nothing left to put back.
  (define (drain! c)
    (connection-depth-set! c 1)
    (connection-producer-called?-set! c #f)
    (let loop ()
      (let ((a (dequeue! c)))
        (cond (a (run! c a) (loop))
              ((pair? (connection-held c)) (flush! c) (loop)))))
    (connection-depth-set! c 0))

  ;; abandon-drain! : Connection Symbol -> Void
  ;; A raise abandons the dispatch it came from: the depth is 0 again, the
  ;; scheduler's phase `phase`, the one before the dispatch, which a feed
  ;; the raise came out of left 'in-parser (feed!), and what is still queued
  ;; or held is dropped.  But not a request's ending: the core has marked
  ;; the request done and handed over its procedures, so each
  ;; `response-done` still queued is told from the scheduler's drain.
  (define (abandon-drain! c phase)
    (let ((endings (filter (lambda (a) (eq? (car a) 'response-done))
                           (append (connection-front c) (reverse (connection-back c))))))
      (connection-depth-set! c 0)
      (scheduler-feed-end! phase)
      (connection-front-set! c '())
      (connection-back-set! c '())
      (drop-held! c)
      (for-each (lambda (a)
                  (scheduler-call! (shell-scheduler (connection-shell c))
                                   (lambda () (call-done! c (cadr a) (caddr a)))))
                endings)))

  ;; run! : Connection Action -> Void
  ;; Record a violation if the action runs anywhere but the outermost drain,
  ;; then perform it.  An arm or a write reads the loop's time, for its
  ;; deadline or its Date, so the loop's clock is brought up to date first,
  ;; before the trace, which then reads the time the action does.
  (define (run! c a)
    (unless (fx=? (connection-depth c) 1)
      (connection-violations-set! c (cons a (connection-violations c))))
    (when (memq (car a) '(arm-deadline write))
      (uv-update-time! (shell-loop (connection-shell c))))
    (trace! c 'action a)
    (case (car a)
      ((feed-parser) (feed! c (cadr a) (caddr a) (cadddr a)))
      ((resume-parser)
       ;; The request answered, its code runs no more: its notice goes.
       (connection-notice-set! c #f)
       (parser-resume! (connection-parser c)))
      ((call-handler) (call-handler! c (cadr a)))
      ((deliver-body) (deliver-body! c (cdr a)))
      ((deliver-body-end) (deliver-body-end! c))
      ((deliver-body-failed)
       (when (conn-body-pulled? (connection-state c))
         (pull-fail! (request-notice c) (cadr a) (caddr a))))
      ((notify-producer)
       (unless (connection-producer-called? c)
         (connection-producer-called?-set! c #t)
         (flush! c))
       (notify-producer! c))
      ((write) (write! c (cadr a) (caddr a)))
      ((read-stop) (read-stop! c))
      ((read-start) (read-start! c))
      ((shutdown) (flush! c) (shutdown! c))
      ((close) (flush! c) (connection-close! c))
      ((log) (log! (connection-shell c) (cadr a) (cddr a)))
      ((arm-deadline) (arm! c (cadr a)))
      ((disarm-deadline) (disarm! c))
      ((hand-off) (hand-off! c (cadr a) (caddr a) (cadddr a)))
      ((client-closed) (notice-close! (request-notice c)))
      ((response-done) (call-done! c (cadr a) (caddr a)))
      (else (values))))

  ;; call-done! : Connection Symbol (Listof (Symbol -> Any)) -> Void
  ;; Each procedure told `how`: from the scheduler's drain (tell-later!);
  ;; while a call into the request's code runs on a coroutine, once the
  ;; connection's calls have ended (next-call!), so that nothing a procedure
  ;; lets go is still in use by code that waits; and a switch's in place
  ;; (tell-done!), before its take-over is called.
  (define (call-done! c how procs)
    (cond ((connection-calling? c)
           (connection-done-later-set! c (append (connection-done-later c) (list (cons how procs)))))
          ((eq? (conn-phase (connection-state c)) 'handed-off)
           (tell-done! (connection-shell c) how procs))
          (else (tell-later! (connection-shell c) how procs))))

  ;; tell-later! : Shell Symbol (Listof (Symbol -> Any)) -> Void
  ;; Each procedure told `how` (tell!) from the scheduler's drain, after
  ;; libuv's turn, through the shell's own queue (defer!).
  (define (tell-later! sh how procs)
    (defer! sh (lambda () (tell! sh how procs))))

  ;; tell! : Shell Symbol (Listof (Symbol -> Any)) -> Void
  ;; Each procedure told `how`, in order, on no coroutine, so it cannot
  ;; wait, while the loop's teller names the shell and the procedures not
  ;; yet told, so the run loop's guard takes a raise out of one as its
  ;; failure (told-failed!): a guard of the telling's own, a one-shot
  ;; continuation and a handler, would cost a request 0.5 KB or more.
  (define (tell! sh how procs)
    (let ((t (shell-teller sh)))
      (vector-set! t 1 how)
      (vector-set! t 2 sh)
      (let each ((procs procs))
        (if (null? procs)
            (begin (vector-set! t 0 #f) (vector-set! t 2 #f))
            (begin (vector-set! t 0 (cdr procs))
                   ((car procs) how)
                   (each (cdr procs)))))))

  ;; told-failed! : Shell Any (Any -> Boolean) -> Boolean
  ;; A procedure tell! called raised `e`, taken by `sh`'s run loop's guard:
  ;; logged `on-done-failed` by the shell telling it, and the rest told,
  ;; under the run loop's guard again (run-guarded), so a raise among them
  ;; is taken so in turn.
  (define (told-failed! sh e callback?)
    (let* ((t (shell-teller sh)) (rest (vector-ref t 0)) (how (vector-ref t 1)) (teller (vector-ref t 2)))
      (vector-set! t 0 #f)
      (vector-set! t 2 #f)
      (log-quietly! teller 'on-done-failed (list e))
      (run-guarded sh (lambda () (tell! teller how rest) #t) callback?)))

  ;; tell-done! : Shell Symbol (Listof (Symbol -> Any)) -> Void
  ;; Each procedure told `how`, in order, in place, on no coroutine, so it
  ;; cannot wait.  What one raises is logged `on-done-failed` and changes
  ;; nothing: the rest are still told.  The raise is caught by a handler
  ;; that jumps out on a one-shot continuation, which costs less than a
  ;; `guard` inside libuv's callbacks, where the stack is deep.
  (define (tell-done! sh how procs)
    (for-each (lambda (p)
                (call/1cc
                 (lambda (k)
                   (with-exception-handler
                    (lambda (e) (log-quietly! sh 'on-done-failed (list e)) (k #f))
                    (lambda () (p how))))))
              procs))

  ;; told-later! : Connection -> Void
  ;; The endings put off while a call ran (call-done!), told from the
  ;; scheduler's drain, oldest first.
  (define (told-later! c)
    (let ((later (connection-done-later c)))
      (unless (null? later)
        (connection-done-later-set! c '())
        (for-each (lambda (d) (tell-later! (connection-shell c) (car d) (cdr d))) later))))

  ;; request-notice : Connection -> Notice
  ;; The notice of the request in flight, which tells its code the client has
  ;; closed: the one its code's coroutines were given, or else a new one,
  ;; given to those its code starts later.  It goes as the parser resumes for
  ;; the next request, so an idle connection holds none.
  (define (request-notice c)
    (or (connection-notice c)
        (let ((n (make-notice c)))
          (connection-notice-set! c n)
          n)))

  (define (trace! c kind datum)
    (let ((trace (shell-trace (connection-shell c))))
      (when trace (trace c kind datum))))

  ;; door-trace! : Connection Datum -> Void  (syntax)
  ;; An event of a taken stream's, traced as `(c 'door datum)` (make-shell's
  ;; trace), `datum` made only when the shell has a trace: a server, which
  ;; has none, makes nothing per read.
  (define-syntax door-trace!
    (syntax-rules ()
      ((_ c datum) (let ((trace (shell-trace (connection-shell c))))
                     (when trace (trace c 'door datum))))))

  (define (log! sh what details) ((shell-log sh) what details))

  ;; --- the executors ------------------------------------------------------------

  ;; feed! : Connection Bytevector Nat Nat -> Void
  ;; Feed the parser bv[start, end), counting the feed in the depth, and in
  ;; the scheduler's phase 'in-parser (R5), then dispatch its result as the
  ;; adapter builds it: the status, where the parser is, where to resume, the
  ;; code of its error or its pause, and the span an error abandoned.  The
  ;; phase is set and left with no closure, so a feed allocates nothing for
  ;; it; a raise out of the feed leaves it to the drain (drain!).
  (define (feed! c bv start end)
    (connection-depth-set! c (fx+ (connection-depth c) 1))
    (let* ((phase (scheduler-feed-begin!))
           (r (parser-feed! (connection-parser c) bv start end)))
      (scheduler-feed-end! phase)
      (connection-depth-set! c (fx- (connection-depth c) 1))
      (dispatch! c (parser-result-event r))))

  ;; call-handler! : Connection Request -> Void
  ;; The handler called from the scheduler's drain, after libuv's turn: its
  ;; answer, and `credit` after it on a shell made on credit, dispatched
  ;; there, the turn's guard taking a raise out of the dispatch as a
  ;; callback's (shell-turn!).  While the handler and its answer run, the
  ;; loop's caller names the connection, so the run loop's guard, whichever
  ;; shell's turns the drain, takes a raise out of them as the handler's
  ;; failure (handler-failed!): a guard of the call's own would cost every
  ;; request 288 B and more.  A connection that has closed before the drain
  ;; reaches the call has its handler called no more, as a waiting
  ;; connection's calls are not made (next-call!).
  (define (call-handler! c request)
    (let ((sh (connection-shell c)))
      (connection-waits?-set! c #f)
      (scheduler-call! (shell-scheduler sh)
        (lambda ()
          (unless (connection-closing? c)
            (vector-set! (shell-caller sh) 0 c)
            (let ((event (answered c ((shell-handler sh) request) #t)))
              (vector-set! (shell-caller sh) 0 #f)
              (when event (dispatch! c event))))))))

  ;; handler-failed! : Shell Any (Any -> Boolean) -> Void
  ;; The handler call-handler! called, or its answer, raised `e`, taken by
  ;; `sh`'s run loop's guard: logged `handler-failed` by the shell that
  ;; called it and dispatched to its connection as `(handler-failed e)`,
  ;; under the run loop's guard again (run-guarded), so a raise from the log
  ;; or the dispatch is taken as a callback's.  What the drain had still to
  ;; run runs at the next turn.
  (define (handler-failed! sh e callback?)
    (let* ((caller (shell-caller sh)) (c (vector-ref caller 0)))
      (vector-set! caller 0 #f)
      (run-guarded sh
                   (lambda ()
                     (log! (connection-shell c) 'handler-failed (list e))
                     (dispatch! c (list 'handler-failed e))
                     #t)
                   callback?)))

  ;; answered : Connection Any Boolean -> (U Event #f)
  ;; The event an answer brings, the handler's or, not `handler?`, a
  ;; reader's at its end: `(handler-responded answer)`, and `credit` after
  ;; the handler's on a shell made on credit or once the handler waits, for
  ;; the reader it may be; or, for `awaiting`, none yet: its thunk is called
  ;; on a coroutine (call-waiting!), and its answer answered so in turn.
  (define (answered c a handler?)
    (cond
     ((awaiting? a)
      (connection-waits?-set! c #t)
      (when handler? (connection-puller-set! c (awaiting-thunk a)))
      (call-waiting! c (awaiting-thunk a) (lambda (v) (answered c v handler?)))
      #f)
     ((and handler? (or (connection-waits? c) (shell-on-credit? (connection-shell c))))
      (list 'handler-responded a 'credit))
     (else (list 'handler-responded a))))

  ;; call-waiting! : Connection (-> Any) (Any -> (U Event #f)) -> Void
  ;; Call `thunk` on a coroutine, after the connection's calls before it, the
  ;; request's notice given to it, and naming it the notice's puller if it is
  ;; the handler's thunk (answered): once it has ended, the event `->event`
  ;; makes of its value is dispatched, from the drain, or `handler-failed`,
  ;; logged, if either raised, unless what it raised is the close the notice
  ;; told, or the pull's failure; then the next call starts.  A connection closing makes no more.  A
  ;; raise out of the dispatch goes to the turn's guard (shell-turn!), having
  ;; closed the connection, whose calls then matter no more.
  (define (call-waiting! c thunk ->event)
    (connection-calls-set! c (append (connection-calls c) (list (cons thunk ->event))))
    (unless (connection-calling? c) (next-call! c)))

  ;; next-call! : Connection -> Void — start the oldest call waiting, if any.
  (define (next-call! c)
    (let ((calls (connection-calls c)))
      (cond
       ((or (null? calls) (connection-closing? c))
        (connection-calls-set! c '())
        (connection-calling?-set! c #f)
        (told-later! c))
       (else
        (let ((call (car calls)) (sh (connection-shell c)) (n (request-notice c)))
          (connection-calls-set! c (cdr calls))
          (connection-calling?-set! c #t)
          (let ((co (scheduler-spawn! (shell-scheduler sh) (car call)
                      (lambda (kind v)
                        (let ((event (guard (e (#t (unless (or (told-close? c e) (told-failure? c e))
                                                     (log! sh 'handler-failed (list e)))
                                                   (list 'handler-failed e)))
                                       (if (eq? kind 'raised)
                                           (raise v)
                                           ((cdr call) v)))))
                          (when (and event (not (connection-closing? c)))
                            (dispatch! c event)))
                        (next-call! c)))))
            (notice-attach! co n)
            (when (eq? (car call) (connection-puller c))
              (connection-puller-set! c #f)
              (notice-puller! n co))))))))

  ;; told-close? : Connection Any -> Boolean
  ;; `e` is the raise of the close the request's notice told.
  (define (told-close? c e)
    (and (client-closed? e)
         (let ((n (connection-notice c))) (and n (notice-closed? n)))))

  ;; told-failure? : Connection Any -> Boolean
  ;; `e` is the raise of the request's pulled body's failure.
  (define (told-failure? c e)
    (and (body-failed? e)
         (let ((n (connection-notice c))) (and n (eq? e (notice-body-failure n))))))

  ;; deliver-body! : Connection (List Bytevector Nat Nat) -> Void
  ;; Hand `span`, bv[start, end), to the reader the core is handing the body
  ;; to; if the reader raises, `handler-failed`, logged.  With no reader,
  ;; nothing: the core let it go after this piece was asked for.  The reader
  ;; of a handler that waits takes it on a coroutine (call-waiting!), and a
  ;; streaming one is then credited with it, `(body-credit n)`.  What the
  ;; piece answers is not read, so it may answer no values, as one that
  ;; ends with a sleep does: the coroutine answers #t after it.  A pulled
  ;; body's piece goes to the request's pull, in place.
  (define (deliver-body! c span)
    (let ((r (conn-body-reader (connection-state c)))
          (bv (car span)) (start (cadr span)) (end (caddr span)))
      (if (conn-body-pulled? (connection-state c))
          (pull-piece! (request-notice c) span)
      (when r
        (if (connection-waits? c)
            (call-waiting! c (lambda ()
                               (when (eq? (conn-body-reader (connection-state c)) r)
                                 ((body-reader-on-piece r) bv start end))
                               #t)
                           (lambda (v) (and (not (body-reader-whole? r))
                                            (list 'body-credit (- end start)))))
            (guard (e (#t (log! (connection-shell c) 'handler-failed (list e))
                          (dispatch! c (list 'handler-failed e))))
              ((body-reader-on-piece r) bv start end)))))))

  ;; deliver-body-end! : Connection -> Void
  ;; The reader's end: its response as `handler-responded` (answered), or,
  ;; if it raises, `handler-failed`, logged; on a coroutine for a handler
  ;; that waits (call-waiting!).  A pulled body's end goes to the pull.
  (define (deliver-body-end! c)
    (let ((r (conn-body-reader (connection-state c))))
      (if (conn-body-pulled? (connection-state c))
          (pull-end! (request-notice c))
      (when r
        (if (connection-waits? c)
            (call-waiting! c (body-reader-on-end r) (lambda (v) (answered c v #f)))
            (let ((event (guard (e (#t (log! (connection-shell c) 'handler-failed (list e))
                                       (list 'handler-failed e)))
                           (answered c ((body-reader-on-end r)) #f))))
              (when event (dispatch! c event))))))))

  ;; notify-producer! : Connection -> Void
  ;; The producer the core writes a response's body from, called for its
  ;; next piece: its answer as `handler-body-chunk` or `handler-body-end`,
  ;; or, if it raises or answers neither, `handler-failed`, logged.  With no
  ;; producer, nothing: the core let it go after the piece was asked for.
  ;; The producer of a handler that waits is called on a coroutine
  ;; (call-waiting!).
  (define (notify-producer! c)
    (let ((p (conn-producer (connection-state c))))
      (when p
        (if (connection-waits? c)
            (call-waiting! c p producer-event)
            (dispatch! c (guard (e (#t (log! (connection-shell c) 'handler-failed (list e))
                                       (list 'handler-failed e)))
                           (producer-event (p))))))))

  ;; write! : Connection (Listof Segment) Nat -> Void
  ;; A write of `nbytes`, the Date slot filled: held for the turn's one
  ;; write if under held-below bytes (hold!), or else one uv-write*! of its
  ;; own, after the writes held (flush!), which copies its segments at the
  ;; call.
  (define (write! c segments nbytes)
    (let ((line (current-date-line (connection-shell c))))
      (cond ((fx<? nbytes held-below) (hold! c segments line nbytes))
            (else
             (flush! c)
             (send! c (map (lambda (seg) (if (eq? seg 'date) line seg)) segments)
                    (list nbytes))))))

  ;; A write under this many bytes is held (WRITE BATCHING, the header):
  ;; gathered, pieces below it stream faster on Linux and on Darwin, and
  ;; pieces of 16 KiB slower on Linux.
  (define held-below 4096)

  ;; hold! : Connection (Listof Segment) Bytevector Nat -> Void
  ;; Hold a write of `nbytes`: copy its segments' bytes, the Date slot's as
  ;; `line`, behind those held, into the last chunk if they fit, or else
  ;; into a new one, twice the last's length or the write's, whichever is
  ;; more.  A chunk's bytes are never copied again, and the first chunk is
  ;; the first write's own length, so a turn that holds one write holds its
  ;; bytes and no more.  The copy is a loop of its own, not fold-left's,
  ;; whose procedure would be a closure made for every write held.
  (define (hold! c segments line nbytes)
    (let* ((last (connection-chunk c))
           (end (connection-chunk-end c))
           (chunk (if (and last (fx<=? (fx+ end nbytes) (bytevector-length last)))
                      last
                      (begin
                        (when last
                          (connection-chunks-set! c (cons (list last 0 end) (connection-chunks c))))
                        (let ((new (make-bytevector
                                    (if last (fxmax nbytes (fx* 2 (bytevector-length last))) nbytes))))
                          (connection-chunk-set! c new)
                          new)))))
      (connection-chunk-end-set! c
        (let copy ((segments segments) (at (if (eq? chunk last) end 0)))
          (if (null? segments)
              at
              (let ((seg (car segments)))
                (copy (cdr segments)
                      (cond ((eq? seg 'date) (copy-span! line 0 (bytevector-length line) chunk at))
                            ((bytevector? seg) (copy-span! seg 0 (bytevector-length seg) chunk at))
                            (else (copy-span! (car seg) (cadr seg) (caddr seg) chunk at))))))))
      (connection-held-set! c (cons nbytes (connection-held c)))))

  ;; copy-span! : Bytevector Nat Nat Bytevector Nat -> Nat
  ;; Copy bv[start, end) into `out` at `at`, answering where the copy ends.
  (define (copy-span! bv start end out at)
    (bytevector-copy! bv start out at (fx- end start))
    (fx+ at (fx- end start)))

  ;; flush! : Connection -> Void
  ;; Send the writes held as one write of their chunks' spans, and hold
  ;; none.
  (define (flush! c)
    (let ((held (connection-held c)))
      (unless (null? held)
        (let ((spans (reverse (cons (list (connection-chunk c) 0 (connection-chunk-end c))
                                    (connection-chunks c)))))
          (drop-held! c)
          (send! c spans (reverse held))))))

  ;; drop-held! : Connection -> Void — hold no write.
  (define (drop-held! c)
    (connection-held-set! c '())
    (connection-chunk-set! c #f)
    (connection-chunk-end-set! c 0)
    (connection-chunks-set! c '()))

  ;; send! : Connection (Listof Segment) (Listof Nat) -> Void
  ;; One uv-write*! of `segments`, which carries writes of `counts` bytes, in
  ;; the order written.  A raise at the call is a failure, as one at the
  ;; completion is (write-done).
  (define (send! c segments counts)
    (let ((done (write-done c counts)))
      (guard (e ((transport-condition? e) (done e)))
        (uv-write*! (connection-tcp c) segments done))))

  ;; write-done : Connection (Listof Nat) -> ((U #f Condition) -> Void)
  ;; The completion of a write that carried writes of `counts` bytes, in the
  ;; order written, which keeps their byte counts and nothing of their
  ;; bytes: `write-completed` for each, after one `read-error` if the write
  ;; failed.
  (define (write-done c counts)
    (lambda (err)
      (when err (dispatch! c (list 'read-error (errno err))))
      (for-each (lambda (n) (dispatch! c (list 'write-completed n))) counts)))

  ;; read-stop! / read-start! : Connection -> Void
  ;; Reading changes only when it is not already what the action asks.  A
  ;; stop races a close only if the handle is no longer open, and a closed
  ;; handle reads nothing.
  (define (read-stop! c)
    (when (connection-reading? c)
      (connection-reading?-set! c #f)
      (when (uv-handle-open? (connection-tcp c))
        (uv-read-stop! (connection-tcp c)))))

  (define (read-start! c)
    (unless (or (connection-reading? c) (connection-closing? c))
      (connection-reading?-set! c #t)
      (guard (e ((transport-condition? e) (dispatch! c (list 'read-error (errno e)))))
        (uv-read-start! (connection-tcp c)
                        (connection-on-data c) (connection-on-eof c) (connection-on-error c)))))

  ;; shutdown! : Connection -> Void — the half-close.
  (define (shutdown! c)
    (guard (e ((transport-condition? e) (dispatch! c (list 'read-error (errno e)))))
      (uv-shutdown! (connection-tcp c)
                    (lambda (err)
                      (dispatch! c (if err (list 'read-error (errno err)) '(shutdown-completed)))))))

  ;; --- the door -----------------------------------------------------------------

  ;; What a taker has registered for its stream, and how far the stream has
  ;; gone: its deadline's call, its drain call, its close call, its writes
  ;; outstanding, whether its close has been asked for, whether its drain
  ;; call has run, whether the stream has closed, the notice its waits are
  ;; told the close by, once a take-over has answered `awaiting` (#f until
  ;; then), whether the client's end, or a read error, has come, and
  ;; whether the stream lingers; the instants, by the loop's clock, its own
  ;; deadline passes at and its close's write bound does, each #f when none
  ;; is armed; and the end the core handed over, 'eof, until the taker is
  ;; told it at its read-start, else #f.
  (define-record-type taker
    (fields (mutable on-passed) (mutable on-drain) (mutable on-close)
            (mutable writes) (mutable closing?) (mutable drained?) (mutable closed?)
            (mutable notice) (mutable ended?) (mutable lingering?)
            (mutable due) (mutable bound) (mutable unheard))
    (protocol (lambda (new) (lambda () (new #f #f #f 0 #f #f #f #f #f #f #f #f #f)))))

  ;; hand-off! : Connection (Transport Bytevector -> Any) (U #f (List Bytevector Nat Nat)) Boolean -> Void
  ;; The 101 is written: call the switch's take-over with a transport over
  ;; the connection and a copy of the bytes handed over, empty when none
  ;; were.  A client's end the core read as the 101 was written, `ended?`,
  ;; is the taker's: the stream has ended, and its read-start is told it
  ;; (taker-read-start!), libuv's reads not asked again.  A take-over that
  ;; answers `(awaiting thunk)` has the thunk run on a coroutine
  ;; (taker-wait!); anything else it answers is dropped.
  (define (hand-off! c take-over retained ended?)
    (let ((tk (make-taker)) (answer #f))
      (when ended?
        (taker-ended?-set! tk #t)
        (taker-unheard-set! tk 'eof))
      (connection-taker-set! c tk)
      (taker-call! c (lambda ()
                       (call-with-values
                         (lambda () (take-over (connection-transport c tk) (retained-copy retained)))
                         (lambda vs (when (and (pair? vs) (null? (cdr vs))) (set! answer (car vs)))))))
      (when (awaiting? answer) (taker-wait! c tk (awaiting-thunk answer)))))

  ;; taker-wait! : Connection Taker (-> Any) -> Void
  ;; Run a waiting taker's thunk on a coroutine, from the scheduler's drain,
  ;; the taker's notice given to it, so the wait it is in, or else its next,
  ;; raises `&client-closed` once the stream has closed.  If the thunk raises,
  ;; `taker-failed` is logged and the stream closed, as for a take-over that
  ;; raises, unless what it raised is the close the notice told.  What it
  ;; returns is dropped, so it may return no values, or several, as one whose
  ;; last call is a sleep does: the coroutine answers #t after it, since the
  ;; scheduler keeps the one value a coroutine returns.  The notice is made
  ;; here, before the stream can have closed: its close completes in a later
  ;; callback (handle-closed!), which closes it.
  (define (taker-wait! c tk thunk)
    (let ((sh (connection-shell c)) (n (make-notice)))
      (taker-notice-set! tk n)
      (notice-attach!
       (scheduler-spawn! (shell-scheduler sh) (lambda () (thunk) #t)
         (lambda (kind v)
           (when (and (eq? kind 'raised) (not (taker-told? tk v)))
             (log-quietly! sh 'taker-failed (list v))
             (connection-close! c))))
       n)))

  ;; taker-told? : Taker Any -> Boolean
  ;; `e` is the raise of the close the taker's notice told.
  (define (taker-told? tk e)
    (and (client-closed? e)
         (let ((n (taker-notice tk))) (and n (notice-closed? n)))))

  ;; retained-copy : (U #f (List Bytevector Nat Nat)) -> Bytevector
  (define (retained-copy retained)
    (if retained
        (let* ((from (cadr retained)) (n (fx- (caddr retained) from)) (out (make-bytevector n)))
          (bytevector-copy! (car retained) from out 0 n)
          out)
        (make-bytevector 0)))

  ;; taker-call! : Connection (-> Any) -> Void
  ;; Call into the taker's code; if it raises, log `taker-failed` and close
  ;; its stream.  A log that raises then is ignored.  What the call returns
  ;; is dropped: the shell's callbacks return to chez-libuv, which takes one
  ;; value, and a taker's code may end with none.
  (define (taker-call! c thunk)
    (guard (e (#t (log-quietly! (connection-shell c) 'taker-failed (list e))
                  (connection-close! c)))
      (thunk))
    (if #f #f))

  ;; taker-later! : Connection (-> Any) -> Void
  ;; Call into the taker's code after libuv's turn, from the scheduler's
  ;; drain (defer!), guarded as taker-call! guards it.
  (define (taker-later! c thunk)
    (defer! (connection-shell c) (lambda () (taker-call! c thunk))))

  ;; defer! : Shell (-> Any) -> Void
  ;; Call `thunk` after libuv's turn, from the scheduler's drain.  The call
  ;; waits in the shell's own queue, and each call the drain makes takes the
  ;; oldest there, so one that no drain reaches, the server having stopped
  ;; first, is still there for shell-call-deferred!.
  (define (defer! sh thunk)
    (shell-deferred-back-set! sh (cons thunk (shell-deferred-back sh)))
    (scheduler-call! (shell-scheduler sh) (lambda () (call-deferred! sh))))

  ;; call-deferred! : Shell -> Void — the oldest call deferred, if one waits.
  (define (call-deferred! sh)
    (when (null? (shell-deferred-front sh))
      (shell-deferred-front-set! sh (reverse (shell-deferred-back sh)))
      (shell-deferred-back-set! sh '()))
    (let ((front (shell-deferred-front sh)))
      (when (pair? front)
        (shell-deferred-front-set! sh (cdr front))
        ((car front)))))

  ;; shell-call-deferred! : Shell -> Void
  ;; The calls still deferred to a turn (defer!), the taker's and the
  ;; tellings of how a response ended, made now, oldest first, each under
  ;; the run loop's guard (run-guarded), so a procedure told that raises is
  ;; logged and the rest told: those waiting as it is called, not those they
  ;; defer in turn, so it ends.  `serve` calls it once its server has
  ;; stopped, before its loop is torn down, so the `done` of a write refused
  ;; as the server stops, and the end of a response the stop cut short, are
  ;; told all the same.  Any other raise is raised again.
  (define (shell-call-deferred! sh)
    (let each ((n (fx+ (length (shell-deferred-front sh))
                       (length (shell-deferred-back sh)))))
      (when (fx>? n 0)
        (run-guarded sh (lambda () (call-deferred! sh)) (lambda (e) #f))
        (each (fx- n 1)))))

  ;; connection-transport : Connection Taker -> Transport — the verbs (THE
  ;; DOOR, the header).  The abort is the handle's close, at once.
  (define (connection-transport c tk)
    (make-transport
     (lambda (bv start end written) (taker-write! c tk bv start end written))
     (lambda (on-bytes on-end) (taker-read-start! c tk on-bytes on-end))
     (lambda () (unless (taker-closing? tk) (read-stop! c)))
     (lambda () (taker-close! c tk))
     (lambda (ms passed) (taker-deadline! c tk ms passed))
     (lambda (thunk)
       (taker-on-drain-set! tk thunk)
       (when (eq? (server-phase (shell-server (connection-shell c))) 'draining)
         (taker-drain! c)))
     (lambda (thunk)
       (taker-on-close-set! tk thunk)
       (when (taker-closed? tk) (taker-call! c thunk)))
     (lambda () (connection-close! c))))

  ;; taker-write! : Connection Taker Bytevector Nat Nat (U #f ((U #f Symbol) -> Any)) -> Void
  ;; bv[start, end) as one uv-write*!, chez-libuv copying it at the call; the
  ;; callback told on completion.  Once the close has been asked for, or the
  ;; handle's, nothing is written, and the callback is told ECANCELED after
  ;; the turn; so is a write refused at the call, with its errno.  A write is
  ;; counted outstanding once libuv has taken it, which never completes it
  ;; inside the call, so a refusal for any other reason, such as a call off
  ;; the loop's thread (`&uv-wrong-thread`), raises to the taker and leaves
  ;; nothing for the close to wait for.
  (define (taker-write! c tk bv start end written)
    (if (or (taker-closing? tk) (connection-closing? c))
        (when written (taker-later! c (lambda () (written 'ECANCELED))))
        (guard (e ((transport-condition? e)
                   (let ((why (errno e)))
                     (when written (taker-later! c (lambda () (written why)))))))
          (uv-write*! (connection-tcp c) (list (list bv start end))
                      (lambda (err) (taker-wrote! c tk written (and err (errno err)))))
          (taker-writes-set! tk (fx+ (taker-writes tk) 1)))))

  ;; taker-wrote! : Connection Taker (U #f ((U #f Symbol) -> Any)) (U #f Symbol) -> Void
  ;; A write has completed, or failed for `why`: its callback told, and the
  ;; stream lingering if its close was asked for and no write is outstanding,
  ;; or, writes still outstanding, its write bound armed again.
  (define (taker-wrote! c tk written why)
    (door-trace! c (list 'stream-wrote why))
    (taker-writes-set! tk (fx- (taker-writes tk) 1))
    (when written (taker-call! c (lambda () (written why))))
    (when (taker-closing? tk)
      (if (fxzero? (taker-writes tk))
          (taker-linger! c tk)
          (taker-bound! c tk))))

  ;; taker-read-start! : Connection Taker (Bytevector Nat Nat -> Any) (Symbol -> Any) -> Void
  ;; libuv's reads started again with the taker's callbacks, each guarded;
  ;; reading already started is restarted with them.  The end, 'eof or the
  ;; errno, reading stopped, a read refused at the start among them: libuv
  ;; reports one end a start, and reads no more after it.  A stream closing
  ;; reads no more, and one that has ended starts no reads: libuv would
  ;; read its end again, so the end is told once.  The end the core handed
  ;; over is told after the turn, from the scheduler's drain, as libuv's
  ;; would come, unless the stream is closing by then.
  (define (taker-read-start! c tk on-bytes on-end)
    (cond
     ((or (connection-closing? c) (taker-closing? tk)))
     ((taker-ended? tk)
      (let ((why (taker-unheard tk)))
        (when why
          (taker-unheard-set! tk #f)
          (taker-later! c (lambda () (unless (or (connection-closing? c) (taker-closing? tk)) (on-end why)))))))
     (else
      (let ((tcp (connection-tcp c)))
        (define (ended why)
          (door-trace! c (list 'stream-end why))
          (connection-reading?-set! c #f)
          (taker-ended?-set! tk #t)
          (taker-call! c (lambda () (on-end why))))
        (when (connection-reading? c) (uv-read-stop! tcp))
        (connection-reading?-set! c #t)
        (guard (e ((transport-condition? e) (ended (errno e))))
          (uv-read-start! tcp
                          (lambda (bv start end)
                            (door-trace! c (list 'stream-read bv start end))
                            (taker-call! c (lambda () (on-bytes bv start end))))
                          (lambda () (ended 'eof))
                          (lambda (e) (ended (errno e)))))))))

  ;; taker-close! : Connection Taker -> Void
  ;; The staged close: the taker is read nothing more, the stream reading on,
  ;; dropping each read, and once no write is outstanding it lingers
  ;; (taker-linger!); until then its writes are bounded (taker-bound!).
  (define (taker-close! c tk)
    (unless (taker-closing? tk)
      (taker-closing?-set! tk #t)
      (drop-reads! c tk)
      (if (fxzero? (taker-writes tk))
          (taker-linger! c tk)
          (taker-bound! c tk))))

  ;; taker-bound! : Connection Taker -> Void
  ;; The close waits for a write: it has write-timeout-ms from the loop's
  ;; time brought up to date, as the server's own writes have, and the
  ;; stream is aborted past it.  Armed beside the taker's own deadline
  ;; (taker-arm!).
  (define (taker-bound! c tk)
    (unless (connection-closing? c)
      (let ((sh (connection-shell c)))
        (uv-update-time! (shell-loop sh))
        (taker-bound-set! tk (+ (uv-now (shell-loop sh)) (limits-deadline-ms (shell-limits sh) 'write)))
        (taker-arm! c tk))))

  ;; taker-arm! : Connection Taker -> Void
  ;; The stream's one entry in the wheel armed at the earlier of the taker's
  ;; own deadline and its close's write bound, the timer running, or
  ;; disarmed when neither is armed.  A stream closing is armed no more.
  (define (taker-arm! c tk)
    (let ((due (taker-due tk)) (bound (taker-bound tk)))
      (cond ((connection-closing? c))
            ((or due bound)
             (let ((sh (connection-shell c)))
               (wheel-arm! (shell-wheel sh) (connection-entry c)
                           (if (and due bound) (min due bound) (or due bound)))
               (start-ticking! sh)))
            (else (disarm! c)))))

  ;; drop-reads! : Connection Taker -> Void
  ;; Read on for the close, dropping each read, unless the client has ended:
  ;; its end, or a read error, ends the stream (taker-dropped-end!).  A read
  ;; refused at the start closes it.
  (define (drop-reads! c tk)
    (unless (or (connection-closing? c) (taker-ended? tk))
      (let ((tcp (connection-tcp c)))
        (when (connection-reading? c) (uv-read-stop! tcp))
        (connection-reading?-set! c #t)
        (guard (e ((transport-condition? e) (connection-close! c)))
          (uv-read-start! tcp
                          (lambda (bv start end) (door-trace! c (list 'stream-read bv start end)) #t)
                          (lambda () (door-trace! c '(stream-end eof)) (taker-dropped-end! c tk))
                          (lambda (e) (door-trace! c (list 'stream-end (errno e))) (connection-close! c)))))))

  ;; taker-dropped-end! : Connection Taker -> Void
  ;; The client's end, read while the stream closes: it has nothing more to
  ;; send, so the stream closes once no write is outstanding.
  (define (taker-dropped-end! c tk)
    (connection-reading?-set! c #f)
    (taker-ended?-set! tk #t)
    (when (fxzero? (taker-writes tk)) (connection-close! c)))

  ;; taker-linger! : Connection Taker -> Void
  ;; The close's writes are out.  A client that has ended is closed now;
  ;; any other has the write side shut, the half-close, and the stream
  ;; lingers until the client ends, a read fails, or linger-timeout-ms
  ;; passes from the loop's time brought up to date, armed once in the
  ;; taker's deadline's place.  A half-close refused at the call closes the
  ;; stream; one that fails as it completes is left to the reads, which a
  ;; failed write side fails too, and to the deadline.
  (define (taker-linger! c tk)
    (cond ((connection-closing? c))
          ((taker-ended? tk) (connection-close! c))
          (else
           (let ((sh (connection-shell c)))
             (taker-lingering?-set! tk #t)
             (uv-update-time! (shell-loop sh))
             (wheel-arm! (shell-wheel sh) (connection-entry c)
                         (+ (uv-now (shell-loop sh)) (limits-deadline-ms (shell-limits sh) 'linger)))
             (start-ticking! sh)
             (door-trace! c '(stream-shut))
             (guard (e ((transport-condition? e) (connection-close! c)))
               (uv-shutdown! (connection-tcp c) (lambda (err) #f)))))))

  ;; taker-deadline! : Connection Taker (U #f Nat) (U #f (-> Any)) -> Void
  ;; The taker's own deadline, `ms` from the loop's time brought up to date,
  ;; replacing the one it armed, and the timer running; #f disarms it.  The
  ;; close's write bound stays armed beside it (taker-arm!).  A stream
  ;; closing is armed no more, as a connection's is not (arm!), and one that
  ;; lingers keeps the linger's.
  (define (taker-deadline! c tk ms passed)
    (unless (taker-lingering? tk)
      (taker-on-passed-set! tk passed)
      (cond ((not ms) (taker-due-set! tk #f) (taker-arm! c tk))
            ((not (connection-closing? c))
             (let ((sh (connection-shell c)))
               (uv-update-time! (shell-loop sh))
               (taker-due-set! tk (+ (uv-now (shell-loop sh)) ms))
               (taker-arm! c tk))))))

  ;; taker-passed! : Connection -> Void
  ;; Its entry has passed: the stream lingering, its close; its close's write
  ;; bound passed, its abort; else its own deadline, whose call is made, once
  ;; a deadline armed, and then whichever is still armed is armed again.
  (define (taker-passed! c)
    (let ((tk (connection-taker c))
          (now (uv-now (shell-loop (connection-shell c)))))
      (door-trace! c (list 'stream-passed now))
      (cond ((taker-lingering? tk) (connection-close! c))
            ((let ((bound (taker-bound tk))) (and bound (<= bound now)))
             (connection-close! c))
            (else
             (taker-due-set! tk #f)
             (let ((passed (taker-on-passed tk)))
               (when passed (taker-call! c passed)))
             (taker-arm! c tk)))))

  ;; taker-drain! : Connection -> Void — the server drains: its drain call, once.
  (define (taker-drain! c)
    (let* ((tk (connection-taker c)) (drain (taker-on-drain tk)))
      (when (and drain (not (taker-drained? tk)))
        (taker-drained?-set! tk #t)
        (taker-call! c drain))))

  ;; --- deadlines ----------------------------------------------------------------

  ;; arm! : Connection Symbol -> Void
  ;; Arm the connection's deadline of `kind` at the loop's now plus the
  ;; kind's limit, moving the one it had, and see the timer runs.  Its
  ;; callers, run! and serve!, have brought the loop's clock up to date.  A
  ;; connection already closing is not armed, as it is not read: it left the
  ;; wheel for good as its close began (handle-close!), and the core may not
  ;; know it has, when the close came from outside it.
  (define (arm! c kind)
    (unless (connection-closing? c)
      (let ((sh (connection-shell c)))
        (wheel-arm! (shell-wheel sh) (connection-entry c)
                    (+ (uv-now (shell-loop sh)) (limits-deadline-ms (shell-limits sh) kind)))
        (start-ticking! sh))))

  ;; start-ticking! : Shell -> Void
  ;; See the timer runs: made and started, every tick-ms, if the shell has
  ;; none, and started again if it has stopped, keeping its callback and
  ;; repeat (uv-timer-again!).  A timer whose first start raises is closed,
  ;; and the raise goes on.
  (define (start-ticking! sh)
    (unless (shell-ticking? sh)
      (let ((timer (shell-timer sh)))
        (if timer
            (uv-timer-again! timer)
            (let ((timer (make-uv-timer (shell-loop sh)))
                  (tick-ms (limits-tick-ms (shell-limits sh))))
              (closing-on-raise sh timer
                (lambda () (uv-timer-start! timer (lambda (t) (tick! sh)) tick-ms tick-ms)))
              (shell-timer-set! sh timer))))
      (shell-ticking?-set! sh #t)))

  ;; stop-ticking! : Shell -> Void — stop the timer, if it runs.
  (define (stop-ticking! sh)
    (when (shell-ticking? sh)
      (uv-timer-stop! (shell-timer sh))
      (shell-ticking?-set! sh #f)))

  ;; disarm! : Connection -> Void — take its deadline out of the wheel.
  (define (disarm! c)
    (wheel-disarm! (shell-wheel (connection-shell c)) (connection-entry c)))

  ;; tick! : Shell -> Void
  ;; The timer has fired: advance the wheel to the loop's now, tick each
  ;; connection whose deadline has passed, earliest first, try again an
  ;; accept the shell owes (accept-again!), stop the timer if the wheel is
  ;; then empty, no accept is owed and the server does not drain (THE DRAIN,
  ;; the header), and tell the server the time.  The wheel has let every
  ;; one of them go, so each is ticked under its own guard, and one that
  ;; raises keeps none of the rest from its tick; its dispatch has closed
  ;; its connection.  Once every tick is delivered, the first raise goes on,
  ;; and the run loop logs it, unless a later one is a byte-machine contract
  ;; condition, which the run loop keeps fatal (kept-raise): that one goes
  ;; on.
  (define (tick! sh)
    (let* ((now (uv-now (shell-loop sh)))
           (event (list 'tick now))
           (raised #f))
      (define (guarded thunk)
        (guard (e (#t (set! raised (kept-raise raised e))))
          (thunk)))
      (for-each (lambda (c)
                  (guarded (lambda () (if (connection-taker c) (taker-passed! c) (dispatch! c event)))))
                (wheel-advance! (shell-wheel sh) now))
      (when (shell-accept-owed? sh) (guarded (lambda () (accept-again! sh))))
      (when (and (fxzero? (wheel-count (shell-wheel sh)))
                 (not (shell-accept-owed? sh))
                 (not (eq? (server-phase (shell-server sh)) 'draining)))
        (stop-ticking! sh))
      (guarded (lambda () (server-dispatch! sh event)))
      (when raised (raise raised))))

  ;; release-timer! : Shell -> Void
  ;; Close the timer once the shell has stopped listening and no connection
  ;; is left: a shell that serves no more holds none.  The timer of its
  ;; loop's waits goes with it, once they have nothing armed, and so do the
  ;; signal handles it watches through, and last, if no other shell on the
  ;; loop serves, the inbox its loop's waits have open, whose delivery may
  ;; log.
  (define (release-timer! sh)
    (when (and (fxzero? (hashtable-size (shell-table sh)))
               (not (eq? (server-phase (shell-server sh)) 'listening)))
      (let ((timer (shell-timer sh)))
        (when timer
          (shell-timer-set! sh #f)
          (shell-ticking?-set! sh #f)
          (handle-close! sh timer)))
      (release-waits-timer! sh)
      (for-each (lambda (h) (handle-close! sh h)) (shell-signals sh))
      (release-outside! sh)))

  ;; release-waits-timer! : Shell -> Void
  ;; Close the timer of its loop's waits, if it has one and they have
  ;; nothing armed: a shell that serves no more leaves no timer of theirs
  ;; behind either.  The next timed wait makes another (loop-clock!).  The
  ;; shell keeps the timer's box, so that this reads nothing of the
  ;; library's own but what the shell holds: the code each request runs
  ;; reaches it through calls Chez knows, by the deadlines' timer (arm!,
  ;; start-ticking!, tick!, server-dispatch!), and a table of the library's
  ;; read here would make Chez's closures for each request carry it, 130 B
  ;; a request more.
  (define (release-waits-timer! sh)
    (let ((kept (shell-waits-kept sh)))
      (when (and (vector-ref kept 0) (fxzero? (shell-waits-timed sh)))
        (let ((timer (vector-ref kept 0)))
          (vector-set! kept 0 #f)
          (handle-close! sh timer)))))

  ;; release-outside! : Shell -> Void
  ;; The shell serves no more: it is no longer counted among its loop's
  ;; serving shells, the first time only (loop-outside!).  If none is left,
  ;; the inbox of its loop's waits is closed, if one is open
  ;; (waits-outside-close!): its flag cleared under its mutex, its async
  ;; handle closed through handle-close!, then what it queued delivered once
  ;; more.  The last shell to serve no more leaves no handle of theirs
  ;; behind, and every resume of that inbox answers #f from then on; an
  ;; outside wait after it opens none, and its resume answers #f, until a
  ;; new shell on the loop serves.  The handle kept is closed also when its
  ;; inbox was closed already, by a wake that failed, whether the handle was
  ;; open still or a teardown had closed it: a second close does nothing
  ;; (handle-close!).  The box is emptied before the close, so it never
  ;; names a handle closed, even when the delivery raises.  As
  ;; release-waits-timer! does, this reads nothing of the library's own but
  ;; what the shell holds.
  (define (release-outside! sh)
    (when (shell-serving? sh)
      (shell-serving?-set! sh #f)
      (let* ((kept (shell-outside-kept sh)) (serving (fx- (vector-ref kept 1) 1)))
        (vector-set! kept 1 serving)
        (when (fxzero? serving)
          (let ((a (vector-ref kept 0)))
            (when a
              (vector-set! kept 0 #f)
              (waits-outside-close! (scheduler-waits (shell-scheduler sh))
                                    (lambda () (handle-close! sh a)))
              (handle-close! sh a)))))))

  ;; connection-close! : Connection -> Void — close the connection's handle.
  (define (connection-close! c)
    (handle-close! (connection-shell c) (connection-tcp c)))

  ;; connection-body-credit! : Connection Nat -> Void
  ;; The reader the core hands the body to, answered on credit, has taken `n`
  ;; more bytes of what it was handed: `(body-credit n)`, dispatched.  Reading
  ;; waits for it once a read's pieces are handed over.  Only the checks call
  ;; it: the streaming reader of a handler that waits is credited by the shell
  ;; as it takes each piece (deliver-body!).  A credit the core refuses, for
  ;; more than the reader was handed and has not credited, is a bug, and a bug
  ;; closes its connection (the header): the connection is closed, and the
  ;; core's assertion violation raised to the caller.
  (define (connection-body-credit! c n)
    (dispatch! c (list 'body-credit n)))

  ;; handle-close! : Shell UvHandle -> Void
  ;; Close a handle: a connection's, the listener, its watch's prepare handle,
  ;; a timer, a signal handle, an inbox's async handle, or one the server
  ;; refused.  This is the one
  ;; uv-close! call (tests/test-close-ownership.sps holds it).  chez-libuv
  ;; runs the callback of a handle's first close alone, and a later close
  ;; does nothing, so every close passes the same callback, and what it does
  ;; follows the handle: a connection's handle stops reading at once and
  ;; leaves the wheel, and its close takes the connection out of the table
  ;; and reports `closed`, whoever asked for it.  Its request's notice is
  ;; told the connection is closing, so a pull not ended raises.
  (define (handle-close! sh h)
    (let ((c (hashtable-ref (shell-table sh) h #f)))
      (when c
        (when (and (connection-taker c) (not (connection-closing? c)))
          (door-trace! c '(stream-close)))
        (connection-closing?-set! c #t)
        (connection-reading?-set! c #f)
        (disarm! c)
        (let ((n (connection-notice c))) (when n (notice-closing! n)))))
    (uv-close! h (lambda () (handle-closed! sh h))))

  ;; handle-closed! : Shell UvHandle -> Void — a handle's close has completed:
  ;; a connection's leaves the table, and the server is told, with the
  ;; connections left (THE DRAIN, the header).
  (define (handle-closed! sh h)
    (let ((c (hashtable-ref (shell-table sh) h #f)))
      (when c
        (hashtable-delete! (shell-table sh) h)
        (server-dispatch! sh (list 'connection-closed (hashtable-size (shell-table sh))))
        (dispatch! c '(closed))
        (let ((tk (connection-taker c)))
          (when tk
            (taker-closed?-set! tk #t)
            (let ((n (taker-notice tk))) (when n (notice-close! n)))
            (when (taker-on-close tk)
              (taker-call! c (taker-on-close tk))))))))

  ;; transport-condition? : Any -> Boolean
  ;; What a verb raises when the connection, not the program, has failed.
  (define (transport-condition? e) (or (uv-errno-error? e) (uv-handle-closed? e)))

  ;; errno : Condition -> Symbol — the failure's portable name.
  (define (errno e)
    (cond ((uv-errno-error? e) (uv-errno-error-errno e))
          ((uv-handle-closed? e) 'handle-closed)
          (else 'unknown)))

  ;; current-date-line : Shell -> Bytevector
  ;; The Date line for the current second.  The clock is read when a second of
  ;; the loop's time has passed since its last reading, and the line made
  ;; again only when the second it names has changed.
  (define (current-date-line sh)
    (let ((now (uv-now (shell-loop sh))))
      (unless (and (shell-read-at sh) (< (- now (shell-read-at sh)) 1000))
        (shell-read-ms-set! sh ((shell-clock sh)))
        (shell-read-at-set! sh now))
      (let ((second (div (+ (shell-read-ms sh) (- now (shell-read-at sh))) 1000)))
        (unless (eqv? second (shell-date-second sh))
          (shell-date-line-set! sh (date-line second))
          (shell-date-second-set! sh second))
        (shell-date-line sh))))

  ;; --- the run loop --------------------------------------------------------------

  ;; shell-turn! : Shell -> Boolean
  ;; One turn of the loop's scheduler, under the run loop's guard: the
  ;; handlers called since the last, then one uv-run, 'once, or 'nowait
  ;; while something is ready.  Whether work remains, or #t after a
  ;; callback's error, logged.  Whatever the drain raises, where no
  ;; chez-libuv catches it, is taken as a callback's raise: its dispatch
  ;; has closed its connection, and what the drain had still to run runs
  ;; at the next turn.  A run loop turns it until it answers #f.
  (define (shell-turn! sh)
    (run-guarded sh (lambda () (scheduler-turn! (shell-scheduler sh))) (lambda (e) #t)))

  ;; shell-run-turns! : Shell (-> Boolean) -> Void
  ;; Turn the loop's scheduler while work remains and `go-on?`, asked after
  ;; each turn, answers true: shell-turn! after shell-turn!, under one run
  ;; loop's guard for them all, set up again only after a callback's error.
  ;; A guard costs 288 B and more where the stack is deep, so `serve`'s
  ;; turns cost one each, not one a turn.  A contract condition is raised
  ;; again, as shell-turn! raises it.
  (define (shell-run-turns! sh go-on?)
    (let again ()
      (when (and (run-guarded sh
                              (lambda ()
                                (let turn ()
                                  (and (scheduler-turn! (shell-scheduler sh)) (go-on?) (turn))))
                              (lambda (e) #t))
                 (go-on?))
        (again))))

  ;; loop-turn! : UvLoop -> Boolean
  ;; One turn of `loop`'s scheduler with no guard: what remains, as the
  ;; turn answers.  A raise from a callback comes out as uv-run raises it.
  (define (loop-turn! loop)
    (scheduler-turn! (loop-scheduler loop)))

  ;; shell-run! : Shell Symbol -> Boolean
  ;; One uv-run of the shell's loop in `mode`, with no scheduler: whether
  ;; work remains, as uv-run answers, or #t after a callback's error,
  ;; logged, so the caller runs again.  A byte-machine contract condition is
  ;; raised again.  A handler is called only from a turn's drain
  ;; (shell-turn!), so a loop run by this alone calls none.
  (define (shell-run! sh mode)
    (run-guarded sh (lambda () (uv-run (shell-loop sh) mode)) uv-callback-error?))

  ;; run-guarded : Shell (-> Any) (Any -> Boolean) -> Any
  ;; What `thunk`, a run of the loop, answers, under the run loop's guard:
  ;; a byte-machine contract condition is logged, the table reconciled, and
  ;; raised again; a raise `callback?` takes as a callback's is logged, the
  ;; table reconciled, and #t answered, so the caller runs again.  Either
  ;; way the scheduler's phase is set back first: a raise out of a turn's
  ;; poll left it 'in-uv-run (scheduler-turn!).  First of all, a raise out of
  ;; a procedure told how a response ended, while the loop's teller names
  ;; the procedures still to tell, is that procedure's failure
  ;; (told-failed!), and a raise out of a handler call-handler! called,
  ;; while the loop's caller names its connection, whatever it is, the
  ;; handler's (handler-failed!), and #t answered, the caller running again.
  (define (run-guarded sh thunk callback?)
    (guard (e ((vector-ref (shell-teller sh) 0)
               (told-failed! sh e callback?))
              ((vector-ref (shell-caller sh) 0)
               (handler-failed! sh e callback?))
              ((byte-machine-contract-condition? e)
               (scheduler-turn-abandoned!)
               (log-quietly! sh 'contract-violation (list e))
               (reconcile! sh)
               (raise e))
              ((callback? e)
               (scheduler-turn-abandoned!)
               (log-quietly! sh 'callback-error (list e))
               (reconcile! sh)
               #t))
      (thunk)))

  ;; log-quietly! : Shell Symbol (Listof Any) -> Void
  ;; Log from the run loop, which is already handling a failure: a raise from
  ;; the log is dropped, so it cannot take that failure's place.
  (define (log-quietly! sh what details)
    (guard (e (#t (values)))
      (log! sh what details)))

  ;; reconcile! : Shell -> Void
  ;; Hold the table to the loop: a connection whose handle the loop no longer
  ;; has, so whose close never reported back, is logged, taken out of the
  ;; wheel and dropped, which frees its place, since the server counts the
  ;; table, and the server is told, as of a close (handle-closed!), a raise
  ;; from what it asks for dropped, as the run loop's own log's is
  ;; (log-quietly!).  A server that has stopped listening takes the timer
  ;; with its last connection (release-timer!).
  (define (reconcile! sh)
    (let ((live (make-eq-hashtable)))
      (for-each (lambda (h) (hashtable-set! live h #t))
                (uv-loop-live-handles (shell-loop sh)))
      (let-values (((handles connections) (hashtable-entries (shell-table sh))))
        (vector-for-each
         (lambda (h c)
           (unless (hashtable-contains? live h)
             (log-quietly! sh 'reconciled (list c))
             (disarm! c)
             (connection-closing?-set! c #t)
             (hashtable-delete! (shell-table sh) h)
             (guard (e (#t (values)))
               (server-dispatch! sh (list 'connection-closed (hashtable-size (shell-table sh)))))
             (guard (e (#t (values)))
               (dispatch! c '(closed)))))
         handles connections))
      (release-timer! sh))))
