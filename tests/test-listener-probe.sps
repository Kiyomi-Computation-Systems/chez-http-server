#!r6rs
;;; (http-server private listener-probe): what a listening socket says, asked
;;; through its descriptor.
;;;
;;; The listener is libuv's, on a loop this suite never runs, so that libuv
;;; takes nothing off the socket; the client connects on a second loop, which
;;; is run, so the kernel holds its connection on the listener's queue.  The
;;; connection can reach that queue after the client's connect has completed,
;;; as it does on macOS, some microseconds later; so the suite polls the
;;; listener until it is ready, a capped count of times, before it checks
;;; what a ready listener says.  The checks cover:
;;;   - a listener nothing waits on is not ready, and its accept answers
;;;     EAGAIN (POSIX.1-2017 accept: a non-blocking socket with no
;;;     connection to accept);
;;;   - one a connection waits on is ready; its accept takes the connection,
;;;     and then it is not ready; the connection taken is closed, which its
;;;     client reads as the end of the stream;
;;;   - on Linux, one shut down for reading is ready, and its accept answers
;;;     EINVAL (accept(2): the socket is not listening).  Elsewhere a
;;;     listening socket cannot be made to fail so, and the check is not run;
;;;   - the probe is supported here: the suite runs on Unix alone.
;;;
;;; Each wait is capped by a count of turns, or of polls, that do not block,
;;; so a connection never made, never queued, or never closed fails its
;;; check by name.
;;;
;;; Oracles: POSIX.1-2017's poll and accept, and Linux's accept(2).
(import (rnrs) (srfi :64) (testing) (libuv) (http-server private listener-probe)
        (only (chezscheme) foreign-procedure machine-type symbol->string))

(define c-shutdown (foreign-procedure "shutdown" (int int) int))

;; linux? : -> Boolean — machine types ending in "le" are Linux's.
(define (linux?)
  (let* ((name (symbol->string (machine-type))) (k (string-length name)))
    (string=? (substring name (- k 2) k) "le")))

(run-suite "listener-probe"
  (lambda ()
    (test-eq "the socket can be asked here" #t (listener-probe-supported?))
    (call-with-uv-loop
     (lambda (unrun)
       (call-with-uv-loop
        (lambda (clients)
          (let ((listener (make-uv-tcp unrun)) (client (make-uv-tcp clients)) (connected 'no))
            (uv-tcp-bind! listener "127.0.0.1" 0)
            (uv-listen! listener 16 (lambda (err) #f))
            (let ((fd (uv-fileno listener)))
              (test-equal "a listener nothing waits on is not ready, and its accept answers EAGAIN"
                          '(#f EAGAIN)
                          (let* ((ready (listener-ready? fd)) (answer (listener-accept! fd)))
                            (list ready answer)))
              (uv-tcp-connect! client "127.0.0.1" (uv-tcp-getsockname-port listener)
                               (lambda (err) (set! connected (or err 'yes))))
              (let turns ((left 100000))
                (when (and (eq? connected 'no) (> left 0))
                  (uv-run clients 'nowait)
                  (turns (- left 1))))
              (test-eq "the client has connected" 'yes connected)
              (let polls ((left 100000))
                (when (and (not (listener-ready? fd)) (> left 0))
                  (polls (- left 1))))
              (test-equal "one a connection waits on is ready; its accept takes it; then it is not ready"
                          '(#t accepted #f)
                          (let* ((ready (listener-ready? fd)) (answer (listener-accept! fd))
                                 (after (listener-ready? fd)))
                            (list ready answer after)))
              (let ((ended 'no))
                (uv-read-start! client (lambda (bv start end) (set! ended 'data))
                                (lambda () (set! ended 'eof)) (lambda (err) (set! ended err)))
                (let turns ((left 100000))
                  (when (and (eq? ended 'no) (> left 0))
                    (uv-run clients 'nowait)
                    (turns (- left 1))))
                (test-eq "the connection it took is closed: its client reads the end of the stream"
                         'eof ended))
              (when (linux?)
                (c-shutdown fd 0)
                (test-equal "shut down for reading, it is ready, and its accept answers EINVAL, each time"
                            '(#t EINVAL #t EINVAL)
                            (let* ((ready (listener-ready? fd)) (answer (listener-accept! fd))
                                   (again (listener-ready? fd)) (answer2 (listener-accept! fd)))
                              (list ready answer again answer2)))))
            (uv-close! client)
            (uv-close! listener)
            (uv-run clients 'default)
            (uv-run unrun 'default))))))))
