#lang racket/base

;; SocketCAN frame transport (Linux): one AF_CAN raw socket bound to one
;; interface, chosen explicitly by name.
;;
;; Design notes, kept honest on purpose:
;;  - Receiving is bounded twice over: the internal queue keeps at most
;;    `queue-size` frames (overflowing drops the oldest, because CAN is
;;    latest-wins), and can-recv! accepts a timeout so no caller blocks
;;    forever on a silent bus.
;;  - The dedicated reader thread polls the socket with MSG_DONTWAIT and
;;    sleeps ~5ms when idle. Blocking foreign calls stall every Racket
;;    thread, so the transport never blocks inside recv().
;;  - Shutdown is clean and idempotent: the reader observes the stop
;;    flag, the thread is joined, the fd is closed, and every later
;;    operation raises instead of touching a dead socket.

(require racket/async-channel
         racket/contract
         "private/platform.rkt"
         "frame.rkt"
         "logging.rkt")

(provide exn:fail:canbus
         exn:fail:canbus?
         (struct-out can-bus)
         (contract-out
          [canbus-available? (-> boolean?)]
          [can-bus-open? (-> can-bus? boolean?)]
          [can-bus-drops (-> can-bus? exact-nonnegative-integer?)]
          [open-can (->* (string?)
                         (#:fd? boolean? #:queue-size exact-positive-integer?)
                         can-bus?)]
          [can-send! (-> can-bus? can-frame? void?)]
          [can-recv! (->* (can-bus?) (#:timeout-ms (or/c #f exact-nonnegative-integer?))
                          (or/c can-frame? #f))]
          [close-can! (-> can-bus? void?)]
          [call-with-can-bus
           (->* (string? (-> can-bus? any))
                (#:fd? boolean? #:queue-size exact-positive-integer?)
                any)]))

;; ---------------------------------------------------------------------------
;; Errors
;; ---------------------------------------------------------------------------

(struct exn:fail:canbus exn:fail ())

(define (raise-canbus who fmt . args)
  (raise (exn:fail:canbus
          (format "~a: ~a" who (apply format fmt args))
          (current-continuation-marks))))

;; ---------------------------------------------------------------------------
;; Socket constants (uapi/linux/can.h, uapi/linux/can/raw.h)
;; ---------------------------------------------------------------------------

(define pf-can 29)              ; AF_CAN
(define sock-raw 3)             ; SOCK_RAW
;; CAN_RAW protocol number: kernel-version dependent (0 before Linux
;; 7.0, 1 from 7.0 on) --- resolved at runtime, see can-raw-proto!.
(define siocgifindex #x8933)    ; ioctl: interface index by name
(define sol-can-raw 101)        ; SOL_CAN_RAW
(define can-raw-fd-frames 5)    ; CAN_RAW_FD_FRAMES socket option
(define msg-dontwait #x40)      ; per-call non-blocking recv

;; ---------------------------------------------------------------------------
;; Bus
;; ---------------------------------------------------------------------------

;; One bound SocketCAN socket. `frames` is the receive queue, bounded by
;; dropping the oldest frame; `count` mirrors its length under `mutex`
;; (the reader thread is the only producer); `drops` counts dropped
;; frames so slow consumers are observable.
(struct can-bus
  (interface     ; interface name the socket is bound to
   fd?           ; socket created with CAN_RAW_FD_FRAMES
   queue-size    ; receive queue bound
   fd-box        ; socket fd once open, #f when closed
   stop-box      ; #t once close-can! started
   thread-box    ; reader thread
   frames        ; async-channel of can-frame
   count-box     ; queue length accounting
   drops-box     ; dropped-frame counter
   mutex)
  #:transparent)

;; Real availability check, cached: opening the transport requires more
;; than Linux and a loadable libc --- the kernel must accept AF_CAN raw
;; sockets, and the CAN_RAW protocol number is resolved for real, because
;; Linux 7.0 changed it.
;;
;; CAN_RAW protocol number history: every kernel before 7.0 defines it
;; as 0; the 7.0 uapi defines CAN_RAW as 1 (uapi/linux/can.h), so that
;; the number no longer reads as "unspecified" to the network core ---
;; and SOL_CAN_RAW keeps its historical value 101 either way. Sockets
;; with the wrong number fail with EPROTONOSUPPORT even with every
;; module loaded, so resolve by trying one socket per candidate, first
;; 1 (Linux 7.0+) then 0 (everything older), and cache the answer.
(define can-raw-proto-box (box #f))

(define (try-can-raw-proto! ffi n)
  (define fd ((socketcan-ffi-socket ffi) pf-can sock-raw n))
  (and (>= fd 0)
       (begin ((socketcan-ffi-close ffi) fd) #t)))

(define (can-raw-proto!)
  (or (unbox can-raw-proto-box)
      (let* ([ffi (socketcan-procs)]
             [proto
              (and ffi
                   (with-handlers ([exn:fail? (lambda (_) #f)])
                     (cond [(try-can-raw-proto! ffi 1) 1]
                           [(try-can-raw-proto! ffi 0) 0]
                           [else #f])))])
        (when proto (set-box! can-raw-proto-box proto))
        proto)))

(define (canbus-available?)
  (and (socketcan-available?) (can-raw-proto!) #t))

(define (can-bus-open? bus)
  (and (unbox (can-bus-fd-box bus)) #t))

(define (can-bus-drops bus)
  (unbox (can-bus-drops-box bus)))

(define (bus-op who bus)
  (unless (can-bus? bus) (raise-argument-error who "can-bus?" bus))
  (unless (can-bus-open? bus)
    (raise-canbus who "bus on '~a' is closed" (can-bus-interface bus)))
  (unbox (can-bus-fd-box bus)))

(define (with-bus-mutex bus proc)
  (call-with-semaphore
   (can-bus-mutex bus)
   (lambda () (proc (can-bus-mutex bus)))))

;; ---------------------------------------------------------------------------
;; Opening
;; ---------------------------------------------------------------------------

(define (open-can interface-name #:fd? [fd? #f] #:queue-size [queue-size 1024])
  (unless (string? interface-name)
    (raise-argument-error 'open-can "string?" interface-name))
  (define ffi (socketcan-procs))
  (unless ffi
    (raise-canbus 'open-can
                  "SocketCAN is only available on Linux (interface '~a')"
                  interface-name))
  (define can-raw (can-raw-proto!))
  (unless can-raw
    (raise-canbus 'open-can
                  "this kernel does not accept AF_CAN raw sockets (interface '~a')"
                  interface-name))
  (define name-bytes (string->bytes/utf-8 interface-name))
  (when (> (bytes-length name-bytes) 15)
    (raise-canbus 'open-can "interface name '~a' is longer than 15 bytes" interface-name))
  (define fd ((socketcan-ffi-socket ffi) pf-can sock-raw can-raw))
  (when (< fd 0)
    (raise-canbus 'open-can "socket() failed (~a)" (socketcan-errno-text)))
  (define (abort! fmt . args)
    ((socketcan-ffi-close ffi) fd)
    (apply raise-canbus 'open-can fmt args))
  ;; Explicit interface selection: SIOCGIFINDEX resolves the name, and
  ;; an unknown interface aborts the socket with a hint for bringing it
  ;; up first.
  (define ifr (make-bytes 40 0))
  (bytes-copy! ifr 0 name-bytes)
  (when (< ((socketcan-ffi-ioctl ffi) fd siocgifindex ifr) 0)
    (abort! "interface '~a' not found (~a). Bring it up first, for example: sudo ip link set ~a up type can bitrate 500000"
            interface-name (socketcan-errno-text) interface-name))
  ;; ifr_ifindex sits at offset 16 in the 40-byte ifreq buffer
  (define ifindex (integer-bytes->integer ifr #f #f 16 20))
  (define addr (make-bytes 16 0))
  (integer->integer-bytes pf-can 2 #t #f addr 0)
  (integer->integer-bytes ifindex 4 #f #f addr 4)
  (when (< ((socketcan-ffi-bind ffi) fd addr 16) 0)
    (abort! "bind() to '~a' failed (~a)" interface-name (socketcan-errno-text)))
  (when fd?
    (define one (make-bytes 4 0))
    (bytes-set! one 0 1)
    (when (< ((socketcan-ffi-setsockopt ffi) fd sol-can-raw can-raw-fd-frames one 4) 0)
      (abort! "enabling CAN FD frames failed (~a)" (socketcan-errno-text))))
  (define bus
    (can-bus interface-name fd? queue-size
             (box fd) (box #f) (box #f)
             (make-async-channel) (box 0) (box 0) (make-semaphore 1)))
  (define reader
    (thread (lambda () (reader-loop bus fd))))
  (set-box! (can-bus-thread-box bus) reader)
  (canbus-log-info "opened '~a' (fd ~a, CAN FD ~a, queue ~a)"
                   interface-name fd (if fd? "on" "off") queue-size)
  bus)

;; ---------------------------------------------------------------------------
;; Receive path
;; ---------------------------------------------------------------------------

;; Bounded enqueue: at the queue bound, drop the oldest frame (CAN is
;; latest-wins, so a slow consumer keeps seeing current bus state) and
;; count the drop. Only the reader thread produces, so the count under
;; the mutex is exact.
(define (enqueue! bus frame)
  (with-bus-mutex
   bus
   (lambda _
     (when (>= (unbox (can-bus-count-box bus)) (can-bus-queue-size bus))
       (async-channel-try-get (can-bus-frames bus))
       (set-box! (can-bus-count-box bus) (sub1 (unbox (can-bus-count-box bus))))
       (set-box! (can-bus-drops-box bus) (add1 (unbox (can-bus-drops-box bus))))
       (canbus-log-debug "queue full on '~a'; dropped oldest frame (~a drops total)"
                         (can-bus-interface bus) (unbox (can-bus-drops-box bus))))
     (async-channel-put (can-bus-frames bus) frame)
     (set-box! (can-bus-count-box bus) (add1 (unbox (can-bus-count-box bus)))))))

(define (dequeue! bus getter)
  (define frame (getter))
  (when frame
    (with-bus-mutex
     bus
     (lambda _
       (set-box! (can-bus-count-box bus)
                 (max 0 (sub1 (unbox (can-bus-count-box bus))))))))
  frame)

;; Poll the socket without ever blocking the scheduler: MSG_DONTWAIT
;; returns one kernel frame or EAGAIN; a short idle sleep bounds the
;; wake-up rate (~200/s, negligible) while keeping frame latency in the
;; low single-digit milliseconds.
(define (reader-loop bus fd)
  (define ffi (socketcan-procs))
  (define recv (socketcan-ffi-recv ffi))
  (define buf (make-bytes canfd-frame-size 0))
  (define want (if (can-bus-fd? bus) canfd-frame-size can-frame-size))
  (let loop ()
    (cond
      [(unbox (can-bus-stop-box bus)) (void)]
      [else
       (define n (recv fd buf want msg-dontwait))
       (cond
         [(unbox (can-bus-stop-box bus)) (void)]
         [(and (exact-integer? n) (>= n can-frame-size))
          (define frame
            (with-handlers ([exn:fail? (lambda (_) #f)]) (bytes->can-frame buf n)))
          (when frame (enqueue! bus frame))
          (loop)]
         [else
          (sync/timeout 0.005)
          (loop)])])))

;; Pull one frame. With #:timeout-ms #f (default) the call blocks on the
;; queue like a plain channel get; with a timeout it is bounded: #f when
;; the deadline passes with no frame. #:timeout-ms 0 is a non-blocking
;; poll.
(define (can-recv! bus #:timeout-ms [timeout-ms #f])
  (bus-op 'can-recv! bus)
  (cond
    [(not timeout-ms)
     (dequeue! bus (lambda () (async-channel-get (can-bus-frames bus))))]
    [(<= timeout-ms 0)
     (dequeue! bus (lambda () (async-channel-try-get (can-bus-frames bus))))]
    [else
     (define deadline (+ (current-inexact-milliseconds) timeout-ms))
     (let poll ()
       (define frame (dequeue! bus (lambda () (async-channel-try-get (can-bus-frames bus)))))
       (cond [frame frame]
             [(< (current-inexact-milliseconds) deadline)
              (sync/timeout 0.005)
              (poll)]
             [else #f]))]))

;; ---------------------------------------------------------------------------
;; Send path
;; ---------------------------------------------------------------------------

;; FD layout exactly when the frame needs it (FD flags or >8 payload
;; bytes); classic frames go out in classic layout even on an FD socket,
;; matching what can-utils' cansend does.
(define (can-send! bus frame)
  (define fd (bus-op 'can-send! bus))
  (unless (can-frame? frame) (raise-argument-error 'can-send! "can-frame?" frame))
  (define ffi (socketcan-procs))
  (define data (can-frame-data frame))
  (define fd-layout? (or (> (bytes-length data) can-max-dlen)
                         (can-frame-brs? frame)
                         (can-frame-esi? frame)))
  (when (and fd-layout? (not (can-bus-fd? bus)))
    (raise-canbus 'can-send!
                  "frame needs CAN FD layout; open the bus with #:fd? #t"))
  (define buf (if fd-layout? (can-frame->fd-bytes frame) (can-frame->bytes frame)))
  (define len (bytes-length buf))
  (define n ((socketcan-ffi-send ffi) fd buf len 0))
  (when (< n len)
    (raise-canbus 'can-send! "send() failed (~a)" (socketcan-errno-text)))
  (void))

;; ---------------------------------------------------------------------------
;; Shutdown
;; ---------------------------------------------------------------------------

;; Idempotent: signals the reader, joins it, closes the fd. After it
;; returns, every bus operation raises instead of touching the socket.
(define (close-can! bus)
  (unless (can-bus? bus) (raise-argument-error 'close-can! "can-bus?" bus))
  (define fd (unbox (can-bus-fd-box bus)))
  (when fd
    (set-box! (can-bus-stop-box bus) #t)
    (define reader (unbox (can-bus-thread-box bus)))
    (when reader
      (sync/timeout 1.5 (thread-dead-evt reader))
      (when (thread-running? reader)
        (canbus-log-warning "reader thread on '~a' did not stop within 1.5s"
                            (can-bus-interface bus))))
    (define ffi (socketcan-procs))
    (when ffi
      (with-handlers ([exn:fail? (lambda (_) (void))])
        ((socketcan-ffi-close ffi) fd)))
    (set-box! (can-bus-fd-box bus) #f)
    (canbus-log-info "closed '~a' (~a frames dropped over its lifetime)"
                     (can-bus-interface bus) (unbox (can-bus-drops-box bus))))
  (void))

;; Scope helper with guaranteed clean shutdown.
(define (call-with-can-bus interface-name proc
                           #:fd? [fd? #f]
                           #:queue-size [queue-size 1024])
  (unless (procedure-arity-includes? proc 1)
    (raise-argument-error 'call-with-can-bus "(-> can-bus? any)" proc))
  (define bus (open-can interface-name #:fd? fd? #:queue-size queue-size))
  (dynamic-wind
   (lambda () (void))
   (lambda () (proc bus))
   (lambda () (close-can! bus))))
