#lang racket/base

;; CAN frame model and wire codec for the Linux kernel frame layouts:
;; struct can_frame (classic CAN, 16 bytes) and struct canfd_frame
;; (CAN FD, 72 bytes), both little-endian as the kernel lays them out.
;;
;; Pure Racket with no FFI: this module imports and its tests run on
;; every platform. The transport in bus.rkt is the only Linux-bound
;; part of the package.

(require racket/contract)

(provide (struct-out can-frame)
         (contract-out
          [make-can-frame
           (->* (exact-nonnegative-integer? bytes?)
                (#:extended? boolean?
                 #:remote? boolean?
                 #:error? boolean?
                 #:brs? boolean?
                 #:esi? boolean?)
                can-frame?)]
          [can-frame->bytes (-> can-frame? bytes?)]
          [can-frame->fd-bytes (-> can-frame? bytes?)]
          [bytes->can-frame (->* (bytes?) (exact-nonnegative-integer?) can-frame?)]
          [can-frame-classic? (-> can-frame? boolean?)])
         can-sff-mask
         can-eff-mask
         can-eff-flag
         can-rtr-flag
         can-err-flag
         can-max-dlen
         canfd-max-dlen
         can-frame-size
         canfd-frame-size
         canfd-brs-flag
         canfd-esi-flag)

;; ---------------------------------------------------------------------------
;; Kernel constants (uapi/linux/can.h)
;; ---------------------------------------------------------------------------

(define can-sff-mask #x7FF)         ; 11-bit standard identifier mask
(define can-eff-mask #x1FFFFFFF)    ; 29-bit extended identifier mask
(define can-eff-flag #x80000000)    ; frame uses an extended identifier
(define can-rtr-flag #x40000000)    ; remote transmission request
(define can-err-flag #x20000000)    ; error frame
(define can-max-dlen 8)             ; classic CAN payload limit
(define canfd-max-dlen 64)          ; CAN FD payload limit
(define can-frame-size 16)          ; sizeof(struct can_frame)
(define canfd-frame-size 72)        ; sizeof(struct canfd_frame)
(define canfd-brs-flag #x01)        ; FD flags: bitrate switch
(define canfd-esi-flag #x02)        ; FD flags: error state indicator

;; ---------------------------------------------------------------------------
;; Frame model
;; ---------------------------------------------------------------------------

;; One CAN or CAN FD frame. `data` is the payload as bytes. A frame
;; needs the CAN FD wire layout when it sets brs?/esi? or carries more
;; than 8 payload bytes (see can-frame-classic?); remote (RTR) frames
;; carry no payload, and error frames use the payload for error details.
(struct can-frame
  (id            ; 11-bit (standard) or 29-bit (extended) identifier
   data          ; payload bytes, 0..8 classic, 0..64 FD
   extended?     ; identifier uses the 29-bit format
   remote?       ; remote transmission request (classic only)
   error?        ; error frame reported by the driver
   brs?          ; FD: bitrate switch
   esi?)         ; FD: error state indicator
  #:transparent)

(define (can-frame-classic? f)
  (and (<= (bytes-length (can-frame-data f)) can-max-dlen)
       (not (can-frame-brs? f))
       (not (can-frame-esi? f))))

;; Validating constructor. The plain struct is kept transparent so
;; frames compare, print and round-trip easily; `make-can-frame` is the
;; checking entry point and the transport only sends validated frames.
(define (make-can-frame id
                        data
                        #:extended? [extended? #f]
                        #:remote? [remote? #f]
                        #:error? [error? #f]
                        #:brs? [brs? #f]
                        #:esi? [esi? #f])
  (unless (exact-nonnegative-integer? id)
    (raise-argument-error 'make-can-frame "exact-nonnegative-integer?" id))
  (unless (bytes? data)
    (raise-argument-error 'make-can-frame "bytes?" data))
  (define id-limit (if extended? can-eff-mask can-sff-mask))
  (when (> id id-limit)
    (raise-argument-error
     'make-can-frame
     (format "identifier <= #x~x~a" id-limit
             (if extended? "" " (use #:extended? #t for 29-bit ids)"))
     id))
  (when (> (bytes-length data) canfd-max-dlen)
    (raise-argument-error
     'make-can-frame (format "payload of at most ~a bytes" canfd-max-dlen) data))
  (when (and remote? (not (zero? (bytes-length data))))
    (raise-argument-error 'make-can-frame
                          "payload-less frame (RTR frames carry no data)"
                          data))
  (when (and remote? (or brs? esi?))
    (raise-argument-error 'make-can-frame
                          "classic frame (RTR frames have no FD flags)"
                          (list 'brs? brs? 'esi? esi?)))
  (can-frame id data extended? remote? error? brs? esi?))

;; ---------------------------------------------------------------------------
;; Wire codec
;; ---------------------------------------------------------------------------

;; Wire identifier: the plain id ORed with the EFF/RTR/ERR flags the
;; frame sets, exactly as can_id is composed in the kernel headers.
(define (frame->wire-id f)
  (bitwise-ior (can-frame-id f)
               (if (can-frame-extended? f) can-eff-flag 0)
               (if (can-frame-remote? f) can-rtr-flag 0)
               (if (can-frame-error? f) can-err-flag 0)))

(define (put-u32le! buf at v)
  (bytes-set! buf at (bitwise-and v #xFF))
  (bytes-set! buf (+ at 1) (bitwise-and (arithmetic-shift v -8) #xFF))
  (bytes-set! buf (+ at 2) (bitwise-and (arithmetic-shift v -16) #xFF))
  (bytes-set! buf (+ at 3) (bitwise-and (arithmetic-shift v -24) #xFF)))

(define (get-u32le buf at)
  (+ (bytes-ref buf at)
     (* (bytes-ref buf (+ at 1)) 256)
     (* (bytes-ref buf (+ at 2)) 65536)
     (* (bytes-ref buf (+ at 3)) 16777216)))

;; struct can_frame: can_id u32, len u8 (dlc), pad, res0, res1,
;; data[8]. Raises when the frame needs the FD layout.
(define (can-frame->bytes f)
  (unless (can-frame-classic? f)
    (raise-argument-error
     'can-frame->bytes
     (format "classic frame (payload <= ~a bytes, no BRS/ESI); use can-frame->fd-bytes for FD frames"
             can-max-dlen)
     f))
  (define buf (make-bytes can-frame-size 0))
  (put-u32le! buf 0 (frame->wire-id f))
  (bytes-set! buf 4 (bytes-length (can-frame-data f)))
  (bytes-copy! buf 8 (can-frame-data f))
  buf)

;; struct canfd_frame: can_id u32, len u8, flags u8 (BRS/ESI), res0,
;; res1, data[64]. `len` is the plain byte count (not a DLC code).
(define (can-frame->fd-bytes f)
  (when (can-frame-remote? f)
    (raise-argument-error 'can-frame->fd-bytes "non-RTR frame (CAN FD has no remote requests)" f))
  (define buf (make-bytes canfd-frame-size 0))
  (put-u32le! buf 0 (frame->wire-id f))
  (bytes-set! buf 4 (bytes-length (can-frame-data f)))
  (bytes-set! buf 5 (bitwise-ior (if (can-frame-brs? f) canfd-brs-flag 0)
                                 (if (can-frame-esi? f) canfd-esi-flag 0)))
  (bytes-copy! buf 8 (can-frame-data f))
  buf)

;; Decode one kernel frame. A 16-byte buffer is struct can_frame, a
;; 72-byte one is struct canfd_frame; any other length raises (short
;; reads never reach a raw CAN socket's callers). RTR frames decode
;; with empty data: the requested-length DLC is not represented in the
;; frame model.
(define (bytes->can-frame buf [n (bytes-length buf)])
  (unless (and (bytes? buf) (>= (bytes-length buf) n))
    (raise-argument-error 'bytes->can-frame "buffer covering n bytes" buf))
  (define raw-id (get-u32le buf 0))
  (define extended? (not (zero? (bitwise-and raw-id can-eff-flag))))
  (define remote? (not (zero? (bitwise-and raw-id can-rtr-flag))))
  (define error? (not (zero? (bitwise-and raw-id can-err-flag))))
  (define id
    (bitwise-and raw-id (if extended? can-eff-mask can-sff-mask)))
  (cond
    [(= n can-frame-size)
     (define dlc (bytes-ref buf 4))
     (when (> dlc can-max-dlen)
       (raise-argument-error
        'bytes->can-frame "classic frame with DLC <= 8" dlc))
     (can-frame id (if remote? #"" (subbytes buf 8 (+ 8 dlc)))
                extended? remote? error? #f #f)]
    [(= n canfd-frame-size)
     (when remote?
       (raise-argument-error 'bytes->can-frame "non-RTR FD frame (CAN FD has no remote requests)" buf))
     (define len (bytes-ref buf 4))
     (when (> len canfd-max-dlen)
       (raise-argument-error 'bytes->can-frame "FD frame with length <= 64" len))
     (define flags (bytes-ref buf 5))
     (can-frame id (subbytes buf 8 (+ 8 len))
                extended? #f error?
                (not (zero? (bitwise-and flags canfd-brs-flag)))
                (not (zero? (bitwise-and flags canfd-esi-flag))))]
    [else
     (raise-argument-error
      'bytes->can-frame
      (format "buffer of ~a (classic) or ~a (FD) bytes" can-frame-size canfd-frame-size)
      n)]))
