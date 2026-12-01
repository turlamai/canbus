#lang racket/base

;; Wire-frame codec tests. Pure: they run on every platform and pin the
;; kernel layouts byte for byte, including the flag composition in
;; can_id and the FD flags byte.

(require rackunit
         "../frame.rkt"
         "../main.rkt")

;; ---------------------------------------------------------------------------
;; Encoding: struct can_frame (16 bytes)
;; ---------------------------------------------------------------------------

(test-case "classic standard frame"
  (define buf (can-frame->bytes (make-can-frame #x123 #"hello?")))
  (check-equal? (bytes-length buf) 16)
  ;; can_id = 0x123 little-endian, dlc = 6, data at offset 8, padded
  (check-equal? buf (bytes #x23 #x01 #x00 #x00 #x06 #x00 #x00 #x00
                           #x68 #x65 #x6c #x6c #x6f #x3f #x00 #x00)))

(test-case "extended identifier sets the EFF flag"
  (define buf (can-frame->bytes (make-can-frame #x1ABCDEF #"x" #:extended? #t)))
  (check-equal? (subbytes buf 0 4)
                (integer->integer-bytes (bitwise-ior #x1ABCDEF #x80000000)
                                        4 #f #f)))

(test-case "remote transmission request sets RTR with zero dlc"
  (define buf (can-frame->bytes (make-can-frame #x100 #"" #:remote? #t)))
  ;; can_id = #x100 | CAN_RTR_FLAG = #x40000100, little-endian
  (check-equal? (subbytes buf 0 5)
                (bytes #x00 #x01 #x00 #x40 #x00)))

(test-case "error frame sets the ERR flag"
  (define buf (can-frame->bytes (make-can-frame #x88 #"\x01\x02" #:error? #t)))
  (check-equal? (subbytes buf 0 4)
                (integer->integer-bytes (bitwise-ior #x88 #x20000000)
                                        4 #f #f))
  (check-equal? (bytes-ref buf 4) 2))

(test-case "full classic payload"
  (define data (make-bytes 8 #xAB))
  (define buf (can-frame->bytes (make-can-frame #x7FF data)))
  (check-equal? (bytes-ref buf 4) 8)
  (check-equal? (subbytes buf 8) data))

;; ---------------------------------------------------------------------------
;; Encoding: struct canfd_frame (72 bytes)
;; ---------------------------------------------------------------------------

(test-case "FD frame with bitrate switch and error state indicator"
  (define data (make-bytes 64 #xCD))
  (define buf (can-frame->fd-bytes (make-can-frame #x123 data #:brs? #t #:esi? #t)))
  (check-equal? (bytes-length buf) 72)
  (check-equal? (subbytes buf 0 4) (bytes #x23 #x01 #x00 #x00))
  (check-equal? (bytes-ref buf 4) 64)         ; len, a plain byte count
  (check-equal? (bytes-ref buf 5) #x03)       ; BRS | ESI
  (check-equal? (subbytes buf 8) data))

(test-case "FD frame without flags is still a valid FD frame"
  (define buf (can-frame->fd-bytes (make-can-frame #x123 #"ab")))
  (check-equal? (bytes-ref buf 4) 2)
  (check-equal? (bytes-ref buf 5) 0))

;; ---------------------------------------------------------------------------
;; Decoding
;; ---------------------------------------------------------------------------

(test-case "decode mirrors encode for every classic frame shape"
  (define frames
    (list (make-can-frame #x123 #"hello?")
          (make-can-frame #x1ABCDEF #"x" #:extended? #t)
          (make-can-frame #x100 #"" #:remote? #t)
          (make-can-frame #x88 #"\x01\x02" #:error? #t)
          (make-can-frame 0 #"")))
  (for ([f (in-list frames)])
    (check-equal? (bytes->can-frame (can-frame->bytes f)) f)
    (check-equal? (can-frame-classic? f) #t)))

(test-case "decode mirrors encode for FD frames"
  (define frames
    (list (make-can-frame #x123 (make-bytes 64 #xCD) #:brs? #t #:esi? #t)
          (make-can-frame #x1ABCDEF #"payload" #:extended? #t #:brs? #t)
          (make-can-frame #x7FF (make-bytes 12 1))))
  (for ([f (in-list frames)])
    (check-equal? (bytes->can-frame (can-frame->fd-bytes f)) f)
    (check-equal? (can-frame-classic? f) #f)))

(test-case "decode applies the identifier masks"
  (define (id-frame-buf raw-id)
    (define buf (make-bytes 16 0))
    (integer->integer-bytes raw-id 4 #f #f buf 0)
    buf)
  ;; EFF bit set: 29-bit id space
  (check-equal?
   (can-frame-id (bytes->can-frame (id-frame-buf #x81ABCDEF)))
   #x1ABCDEF)
  ;; no EFF bit: id clipped to 11 bits even if garbage sits above
  (check-equal?
   (can-frame-id (bytes->can-frame (id-frame-buf #x00000FFF)))
   #x7FF))

(test-case "decode rejects illegal inputs"
  ;; classic dlc above 8 cannot come from a real can_frame read
  (check-exn exn:fail:contract?
             (lambda ()
               (bytes->can-frame (bytes #x00 #x00 #x00 #x00 #x09
                                         0 0 0 0 0 0 0 0 0 0 0 0) 16)))
  ;; neither 16 nor 72 bytes
  (check-exn exn:fail:contract? (lambda () (bytes->can-frame (make-bytes 20))))
  ;; FD length above 64
  (define bogus (make-bytes 72 0))
  (bytes-set! bogus 4 65)
  (check-exn exn:fail:contract? (lambda () (bytes->can-frame bogus 72))))

;; ---------------------------------------------------------------------------
;; Construction validation
;; ---------------------------------------------------------------------------

(test-case "make-can-frame validates"
  ;; standard id above 11 bits, with the extended-id hint
  (check-exn #rx"#:extended" (lambda () (make-can-frame #x800 #"x")))
  ;; extended id above 29 bits
  (check-exn exn:fail:contract? (lambda () (make-can-frame #x20000000 #"x"
                                                           #:extended? #t)))
  ;; payload above 64 bytes
  (check-exn exn:fail:contract? (lambda () (make-can-frame 1 (make-bytes 65))))
  ;; RTR frames carry no data and no FD flags
  (check-exn exn:fail:contract? (lambda () (make-can-frame 1 #"x" #:remote? #t)))
  (check-exn exn:fail:contract?
             (lambda () (make-can-frame 1 #"" #:remote? #t #:brs? #t)))
  ;; classic encoding refuses frames that need the FD layout
  (check-exn exn:fail:contract?
             (lambda () (can-frame->bytes (make-can-frame 1 (make-bytes 9)))))
  (check-exn exn:fail:contract?
             (lambda () (can-frame->bytes (make-can-frame 1 #"x" #:esi? #t))))
  ;; FD encoding refuses RTR (CAN FD has no remote requests)
  (check-exn exn:fail:contract?
             (lambda () (can-frame->fd-bytes (make-can-frame 1 #"" #:remote? #t)))))

(test-case "a 9-byte frame without FD flags is an FD frame"
  (define f (make-can-frame #x123 (make-bytes 9 7)))
  (check-equal? (can-frame-classic? f) #f)
  ;; and it wire-codes with the FD layout only
  (check-equal? (bytes-length (can-frame->fd-bytes f)) 72))

(test-case "constants match the kernel headers"
  (check-equal? can-sff-mask #x7FF)
  (check-equal? can-eff-mask #x1FFFFFFF)
  (check-equal? can-eff-flag #x80000000)
  (check-equal? can-rtr-flag #x40000000)
  (check-equal? can-err-flag #x20000000)
  (check-equal? can-frame-size 16)
  (check-equal? canfd-frame-size 72))
