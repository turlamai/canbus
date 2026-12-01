# socketcan

**English** · [中文](README.zh-CN.md)

A planned Racket library for Linux SocketCAN. It will provide a small
frame-level transport for applications using classic CAN and CAN FD.
This repository records the scope. A runnable package is pending.

## Scope

The first implementation covers explicit interface selection, frame I/O,
bounded receive and clean shutdown. The first consumers are [S2S], whose CAN
binding currently exposes transport hooks, and [Flashpilot], which already
has a Linux SocketCAN adapter.

DBC decoding, ISO-TP, diagnostic operations, vehicle workflows and vendor
drivers belong in their existing projects. The initial platform is Linux.
The verification plan distinguishes virtual CAN tests from physical adapter
qualification.

## License

[MIT](LICENSE)

[S2S]: https://github.com/turlamai/s2s/blob/main/binding/can.rkt
[Flashpilot]: https://github.com/turlamai/flashpilot/blob/main/racket/flashpilot/diagnostics/transport/socketcan.rkt
