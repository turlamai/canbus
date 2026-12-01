#lang info

(define name "canbus")

(define collection "canbus")

(define version "0.1")

;; The shipped collection depends on base alone: the wire-frame codec is
;; pure Racket and the FFI transport loads lazily, so the package imports
;; on every platform (the transport raises on non-Linux systems).
;; rackunit-lib stays a runtime dep because test/ ships inside this
;; package and raco setup --check-pkg-deps classifies its requires as
;; run-mode (someip/dds precedent).
(define deps '("base" "rackunit-lib"))

(define build-deps '("base" "scribble-lib" "racket-doc" "rackunit-doc" "rackunit-lib"))

(define scribblings '(("scribblings/canbus.scrbl" ())))

(define pkg-desc
  "Linux SocketCAN frame-level transport: kernel can_frame/canfd_frame wire codec, explicit interface selection, CAN FD sockets, bounded receive with timeout, and clean shutdown. Pure-Racket codec, FFI transport on Linux.")

(define pkg-authors '("turlamai"))

(define license 'MIT)

;; `test/` runs under raco test; keep it out of setup compilation.
(define test-omit-paths '("test"))
