#lang scribble/doc
@(require scribble/manual
          scribble/core
          (for-label racket/base
                     racket/contract
                     (file "../main.rkt")))

@title[#:tag "top"]{canbus: Linux SocketCAN frames for Racket}

@author{turlamai}

@defmodule[canbus]

This package is a frame-level transport for the Linux kernel's
@deftech{SocketCAN} interface: it opens a raw CAN socket on one
explicitly named interface, exchanges classic CAN and @deftech{CAN FD}
frames in the kernel's own wire layouts (@tt{struct can_frame} and
@tt{struct canfd_frame}), bounds receiving both in time and in queue
size, and shuts down cleanly.

The wire-frame codec is pure Racket and runs everywhere; the transport
uses the C library and works on Linux only (virtual @tt{vcan}
interfaces included). DBC decoding, ISO-TP, diagnostics and vehicle
workflows stay in their own family packages (@tt{dbc}, Flashpilot,
S2S).

@section[#:tag "layering"]{Layering}

@itemlist[
 @item{@tt{(canbus frame)} --- the frame model and the kernel wire
   codec: classic and FD layouts, EFF/RTR/ERR flag composition,
   identifier masks, validating construction.}
 @item{@tt{(canbus interfaces)} --- discovery of the system's CAN
   interfaces via @tt{/sys/class/net}.}
 @item{@tt{(canbus bus)} --- the transport: explicit interface
   selection, frame I/O, bounded receive, clean shutdown.}
 @item{@tt{(canbus logging)} --- the package logger, routed through
   Racket's standard logger facilities.}]

@section[#:tag "quickstart"]{Quick start}

Bring up a virtual bus (Linux):

@verbatim|{
  sudo modprobe vcan
  sudo ip link add dev vcan0 type vcan
  sudo ip link set up vcan0
}|

Send and receive frames with two sockets (a raw socket does not
receive its own frames by default):

@racketblock[
(require canbus)
(define tx (open-can "vcan0"))
(define rx (open-can "vcan0" #:fd? #t))

(can-send! tx (make-can-frame #x123 #"ping??"))
(can-recv! rx #:timeout-ms 500)
;; => (can-frame 291 #"ping??" #f #f #f #f #f)

(can-send! rx (make-can-frame #x1F00315 (make-bytes 64 #xCD)
                             #:extended? #t #:brs? #t))
(can-send! tx (make-can-frame #x100 #"" #:remote? #t))

(can-recv! rx #:timeout-ms 500)
;; => (can-frame 32556053 (bytes #xCD ...) #t #f #f #t #f)

(close-can! tx)
(close-can! rx)
]

@racket[call-with-can-bus] scopes the socket with guaranteed shutdown:

@racketblock[
(call-with-can-bus "vcan0"
  (lambda (bus)
    (can-send! bus (make-can-frame #x321 #"scoped"))
    (can-recv! bus #:timeout-ms 250)))
]

@section[#:tag "frames"]{Frames}

@defstruct*[can-frame ((id exact-nonnegative-integer?)
                       (data bytes?)
                       (extended? boolean?)
                       (remote? boolean?)
                       (error? boolean?)
                       (brs? boolean?)
                       (esi? boolean?))]{
One CAN or CAN FD frame. @racket[id] is the 11-bit (standard) or
29-bit (extended) identifier, @racket[data] the payload (at most 8
bytes classic, 64 FD), @racket[extended?] selects the identifier
format, and @racket[remote?] (RTR), @racket[error?] (CAN_ERR),
@racket[brs?] (bitrate switch) and @racket[esi?] (error state
indicator) map to the kernel flags of the same names. A frame needs
the FD wire layout when it sets @racket[brs?]/@racket[esi?] or carries
more than 8 payload bytes (@racket[can-frame-classic?]).
}

@defproc[(make-can-frame [id exact-nonnegative-integer?] [data bytes?]
                         [#:extended? extended? boolean? #f]
                         [#:remote? remote? boolean? #f]
                         [#:error? error? boolean? #f]
                         [#:brs? brs? boolean? #f]
                         [#:esi? esi? boolean? #f]) can-frame?]{
Validating constructor: the identifier must fit the selected format,
the payload the selected layout, and remote requests carry neither
data nor FD flags.
}

@defproc[(can-frame->bytes [f can-frame?]) bytes?]{
Encodes one @tt{struct can_frame} (16 bytes, little-endian). Raises
for frames that need the FD layout.
}

@defproc[(can-frame->fd-bytes [f can-frame?]) bytes?]{
Encodes one @tt{struct canfd_frame} (72 bytes); the FD flags byte
carries BRS and ESI. Raises for remote requests (CAN FD has none).
}

@defproc[(bytes->can-frame [buf bytes?] [n exact-nonnegative-integer? (bytes-length buf)])
         can-frame?]{
Decodes one kernel frame: a 16-byte buffer as @tt{can_frame}, a
72-byte one as @tt{canfd_frame}. Remote requests decode with empty
data (the requested-length DLC has no representation in the model);
illegal lengths raise.
}

@defproc[(can-frame-classic? [f can-frame?]) boolean?]{
Whether the frame fits the classic wire layout.
}

@section[#:tag "interfaces"]{Interfaces}

@defproc[(can-interfaces) (listof string?)]{
Names of the system's CAN interfaces (physical and @tt{vcan}), read
from @tt{/sys/class/net} by interface type. Empty off Linux. A
discovery helper only: opening an interface does not require it to be
listed here.
}

@section[#:tag "transport"]{Transport}

@defproc[(canbus-available?) boolean?]{
Whether the transport can run here, checked for real: the system must
be Linux with the needed libc symbols, and one throwaway
@tt{socket(AF_CAN, SOCK_RAW, CAN_RAW)} must succeed (some hosted
virtualization kernels refuse AF_CAN even with the kernel modules
loaded). The result is cached after the first call.
}

@defproc[(open-can [interface-name string?]
                   [#:fd? fd? boolean? #f]
                   [#:queue-size queue-size exact-positive-integer? 1024])
         can-bus?]{
Opens one raw CAN socket bound to @racket[interface-name], selected
explicitly by name; an unknown interface raises with a hint for
bringing it up. @racket[#:fd? #t] enables CAN FD frames on the socket.
A dedicated reader thread fills the receive queue, which holds at most
@racket[queue-size] frames --- overflow drops the oldest frame, because
CAN is latest-wins --- and counts the drops
(@racket[can-bus-drops]).

Errors raise @racket[exn:fail:canbus].
}

@defproc[(can-send! [bus can-bus?] [frame can-frame?]) void?]{
Sends one frame. FD layout is used exactly when the frame needs it
(FD flags or more than 8 payload bytes); sending such a frame on a
classic socket raises.
}

@defproc[(can-recv! [bus can-bus?]
                    [#:timeout-ms timeout-ms (or/c #f exact-nonnegative-integer?) #f])
         (or/c can-frame? #f)]{
Pulls one frame from the receive queue. With @racket[#:timeout-ms
#f] (the default) the call blocks until a frame arrives; with a
timeout it is bounded and returns @racket[#f] when the deadline passes
(@racket[#:timeout-ms 0] is a non-blocking poll). Bounded receiving
means no caller ever waits forever on a silent bus.
}

@defproc[(close-can! [bus can-bus?]) void?]{
Stops the reader thread, closes the socket, and makes every later
operation on the bus raise. Idempotent.
}

@defproc[(call-with-can-bus [interface-name string?]
                            [proc (-> can-bus? any)]
                            [#:fd? fd? boolean? #f]
                            [#:queue-size queue-size exact-positive-integer? 1024])
         any]{
Opens a bus, calls @racket[proc] with it, and closes it --- including
when @racket[proc] escapes with an exception.
}

@defproc[(can-bus-open? [bus can-bus?]) boolean?]{
Whether the bus's socket is open.
}

@defproc[(can-bus-drops [bus can-bus?]) exact-nonnegative-integer?]{
How many receive frames the queue dropped over the bus's lifetime ---
the observable cost of a slow consumer.
}

@section[#:tag "notes"]{Notes}

@itemlist[
 @item{Catalog name: the package is @tt{canbus} because the name
   @tt{socketcan} was registered in 2015 by an abandoned third-party
   package whose builds have failed for years. This repository
   (@tt{turlamai/socketcan}) is the only maintained implementation.}
 @item{The reader thread polls the socket with @tt{MSG_DONTWAIT} and
   sleeps ~5ms when idle: blocking foreign calls would stall every
   Racket thread, so the transport never blocks inside @tt{recv()}.}
 @item{Physical adapter qualification (bit-timing, error handling on
   real silicon) is tracked in the repository's implementation issue,
   separate from the automated virtual-CAN suite.}]
