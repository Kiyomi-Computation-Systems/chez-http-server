#!r6rs
;;; An accept that fails is tried again: the shell on a real loop, its accept
;;; made to fail through shell-accept-through!.
;;;
;;; On Unix libuv 1.52.1 hands a connection to the listener's callback and,
;;; if the callback returns without uv_accept called, polls the listener no
;;; more until it is (src/unix/stream.c, uv__server_io and uv_accept).  An
;;; accept that fails before uv_accept, as chez-libuv's does when it cannot
;;; make the client's handle, leaves that state, and it is the real one
;;; here: the failing accept raises without calling uv-accept!.  The checks
;;; cover:
;;;   - an accept that fails once before uv_accept is logged, `accept-failed
;;;     ENOMEM`, once; the connection libuv holds is then served, answered
;;;     200; and so is a client that connects after, so the listener is
;;;     polled again;
;;;   - one that fails three times running is logged at its first alone, and
;;;     the connection served at the fourth;
;;;   - one that fails after uv_accept took the connection, which it closes,
;;;     ends its client's stream with nothing read, owes nothing once it has
;;;     been tried again, libuv holding none, and a client that connects
;;;     after is served;
;;;   - a shell whose every accept fails still shuts down: its server stops,
;;;     nothing is left on its loop, and it owes no accept.
;;;
;;; The limits' tick is 1 ms, so the next tick, which tries again, is a turn
;;; or two away; each wait is capped by a count of the shell's turns.
;;;
;;; The client of a connection closed with its request unread sees its stream
;;; end one of two ways: the end of the stream, or ECONNRESET, since a socket
;;; closed while bytes it received wait unread may answer its peer with a
;;; reset (RFC 9293 §3.10.4, CLOSE).  Linux has answered the first here and
;;; macOS the second; either is the connection closed.
;;;
;;; Oracles: RFC 9112 §4's status line; RFC 9293 §3.10.4; libuv 1.52.1's
;;; uv_accept, which answers EAGAIN when it holds no connection; and the
;;; failures each check arranges.
(import (rnrs) (srfi :64) (testing)
        (libuv) (uv-testing) (shell-testing)
        (http-server)
        (only (http-server private shell) make-shell shell-listen! shell-shutdown! shell-server
              shell-accept-through! shell-accept-owed? wall-clock)
        (only (http-server server) server-phase)
        (only (http-server limits) limits-with default-limits))

(define get (string->utf8 "GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"))

