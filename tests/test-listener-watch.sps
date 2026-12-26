#!r6rs
;;; (http-server listener-watch): the pure verdicts that tell a listener that
;;; has stopped accepting from a busy loop.
;;;
;;; The checks cover:
;;;   - a window of turns asks for a probe only if no connection arrived in
;;;     it, and an arrival counts for one window alone;
;;;   - a listener found ready at two probes in a row, with no connection
;;;     arriving between them, has stalled, and at one probe is only suspect;
;;;   - a probe that finds it not ready, or an arrival, clears the suspicion;
;;;   - what an accept on a stalled listener answers decides: a connection,
;;;     or an errno that means none waits or the descriptors have run out,
;;;     and it listens; an interrupted call, and it is asked again, however
;;;     often; an errno that belongs to the one connection accepted, and it
;;;     is asked again once, having failed if the next stall's accept answers
;;;     such an errno too, with no arrival and no probe finding it not ready
;;;     between; any other errno, and it has failed;
;;;   - a probe's answer that is no boolean, and an accept's that is no
;;;     symbol, is refused.
;;;
;;; Oracles: the order of windows, arrivals, probes and accepts each check
;;; writes out; accept(2)'s errors in POSIX.1-2017, and libuv 1.52.1's
;;; uv__server_io (src/unix/stream.c), which sheds what waits itself on
;;; EMFILE and ENFILE and so has not stalled; and Linux's accept(2), which
;;; passes on a new connection's pending network errors, ENETDOWN, EPROTO,
;;; ENOPROTOOPT, EHOSTDOWN, ENONET, EHOSTUNREACH, EOPNOTSUPP and ENETUNREACH,
;;; to be treated as EAGAIN, and answers EPERM where a firewall forbids the
;;; connection.  libuv names EOPNOTSUPP ENOTSUP where the two are one number.
(import (rnrs) (srfi :64) (testing) (http-server listener-watch))

