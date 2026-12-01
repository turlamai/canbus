#lang racket/base

;; Platform detection and lazy libc loading for the SocketCAN transport.
;;
;; SocketCAN is Linux-only; this module keeps the predicate and the FFI
;; handle in one place so the rest of the package (and importers on any
;; platform) never touch the foreign library directly.
;;
;; errno handling: #:save-errno 'posix makes each foreign call record
;; its errno for (saved-errno); strerror turns it into text. (The box
;; form of #:save-errno is rejected by Racket's FFI on every version
;; this package supports.)

(require ffi/unsafe)

(provide linux?
         (struct-out socketcan-ffi)
         socketcan-available?
         socketcan-procs
         socketcan-last-errno
         socketcan-errno-text)

;; SocketCAN exists only on Linux. Checking the library subpath (rather
;; than the path convention alone) keeps the transport honest on the
;; other unixes, which share the convention but not AF_CAN.
(define (linux?)
  (and (eq? (system-path-convention-type) 'unix)
       (not (regexp-match? #rx"macosx" (format "~a" (system-library-subpath))))))

(struct socketcan-ffi
  (socket ioctl bind send recv close setsockopt strerror))

(define ffi-box (box #f))

(define (socketcan-procs/lazy)
  (or (unbox ffi-box)
      (let ([f (load-socketcan-ffi!)])
        (and f (begin (set-box! ffi-box f) f)))))

;; The resolved FFI handle, or #f when the platform cannot provide one
;; (non-Linux, or a libc without the needed symbols). Callers treat #f
;; as "SocketCAN is not available on this system".
(define (socketcan-procs)
  (and (linux?) (socketcan-procs/lazy)))

;; Cheap predicate for callers that need to decide before opening (the
;; tests use it to gate the transport suite).
(define (socketcan-available?)
  (and (socketcan-procs) #t))

;; errno recorded by the immediately preceding foreign call.
(define (socketcan-last-errno)
  (saved-errno))

(define (socketcan-errno-text)
  (define f (unbox ffi-box))
  (if f
      (format "errno ~a (~a)"
              (socketcan-last-errno)
              ((socketcan-ffi-strerror f) (socketcan-last-errno)))
      (format "errno ~a" (socketcan-last-errno))))

(define (load-socketcan-ffi!)
  (with-handlers ([exn:fail? (lambda (_) #f)])
    (define lib
      (with-handlers ([exn:fail? (lambda (_) (ffi-lib "libc.so"))])
        (ffi-lib "libc.so.6")))
    (socketcan-ffi
     (get-ffi-obj "socket" lib (_fun #:save-errno 'posix _int _int _int -> _int))
     (get-ffi-obj "ioctl" lib (_fun #:save-errno 'posix _int _uint _pointer -> _int))
     (get-ffi-obj "bind" lib (_fun #:save-errno 'posix _int _pointer _int -> _int))
     (get-ffi-obj "send" lib (_fun #:save-errno 'posix _int _bytes _int _int -> _int))
     (get-ffi-obj "recv" lib (_fun #:save-errno 'posix _int _bytes _int _int -> _int))
     (get-ffi-obj "close" lib (_fun #:save-errno 'posix _int -> _int))
     (get-ffi-obj "setsockopt" lib
                  (_fun #:save-errno 'posix _int _int _int _pointer _int -> _int))
     (get-ffi-obj "strerror" lib (_fun _int -> _string/latin-1)))))
