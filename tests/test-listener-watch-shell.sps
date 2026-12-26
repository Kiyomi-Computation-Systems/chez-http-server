#!r6rs
;;; The shell's watch of its listener, on a real loop: a healthy listener is
;;; left alone, and a dead one is found after two of the limits' windows.
;;;
;;; The checks cover:
;;;   - while it listens, the shell keeps a prepare handle, open, and after a
;;;     shutdown keeps none, and nothing is left on the loop;
;;;   - with a window of one turn, so every turn is a window, five clients
;;;     that connect at once are each answered 200, and the log names neither
;;;     a connection the watch took nor a failure: a connection waiting at
;;;     one probe is libuv's to accept, and its arrival clears the suspicion;
;;;   - on Linux, a listener shut down for reading is logged as
;;;     `listener-failed EINVAL` and the server stops; with a window of 50
;;;     turns that takes at most 150 turns, and with one of 1 000 it has not
;;;     happened after 150 and has after 2 500, so the window is the limits'.
;;;     Elsewhere a listening socket cannot be made to fail so, and those
;;;     checks are not run.
;;;
;;; A step is one turn of the shell's loop (run-shell-until), so each wait is
;;; capped by a count of turns.  A dead listener is ready at every turn, so
;;; the loop never blocks, and a turn is a turn of libuv's.
;;;
;;; Oracles: RFC 9112 §4's status line; Linux's accept(2), EINVAL for a
;;; socket that is not listening; and the windows the checks choose: a
;;; listener ready at two windows in a row, none arriving between, has
;;; stalled, so one of W turns is found within 2W turns and a few more.
(import (rnrs) (srfi :64) (testing)
        (only (chezscheme) foreign-procedure machine-type symbol->string)
        (libuv) (uv-testing) (shell-testing)
        (http-server)
        (only (http-server private shell) make-shell shell-listen! shell-shutdown! shell-server shell-listener
              shell-listener-watch shell-connections wall-clock)
        (only (http-server server) server-phase)
        (only (http-server limits) limits-with default-limits))

(define c-shutdown (foreign-procedure "shutdown" (int int) int))

;; linux? : -> Boolean — machine types ending in "le" are Linux's.
(define (linux?)
  (let* ((name (symbol->string (machine-type))) (k (string-length name)))
    (string=? (substring name (- k 2) k) "le")))

(define get (string->utf8 "GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"))

;; A rig: a loop, a shell listening on it with a window of `turns`, its port
;; and its log, newest first.
(define-record-type rig (fields loop shell port logged))

;; open-rig : Nat -> Rig
(define (open-rig turns)
  (let* ((loop (make-uv-loop))
         (logged (vector '()))
         (sh (make-shell loop (lambda (request) (make-response 200 #f '() (string->utf8 "ok")))
                         (limits-with default-limits (list (cons 'listener-watch-turns turns)))
                         wall-clock
                         (lambda (what details)
                           (vector-set! logged 0 (cons (cons what details) (vector-ref logged 0)))))))
    (make-rig loop sh (shell-listen! sh "127.0.0.1" 0) logged)))

;; rig-log : Rig -> (Listof (Pair Symbol (Listof Any))) — oldest first.
(define (rig-log r) (reverse (vector-ref (rig-logged r) 0)))

;; stopped? : Rig -> Boolean
(define (stopped? r) (eq? (server-phase (shell-server (rig-shell r))) 'stopped))

;; close-rig! : Rig -> (Listof Any)
;; Shut the rig's server down and run its loop until nothing is left on it,
;; then close the loop: the handles still live, none if all went.
(define (close-rig! r)
  (shell-shutdown! (rig-shell r))
  (run-shell-until (rig-loop r) (rig-shell r)
                   (lambda () (null? (uv-loop-live-handles (rig-loop r)))) 1000)
  (let ((live (uv-loop-live-handles (rig-loop r))))
    (when (null? live) (uv-loop-close! (rig-loop r)))
    live))

;; status-line : Client -> String — the first 12 bytes it read, as text.
(define (status-line cl)
  (let ((bv (client-bytes cl)))
    (if (< (bytevector-length bv) 12)
        "short"
        (let ((head (make-bytevector 12)))
          (bytevector-copy! bv 0 head 0 12)
          (utf8->string head)))))

;; dies-within : Nat Nat -> (List Symbol Boolean)
;; A server with a window of `turns` whose listener is shut down for
;; reading, turned at most `cap` times: whether it stopped in them, and
;; whether its log then names the failure, EINVAL.  The rig is closed after.
(define (dies-within turns cap)
  (let ((r (open-rig turns)))
    (c-shutdown (uv-fileno (shell-listener (rig-shell r))) 0)
    (let* ((outcome (run-shell-until (rig-loop r) (rig-shell r) (lambda () (stopped? r)) cap))
           (failed (and (member '(listener-failed EINVAL) (rig-log r)) #t)))
      (close-rig! r)
      (list outcome failed))))

(run-suite "listener-watch-shell"
  (lambda ()
    ;; --- the handle ---
    (let* ((r (open-rig 1024)) (watch (shell-listener-watch (rig-shell r))))
      (test-equal "while it listens, the shell keeps a prepare handle, open and on its loop"
                  '(#t #t #t)
                  (list (uv-prepare? watch) (uv-handle-open? watch)
                        (and (memq watch (uv-loop-live-handles (rig-loop r))) #t)))
      (test-equal "shut down, nothing is left on the loop, and the shell keeps no watch"
                  '(() #f)
                  (let ((live (close-rig! r)))
                    (list live (shell-listener-watch (rig-shell r))))))

    ;; --- a healthy listener, every turn a window ---
    (let* ((r (open-rig 1))
           (clients (map (lambda (i) (open-client (rig-loop r) (rig-port r) get #t)) '(1 2 3 4 5))))
      (test-eq "five clients that connect at once all read their stream's end"
               'satisfied
               (run-shell-until (rig-loop r) (rig-shell r)
                                (lambda () (for-all (lambda (cl) (eq? (client-end cl) 'eof)) clients))
                                2000))
      (test-equal "each was answered 200"
                  '("HTTP/1.1 200" "HTTP/1.1 200" "HTTP/1.1 200" "HTTP/1.1 200" "HTTP/1.1 200")
                  (map status-line clients))
      (test-equal "and the log names no connection the watch took, and no failure"
                  '()
                  (filter (lambda (line) (memq (car line) '(listener-probe-accepted listener-failed)))
                          (rig-log r)))
      (for-each client-close! clients)
      (test-equal "shut down, nothing is left on its loop" '() (close-rig! r)))

    ;; --- a dead listener ---
    (when (linux?)
      (test-equal "a window of 50 turns: the failure is logged, EINVAL, and the server stopped, within 150 turns"
                  '(satisfied #t) (dies-within 50 150))
      (test-equal "a window of 1 000: not within 150 turns"
                  '(iterations-exhausted #f) (dies-within 1000 150))
      (test-equal "and within 2 500"
                  '(satisfied #t) (dies-within 1000 2500)))))
