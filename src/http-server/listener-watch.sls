#!r6rs
;;; (http-server listener-watch) — the verdicts that tell a listener that
;;; has stopped accepting from a busy loop.
;;;
;;; PURE functional core: imports only (rnrs), reads no clock and no socket.
;;; Like a wheel, a watch is linear: its procedures update it in place, and
;;; none allocates.
;;;
;;; WHY.  On Unix libuv 1.52.1 drops a failed accept without telling anyone
;;; (src/unix/stream.c's uv__server_io), and the socket stays ready, so the
;;; loop turns as fast as it can, accepting nothing.  Nothing reports that:
;;; it shows only as turns that pass while the listener stays ready and no
;;; connection arrives.
;;;
;;; THE CONTRACT.  The shell tells the watch each connection the listener
;;; hands over (listener-watch-arrived!), and each WINDOW, a fixed count of
;;; its loop's turns, that has passed (listener-watch-window!).  A window in
;;; which a connection arrived asks for nothing.  After one in which none
;;; did, the shell asks the socket whether a connection waits on it, and
;;; tells the watch (listener-watch-probed!).  A listener found ready at one
;;; probe is `suspect`: a connection may have come since the loop last
;;; looked.  Found ready again at the next, with no arrival between, it has
;;; `stalled`: a window of turns passed over a waiting connection and took
;;; none.  A probe that finds it not ready, or an arrival, clears the
;;; suspicion: it is `listening`.  A loop that blocks takes no turns, so an
;;; idle server's windows never pass.
;;;
;;; A STALLED LISTENER IS ASKED ONCE MORE, by an accept of the shell's own,
;;; whose answer decides (listener-watch-accepted!).  It took a connection,
;;; or none waits after all: the listener listens.  The process is out of
;;; descriptors: libuv accepts and closes what waits through a descriptor it
;;; keeps spare, handing no connection over, so the listener listens.  The call was interrupted: it is asked again at
;;; the next window.  Any other errno is why libuv's accepts fail, and the
;;; listener has `failed`.
(library (http-server listener-watch)
  (export listener-watch-verdicts
          make-listener-watch listener-watch?
          listener-watch-arrived! listener-watch-window! listener-watch-probed!
          listener-watch-accepted!)
  (import (rnrs))

  ;; listener-watch-verdicts : (Listof Symbol)
  ;; What a probe is answered with, `listening`, `suspect` or `stalled`, and
  ;; an accept, `listening`, `suspect` or `failed`.
  (define listener-watch-verdicts '(listening suspect stalled failed))

  ;; make-listener-watch : -> ListenerWatch
  ;; listener-watch? : Any -> Boolean
  (define-record-type (listener-watch make-listener-watch listener-watch?)
    (fields (mutable arrived? watch-arrived? watch-arrived?-set!)   ; in the window under way
            (mutable suspect? watch-suspect? watch-suspect?-set!))
    (protocol (lambda (new) (lambda () (new #f #f)))))

  ;; listener-watch-arrived! : ListenerWatch -> Void
  ;; The listener has handed over a connection: its window asks for no
  ;; probe, and the listener is not suspect.
  (define (listener-watch-arrived! w)
    (watch-arrived?-set! w #t)
    (watch-suspect?-set! w #f))

  ;; listener-watch-window! : ListenerWatch -> Boolean
  ;; A window of the loop's turns has passed, and the next begins: #t if no
  ;; connection arrived in it, and the listener is to be probed.
  (define (listener-watch-window! w)
    (cond ((watch-arrived? w) (watch-arrived?-set! w #f) #f)
          (else #t)))

  ;; listener-watch-probed! : ListenerWatch Boolean -> (U 'listening 'suspect 'stalled)
  ;; The socket was asked whether a connection waits on it, and answered
  ;; `ready?` (anything but a boolean is an assertion violation): `listening`
  ;; if none does, `suspect` the first time one does, `stalled` the next.
  (define (listener-watch-probed! w ready?)
    (unless (boolean? ready?)
      (assertion-violation 'listener-watch-probed! "not a probe's answer" ready?))
    (cond ((not ready?) (watch-suspect?-set! w #f) 'listening)
          ((watch-suspect? w) 'stalled)
          (else (watch-suspect?-set! w #t) 'suspect)))

  ;; listener-watch-accepted! : ListenerWatch Symbol -> (U 'listening 'suspect 'failed)
  ;; An accept on a stalled listener answered `answer`, `accepted` or its
  ;; errno's name (anything but a symbol is an assertion violation):
  ;; `listening`, the suspicion cleared; `suspect`, to be asked again; or
  ;; `failed` (A STALLED LISTENER IS ASKED ONCE MORE).
  (define (listener-watch-accepted! w answer)
    (unless (symbol? answer)
      (assertion-violation 'listener-watch-accepted! "not an accept's answer" answer))
    (case answer
      ((accepted EMFILE ENFILE EAGAIN EWOULDBLOCK ECONNABORTED)
       (watch-suspect?-set! w #f)
       'listening)
      ((EINTR) 'suspect)
      (else 'failed))))
