# canbus (SocketCAN for Racket)

**English** · [中文](README.zh-CN.md)

A Racket library for Linux [SocketCAN]: one raw CAN socket bound to one
explicitly named interface, classic CAN and CAN FD frame I/O in the
kernel's own wire layouts, bounded receive, and clean shutdown. The
package name on the Racket catalog is **`canbus`** (the `socketcan`
name was registered in 2015 by an abandoned third-party package whose
builds have failed for years).

```racket
(require canbus)

(define tx (open-can "vcan0" #:fd? #t))
(can-send! tx (make-can-frame #x123 #"ping??"))
(can-send! tx (make-can-frame #x1F00315 (make-bytes 64 #xCD)
                             #:extended? #t #:brs? #t))
(can-recv! tx #:timeout-ms 500)   ; bounded: #f on a silent bus
(close-can! tx)                   ; idempotent, stops the reader thread
```

## Install

```bash
raco pkg install canbus
```

## Scope

The frame boundary is the contract: explicit interface selection, frame
I/O for classic CAN and CAN FD (EFF/RTR/ERR flags, BRS/ESI), a receive
queue bounded by size (overflow drops the oldest frame --- CAN is
latest-wins) and by per-call timeout, and clean, idempotent shutdown.
The wire codec is pure Racket and tests everywhere; the transport is
Linux-only, virtual `vcan` interfaces included.

Kernel interface configuration, DBC decoding, ISO-TP, diagnostic
operations, vehicle workflows and vendor drivers belong in their
existing projects. The first consumers are [S2S], whose CAN binding
exposes transport hooks, and [Flashpilot], whose diagnostics stack
works above the frame layer.

The verification plan distinguishes automated virtual-CAN tests (CI
creates `vcan0` on Linux; macOS and Windows run the codec suite) from
physical adapter qualification, which is tracked separately in the
[implementation issue].

## License

[MIT](LICENSE)

[SocketCAN]: https://docs.kernel.org/networking/can.html
[S2S]: https://github.com/turlamai/s2s/blob/main/binding/can.rkt
[Flashpilot]: https://github.com/turlamai/flashpilot/blob/main/racket/flashpilot/diagnostics/transport/socketcan.rkt
[implementation issue]: https://github.com/turlamai/socketcan/issues/1
