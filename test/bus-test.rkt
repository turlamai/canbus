#lang racket/base

;; Transport tests. The SocketCAN FFI exists only on Linux, and the
;; round-trips need a virtual CAN interface (vcan0) to exchange frames
;; on, so the suite gates on both: off Linux --- or without vcan0 --- it
;; verifies the platform refusal path and skips the bus traffic. CI
;; (ci.yml) creates vcan0 on the ubuntu job.
;;
;; Physical adapter qualification is tracked separately in the repo's
;; implementation issue, per the maintainer guide.

(require rackunit
         "../main.rkt")

;; canbus-available? probes the real thing (a throwaway AF_CAN socket),
;; so hosted-runner kernels that cannot do AF_CAN at all gate the whole
;; transport suite off here.
(define usable? (canbus-available?))
(define vcan-up? (and usable? (member "vcan0" (can-interfaces) equal?)))

;; rackunit has no built-in gating form; a gated test simply does not
;; run (and does not fail) when its condition is false.
(define-syntax-rule (test-when cond body ...)
  (when cond body ...))

;; ---------------------------------------------------------------------------
;; Platform refusal (runs everywhere the transport is unavailable)
;; ---------------------------------------------------------------------------

(test-case "without a usable AF_CAN, opening refuses clearly"
  ;; off Linux the libc guard fires; hosted-runner kernels that cannot
  ;; do AF_CAN raw sockets report it at socket()
  (test-when (not usable?)
    (check-exn #rx"only available on Linux|socket[(][)] failed"
               (lambda () (open-can "vcan0")))))

(test-case "on Linux without a CAN interface, opening fails clearly"
  ;; short name so the length check does not fire first
  (test-when (and usable? (not vcan-up?))
    (check-exn #rx"not found"
               (lambda () (open-can "nosuchcan0")))))

;; ---------------------------------------------------------------------------
;; Frame traffic over vcan0. Two sockets per round-trip: raw CAN
;; sockets do not receive their own frames by default.
;; ---------------------------------------------------------------------------

;; Wait for one frame, tolerating the reader's ~5ms poll cadence.
(define (recv-one! rx)
  (can-recv! rx #:timeout-ms 2000))

(define (drain! rx)
  (let loop ()
    (when (can-recv! rx #:timeout-ms 0)
      (loop))))

(define (roundtrip-check label frame #:fd? [fd? #f])
  (test-case label
    (test-when vcan-up?
      (call-with-can-bus
       "vcan0" #:fd? fd?
       (lambda (tx)
         (call-with-can-bus
          "vcan0" #:fd? fd?
          (lambda (rx)
            (drain! rx)
            (can-send! tx frame)
            (check-equal? (recv-one! rx) frame))))))))

(roundtrip-check "classic standard frame round-trips on vcan0"
                 (make-can-frame #x123 #"ping??"))

(roundtrip-check "extended identifier frame round-trips on vcan0"
                 ; an 8-byte payload keeps this on the classic wire layout
                 (make-can-frame #x1F00315 #"extendo!" #:extended? #t))

(roundtrip-check "remote request frame round-trips on vcan0"
                 (make-can-frame #x100 #"" #:remote? #t))

;; No error-frame round-trip: the kernel's handling of CAN_ERR writes
;; is driver-dependent, and the codec round-trip in frame-test.rkt
;; already pins the error-frame wire shape.

(roundtrip-check "CAN FD frame round-trips on vcan0"
                 #:fd? #t
                 (make-can-frame #x123 (make-bytes 64 #xCD) #:brs? #t #:esi? #t))

(roundtrip-check "classic frames still flow on an FD-enabled socket"
                 #:fd? #t
                 (make-can-frame #x7FF #"classic"))

(test-case "FD frames on a classic bus are refused"
  (test-when vcan-up?
    (call-with-can-bus
     "vcan0"
     (lambda (tx)
       (check-exn #rx"#:fd[?]"
                  (lambda ()
                    (can-send! tx (make-can-frame #x123 (make-bytes 12 1)))))))))

;; ---------------------------------------------------------------------------
;; Bounded receive and clean shutdown
;; ---------------------------------------------------------------------------

(test-case "receive is bounded: an idle bus times out to #f"
  (test-when vcan-up?
    (call-with-can-bus
     "vcan0"
     (lambda (rx)
       (define t0 (current-inexact-milliseconds))
       (check-false (can-recv! rx #:timeout-ms 150))
       (define elapsed (- (current-inexact-milliseconds) t0))
       (check-true (and (>= elapsed 140) (<= elapsed 2000))
                   (format "timeout took ~ams" elapsed))))))

(test-case "shutdown is clean and idempotent"
  (test-when vcan-up?
    (define bus (open-can "vcan0"))
    (define reader (unbox (can-bus-thread-box bus)))
    (can-send! bus (make-can-frame #x321 #"bye"))
    (close-can! bus)
    (close-can! bus) ; second close is a no-op
    (check-true (thread-dead? reader))
    (check-false (can-bus-open? bus))
    ;; operations after close raise instead of touching the dead socket
    (check-exn #rx"closed" (lambda () (can-send! bus (make-can-frame #x321 #"x"))))
    (check-exn #rx"closed" (lambda () (can-recv! bus)))))

(test-case "call-with-can-bus closes the bus on error"
  (test-when vcan-up?
    (define bus #f)
    (check-exn #rx"boom"
               (lambda ()
                 (call-with-can-bus
                  "vcan0"
                  (lambda (b)
                    (set! bus b)
                    (error 'boom)))))
    (check-true (and bus (not (can-bus-open? bus))))))