;; no-memory : -> Condition — what uv-accept! raises when it cannot make the
;; client's handle.
(define (no-memory) (make-uv-errno-error 'ENOMEM -12 "cannot allocate memory"))

;; A rig: a loop, a shell listening on it with a tick of 1 ms, its port and
;; its log, newest first.
(define-record-type rig (fields loop shell port logged))

;; open-rig : -> Rig
(define (open-rig)
  (let* ((loop (make-uv-loop))
         (logged (vector '()))
         (sh (make-shell loop (lambda (request) (make-response 200 #f '() (string->utf8 "ok")))
                         (limits-with default-limits '((tick-ms . 1)))
                         wall-clock
                         (lambda (what details)
                           (vector-set! logged 0 (cons (cons what details) (vector-ref logged 0)))))))
    (make-rig loop sh (shell-listen! sh "127.0.0.1" 0) logged)))

;; rig-log : Rig -> (Listof (Pair Symbol (Listof Any))) — oldest first.
(define (rig-log r) (reverse (vector-ref (rig-logged r) 0)))

;; failing-before! : Rig Nat -> Void
;; Have the rig's next `n` accepts fail before uv_accept, raising ENOMEM
;; without calling it; those after are uv-accept!'s.
(define (failing-before! r n)
  (let ((left n))
    (shell-accept-through! (rig-shell r)
                           (lambda (listener)
                             (cond ((> left 0) (set! left (- left 1)) (raise (no-memory)))
                                   (else (uv-accept! listener)))))))

;; failing-after! : Rig -> Void
;; Have the rig's next accept fail after uv_accept: it takes the connection,
;; closes it, and raises ENOMEM; those after are uv-accept!'s.
(define (failing-after! r)
  (let ((left 1))
    (shell-accept-through! (rig-shell r)
                           (lambda (listener)
                             (let ((client (uv-accept! listener)))
                               (cond ((> left 0) (set! left (- left 1)) (uv-close! client) (raise (no-memory)))
                                     (else client)))))))

;; client! : Rig -> Client — one that connects, sends a GET and reads.
(define (client! r) (open-client (rig-loop r) (rig-port r) get #t))

;; answered : Rig (Listof Client) Nat -> (List Symbol (Listof String))
;; Turn the rig's shell until each client has read its stream's end, `cap`
;; turns at most: whether they all did, and the first 12 bytes each read.
(define (answered r clients cap)
  (let ((outcome (run-shell-until (rig-loop r) (rig-shell r)
                                  (lambda () (for-all (lambda (cl) (eq? (client-end cl) 'eof)) clients))
                                  cap)))
    (list outcome (map status-line clients))))

;; status-line : Client -> String — the first 12 bytes it read, as text.
(define (status-line cl)
  (let ((bv (client-bytes cl)))
    (if (< (bytevector-length bv) 12)
        "short"
        (let ((head (make-bytevector 12)))
          (bytevector-copy! bv 0 head 0 12)
          (utf8->string head)))))

;; closed-unanswered : Rig Client Nat -> (List Symbol Symbol Nat)
;; Turn the rig's shell until the client's stream has ended, `cap` turns at
;; most: whether it did; `closed` if it ended at the end of the stream or by
;; a reset, else what its end is; and how many bytes it read.
(define (closed-unanswered r cl cap)
  (let ((outcome (run-shell-until (rig-loop r) (rig-shell r)
                                  (lambda () (not (eq? (client-end cl) 'open)))
                                  cap)))
    (list outcome
          (if (memq (client-end cl) '(eof ECONNRESET)) 'closed (client-end cl))
          (bytevector-length (client-bytes cl)))))

;; accept-failures : Rig -> (Listof (Pair Symbol (Listof Any))) — its log's.
(define (accept-failures r)
  (filter (lambda (line) (eq? (car line) 'accept-failed)) (rig-log r)))

;; close-rig! : Rig (Listof Client) -> (Listof Any)
;; Close the clients, shut the rig's server down and run its loop until
;; nothing is left on it: the handles still live, none if all went.
(define (close-rig! r clients)
  (for-each client-close! clients)
  (shell-shutdown! (rig-shell r))
  (run-shell-until (rig-loop r) (rig-shell r)
                   (lambda () (null? (uv-loop-live-handles (rig-loop r)))) 2000)
  (let ((live (uv-loop-live-handles (rig-loop r))))
    (when (null? live) (uv-loop-close! (rig-loop r)))
    live))

(run-suite "accept-retry"
  (lambda ()
    ;; --- failed once, before uv_accept ---
    (let ((r (open-rig)))
      (failing-before! r 1)
      (let ((first (client! r)))
        (test-equal "the connection whose accept failed before uv_accept is served: answered 200"
                    '(satisfied ("HTTP/1.1 200")) (answered r (list first) 2000))
        (test-equal "the failure was logged, ENOMEM, once" '((accept-failed ENOMEM)) (accept-failures r))
        (test-eq "and the shell owes no accept" #f (shell-accept-owed? (rig-shell r)))
        (let ((second (client! r)))
          (test-equal "a client that connects after is served too: the listener is polled again"
                      '(satisfied ("HTTP/1.1 200")) (answered r (list second) 2000))
          (test-equal "shut down, nothing is left on the loop" '() (close-rig! r (list first second))))))

    ;; --- failed three times running ---
    (let ((r (open-rig)))
      (failing-before! r 3)
      (let ((cl (client! r)))
        (test-equal "an accept that fails three times running: the connection is served at the fourth"
                    '(satisfied ("HTTP/1.1 200")) (answered r (list cl) 2000))
        (test-equal "logged at its first failure alone" '((accept-failed ENOMEM)) (accept-failures r))
        (test-equal "shut down, nothing is left on the loop" '() (close-rig! r (list cl)))))

    ;; --- failed after uv_accept ---
    (let ((r (open-rig)))
      (failing-after! r)
      (let ((lost (client! r)))
        (test-equal "a connection whose accept failed after uv_accept is closed: its client's stream ends, and it read nothing"
                    '(satisfied closed 0) (closed-unanswered r lost 2000))
        (test-eq "tried again, libuv holding none, the shell owes no accept"
                 'satisfied
                 (run-shell-until (rig-loop r) (rig-shell r)
                                  (lambda () (not (shell-accept-owed? (rig-shell r)))) 2000))
        (test-equal "the failure was logged once" '((accept-failed ENOMEM)) (accept-failures r))
        (let ((next (client! r)))
          (test-equal "and a client that connects after is served"
                      '(satisfied ("HTTP/1.1 200")) (answered r (list next) 2000))
          (test-equal "shut down, nothing is left on the loop" '() (close-rig! r (list lost next))))))

    ;; --- every accept fails, and the server shuts down ---
    (let ((r (open-rig)))
      (failing-before! r 1000000)
      (let ((cl (client! r)))
        (test-eq "a shell whose every accept fails owes one"
                 'satisfied
                 (run-shell-until (rig-loop r) (rig-shell r)
                                  (lambda () (shell-accept-owed? (rig-shell r))) 2000))
        (test-equal "shut down, nothing is left on its loop" '() (close-rig! r (list cl)))
        (test-equal "its server has stopped, and it owes no accept"
                    '(stopped #f)
                    (list (server-phase (shell-server (rig-shell r))) (shell-accept-owed? (rig-shell r))))))))
