;;; Development toolchain for chez-http-server.
;;;
;;; Enter it with scripts/guix-env, which pins Guix to channels.scm and runs
;;; this manifest in a container. Plain `guix shell -m manifest.scm` also
;;; loads this file, but against whatever Guix you have pulled.

(use-modules (guix packages)
             (guix gexp)
             (guix git-download)
             (guix utils)
             (gnu packages chez)
             (gnu packages libevent)
             (gnu packages package-management))

;; Chez at this project's floor, 10.4.1 (README.org, ci.yml's
;; CHEZ_FLOOR_VERSION). The pin packages 10.4.0, so this is Guix's own
;; recipe at the v10.4.1 tag. The first `scripts/guix-env` builds it, in
;; about two minutes; later ones reuse the store item. chez-libuv's
;; manifest.scm defines the same package, so the two share one store item.
;;
;; - Its boot files are rebuilt from the same source: Chez refuses to build
;;   from boot files of another version. The input keeps
;;   chez-scheme-for-racket's label, which chez-scheme's own recipe
;;   replaces under that name.
;; - Chez's own test suite is off. It takes over an hour, and no substitute
;;   server will ever have this variant, so every machine and every pin bump
;;   would pay it. `make check-guix` checks this Chez's version and
;;   threading, then runs this project's suites on it.
;; - Overriding the arguments evaluates the parent's with this-package bound
;;   to the parent, so its unpack phase would unpack 10.4.0's source. It is
;;   replaced with one that unpacks this source.
(define chez-scheme-source
  (origin
    (inherit (package-source chez-scheme))
    (uri (git-reference
          (url "https://github.com/cisco/ChezScheme")
          (commit "v10.4.1")))
    (sha256
     (base32 "0hkqh86hqgrs7lyapm26iq3nz7n2hr0hr9d524wf2rlp8ky3iik5"))
    (file-name (git-file-name "chez-scheme" "10.4.1"))))

(define chez-scheme-bootfiles-at-floor
  (package
    (inherit chez-scheme-bootstrap-bootfiles)
    (version "10.4.1")
    (source chez-scheme-source)))

(define chez-scheme-at-floor
  (package
    (inherit chez-scheme)
    (version "10.4.1")
    (source chez-scheme-source)
    (arguments
     (substitute-keyword-arguments (package-arguments chez-scheme)
       ((#:tests? _ #t) #f)
       ((#:phases phases)
        #~(modify-phases #$phases
            (replace 'unpack
              (lambda _
                ((assoc-ref %standard-phases 'unpack)
                 #:source #$chez-scheme-source)))))))
    (inputs
     (modify-inputs (package-inputs chez-scheme)
       (replace "chez-scheme-for-racket-bootstrap-bootfiles"
         chez-scheme-bootfiles-at-floor)))))

;; Akku 1.2.0, for `make check-akku-lock` and `make check-akku`. The pin
;; packages 1.1.0, which knows only the archive's old signing key and so
;; refuses today's index. This is Guix's own recipe at the v1.2.0 tag's
;; commit, built the first time in under a minute.
(define akku-at-1.2.0
  (package
    (inherit akku)
    (version "1.2.0")
    (source
     (origin
       (inherit (package-source akku))
       (uri (git-reference
             (url "https://gitlab.com/akkuscm/akku.git")
             (commit "4e734dfce6baa4f92ce17a40fb49db9abe58c0fa")))
       (sha256
        (base32 "14psjpjfmmfiz9vyirb6anc0z8p32m71mmp748zvzlxisn5d4ch5"))
       (file-name (git-file-name "akku" "1.2.0"))))))

(concatenate-manifests
 (list
  (packages->manifest
   (list chez-scheme-at-floor
         ;; libuv 1.52.1. The pin's public `libuv` is 1.44.2, below
         ;; chez-libuv's floor (1.48.0), which its Makefile would pass over
         ;; for a vendored build. This one is node's, hidden from
         ;; `guix search` but public in (gnu packages libevent).
         libuv-for-node-lts
         akku-at-1.2.0))
  (specifications->manifest
   '(;; pkg-config finds the libuv above; gcc-toolchain builds
     ;; chez-libuv's shim against it, and vtest2.
     "pkg-config" "gcc-toolchain"
     ;; vtest2's build: pcre2 and zlib it links, python3 and awk generate
     ;; two of its headers.
     "pcre2" "zlib" "python"
     ;; The real clients tests/test-clients.sps runs against the server:
     ;; curl, and ab, which httpd installs. curl also fetches oha and the
     ;; docs site's chez-cmark-gfm archive.
     "curl" "httpd"
     ;; `make site` renders docs/ through chez-cmark-gfm, which loads this
     ;; C library when it is imported.
     "cmark-gfm"
     ;; `make submodules` clones the pinned dependencies, and `make
     ;; check-pins` reads them. nss-certs lets git and curl check the TLS
     ;; certificates of what they fetch. The container gives git no
     ;; identity or credentials.
     "git" "nss-certs"
     ;; What the Makefile, the scripts and the suites' children shell out
     ;; to; tar and xz unpack the chez-cmark-gfm archive. The container has
     ;; nothing else.
     "bash" "coreutils" "make" "grep" "sed" "gawk" "findutils"
     "diffutils" "tar" "xz"))))