;; A step: 'window, 'arrived, '(probed Boolean) or '(accepted Symbol).
;; run : (Listof Step) -> (Listof Any)
;; What each step answers, in turn, on one watch: a window its boolean, a
;; probe or an accept its verdict, an arrival 'arrived.
(define (run steps)
  (let ((w (make-listener-watch)))
    (let loop ((steps steps) (acc '()))        ; in order, which `map` does not promise
      (if (null? steps)
          (reverse acc)
          (let ((step (car steps)))
            (loop (cdr steps)
                  (cons (cond ((eq? step 'window) (listener-watch-window! w))
                              ((eq? step 'arrived) (listener-watch-arrived! w) 'arrived)
                              ((eq? (car step) 'probed) (listener-watch-probed! w (cadr step)))
                              (else (listener-watch-accepted! w (cadr step))))
                        acc)))))))

;; after-stall : Symbol -> (List Verdict Verdict)
;; A stalled listener's accept answers `answer`: the verdict, then the
;; verdict of the next probe that finds it ready, which tells whether the
;; suspicion was kept.
(define (after-stall answer)
  (cddr (run (list '(probed #t) '(probed #t) (list 'accepted answer) '(probed #t)))))

;; The errnos that belong to the one connection accepted, as libuv names
;; them, and EOPNOTSUPP's own name too.
(define connection-errnos
  '(ENETDOWN EPROTO ENOPROTOOPT EHOSTDOWN ENONET EHOSTUNREACH ENOTSUP EOPNOTSUPP ENETUNREACH EPERM))

;; outcome : (-> Any) -> Symbol — 'assertion-violation if `thunk` raises one.
(define (outcome thunk)
  (guard (e ((assertion-violation? e) 'assertion-violation))
    (thunk)
    'no-violation))

(run-suite "listener-watch"
  (lambda ()
    (test-equal "the verdicts: listening, suspect, stalled, failed"
                '(listening suspect stalled failed) listener-watch-verdicts)
    (test-equal "a window with no arrival asks for a probe, each time"
                '(#t #t #t)
                (run '(window window window)))
    (test-equal "a window with an arrival does not, and the next does"
                '(arrived #f #t)
                (run '(arrived window window)))
    (test-equal "several arrivals in a window count for that window alone"
                '(#t arrived arrived #f #t)
                (run '(window arrived arrived window window)))
    (test-equal "ready at one probe is suspect, and at the next has stalled"
                '(suspect stalled)
                (run '((probed #t) (probed #t))))
    (test-equal "not ready is listening"
                '(listening)
                (run '((probed #f))))
    (test-equal "a probe that finds it not ready clears the suspicion"
                '(suspect listening suspect stalled)
                (run '((probed #t) (probed #f) (probed #t) (probed #t))))
    (test-equal "an arrival between two ready probes clears it too"
                '(suspect arrived suspect arrived suspect stalled)
                (run '((probed #t) arrived (probed #t) arrived (probed #t) (probed #t))))
    (test-equal "a stalled listener stays stalled while it is ready"
                '(suspect stalled stalled)
                (run '((probed #t) (probed #t) (probed #t))))
    (test-equal "a window between two probes does not clear the suspicion"
                '(#t suspect #t stalled)
                (run '(window (probed #t) window (probed #t))))
    (test-equal "an accept that took a connection: it listens, and is not suspect"
                '(listening suspect) (after-stall 'accepted))
    (test-equal "out of descriptors, EMFILE or ENFILE, libuv sheds what waits: it listens"
                '((listening suspect) (listening suspect))
                (map after-stall '(EMFILE ENFILE)))
    (test-equal "nothing waits after all, EAGAIN, EWOULDBLOCK or ECONNABORTED: it listens"
                '((listening suspect) (listening suspect) (listening suspect))
                (map after-stall '(EAGAIN EWOULDBLOCK ECONNABORTED)))
    (test-equal "an interrupted accept, EINTR, is asked again: suspect, and stalled at the next ready probe"
                '(suspect stalled) (after-stall 'EINTR))
    (test-equal "interrupted three stalls in a row, it is still only asked again"
                '(suspect stalled suspect stalled suspect stalled suspect)
                (run '((probed #t) (probed #t) (accepted EINTR) (probed #t) (accepted EINTR)
                       (probed #t) (accepted EINTR))))
    (test-equal "an errno of the one connection accepted is asked again: suspect, and stalled at the next ready probe"
                (map (lambda (answer) '(suspect stalled)) connection-errnos)
                (map after-stall connection-errnos))
    (test-equal "the next stall's accept answering one too, the same or another, has failed"
                '((suspect failed) (suspect failed))
                (map (lambda (second)
                       (let ((answers (run (list '(probed #t) '(probed #t) '(accepted EPERM)
                                                 '(probed #t) (list 'accepted second)))))
                         (list (caddr answers) (car (cddddr answers)))))
                     '(EPERM EPROTO)))
    (test-equal "an interrupted accept between the two does not part them"
                '(suspect suspect failed)
                (cddr (run '((probed #t) (probed #t) (accepted EPERM) (accepted EINTR) (accepted EPROTO)))))
    (test-equal "an arrival between the two does: the second is asked again"
                '(suspect suspect)
                (let ((answers (run '((probed #t) (probed #t) (accepted EPERM) arrived
                                      (probed #t) (probed #t) (accepted EPERM)))))
                  (list (caddr answers) (list-ref answers 6))))
    (test-equal "so does a probe that finds it not ready"
                '(suspect suspect)
                (let ((answers (run '((probed #t) (probed #t) (accepted EPERM) (probed #f)
                                      (probed #t) (probed #t) (accepted EPERM)))))
                  (list (caddr answers) (list-ref answers 6))))
    (test-equal "and an accept that took a connection, or found none waiting"
                '((suspect suspect) (suspect suspect))
                (map (lambda (between)
                       (let ((answers (run (list '(probed #t) '(probed #t) '(accepted EPERM)
                                                 (list 'accepted between)
                                                 '(probed #t) '(probed #t) '(accepted EPERM)))))
                         (list (caddr answers) (list-ref answers 6))))
                     '(accepted EAGAIN)))
    (test-equal "any other errno has failed: EINVAL, EBADF, ENOTSOCK, ENOBUFS, ENOMEM, and one unknown"
                '(failed failed failed failed failed failed)
                (map (lambda (answer) (car (after-stall answer)))
                     '(EINVAL EBADF ENOTSOCK ENOBUFS ENOMEM UNKNOWN)))
    (test-equal "a probe's answer that is no boolean is refused"
                '(assertion-violation assertion-violation)
                (map (lambda (ready) (outcome (lambda () (listener-watch-probed! (make-listener-watch) ready))))
                     '(1 ready)))
    (test-equal "an accept's answer that is no symbol is refused"
                '(assertion-violation assertion-violation assertion-violation)
                (map (lambda (answer) (outcome (lambda () (listener-watch-accepted! (make-listener-watch) answer))))
                     '(22 "EINVAL" #f)))
    (test-equal "a watch is one, and nothing else is"
                '(#t #f #f)
                (map listener-watch? (list (make-listener-watch) 1 'watch)))))
