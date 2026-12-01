# socketcan

[English](README.md) · **中文**

计划中的 Linux SocketCAN Racket 库，为应用提供小型帧传输层，覆盖经典 CAN
和 CAN FD。此仓库先记录范围，可运行的包待开发。

## 范围

首版覆盖显式选择接口、帧收发、接收超时和资源释放。首批接入目标是 [S2S] 和
[Flashpilot]。S2S 的 CAN 桥接已留出传输接口，Flashpilot 已有 Linux
SocketCAN 适配。

DBC 解码、ISO-TP、诊断操作、车辆业务流程和厂商驱动继续由各自项目负责。
首版平台为 Linux，虚拟 CAN 测试与实物适配器验证分别记录。

## 许可证

[MIT](LICENSE)

[S2S]: https://github.com/turlamai/s2s/blob/main/binding/can.rkt
[Flashpilot]: https://github.com/turlamai/flashpilot/blob/main/racket/flashpilot/diagnostics/transport/socketcan.rkt
