#!r6rs
;;; (http-server private listener-probe) — what a listening socket itself
;;; says, asked through its descriptor: whether a connection waits on it, and
;;; what an accept answers.
;;;
;;; IMPERATIVE SHELL: system calls on a descriptor libuv owns.  libuv 1.52.1
;;; on Unix drops a failed accept without a word (src/unix/stream.c's
;;; uv__server_io), so the shell asks the socket itself when its listener
;;; watch finds turns passing with nothing accepted.  Unix only: on Windows
;;; libuv reports a failed accept to the listener's callback
;;; (src/win/tcp.c), and nothing here is called.
;;;
;;; The errno's name is libuv's own, uv_err_name of the errno negated, which
;;; is how libuv numbers a system error on Unix (include/uv/errno.h): the
;;; names chez-libuv's conditions carry, so EINVAL here is EINVAL there.
(library (http-server private listener-probe)
  (export listener-probe-supported? listener-ready? listener-accept!)
  (import (rnrs)
          (only (chezscheme) foreign-procedure machine-type symbol->string with-interrupts-disabled))

  ;; listener-probe-supported? : -> Boolean
  ;; Whether the socket can be asked here: #f on Windows, whose machine types
  ;; end in "nt".
  (define (listener-probe-supported?)
    (let* ((name (symbol->string (machine-type))) (k (string-length name)))
      (not (and (>= k 2) (string=? (substring name (- k 2) k) "nt")))))

  ;; The system's calls, bound the first time one is made, so that loading
  ;; the library asks nothing of a platform that never calls them.
  (define calls #f)
  (define (call k)
    (unless calls
      (set! calls
            (vector (foreign-procedure "poll" (u8* unsigned-long int) int)
                    (foreign-procedure "accept" (int uptr uptr) int)
                    (foreign-procedure "close" (int) int)
                    (foreign-procedure "(cs)s_errno" () int)
                    (foreign-procedure "uv_err_name" (int) string))))
    (vector-ref calls k))

  ;; pollin : Nat — POLLIN, a struct pollfd's "there is data to read", which
  ;; for a listening socket is a connection to accept (POSIX.1-2017 poll.h).
  (define pollin 1)

  ;; listener-ready? : Nat -> Boolean
  ;; Whether a poll of the descriptor, without waiting, reports anything: a
  ;; connection to accept, or a socket hung up or in error.  A struct pollfd
  ;; is an int and two shorts: the descriptor, the events asked for, and the
  ;; events found; poll answers how many descriptors it found any for.
  (define (listener-ready? fd)
    (let ((p (make-bytevector 8 0)))
      (bytevector-s32-native-set! p 0 fd)
      (bytevector-s16-native-set! p 4 pollin)
      (> ((call 0) p 1 0) 0)))

  ;; listener-accept! : Nat -> Symbol
  ;; Accept on the descriptor, which libuv has made non-blocking: `accepted`
  ;; if that took a connection, which is closed at once, or the errno's
  ;; name.  The errno is read in the same interrupt-free step as the call,
  ;; so nothing of Chez's runs between them.
  (define (listener-accept! fd)
    (let ((r (with-interrupts-disabled
              (let ((r ((call 1) fd 0 0)))
                (if (< r 0) (- ((call 3))) r)))))
      (cond ((< r 0) (string->symbol ((call 4) r)))
            (else ((call 2) r) 'accepted)))))
