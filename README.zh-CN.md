# canbus(Racket 的 SocketCAN)

[English](README.md) · **中文**

Linux [SocketCAN] 的 Racket 库:一个绑定到显式指定接口的原始 CAN
socket,经典 CAN 与 CAN FD 帧按内核自身的线上格式收发,有界接收,
干净关闭。Racket 包目录上的包名是 **`canbus`**(`socketcan` 这个名字
2015 年已被一个废弃多年的第三方包注册,其构建常年失败)。

```racket
(require canbus)

(define tx (open-can "vcan0" #:fd? #t))
(can-send! tx (make-can-frame #x123 #"ping??"))
(can-send! tx (make-can-frame #x1F00315 (make-bytes 64 #xCD)
                             #:extended? #t #:brs? #t))
(can-recv! tx #:timeout-ms 500)   ; 有界:静默总线上返回 #f
(close-can! tx)                   ; 幂等,停掉读取线程
```

## 安装

```bash
raco pkg install canbus
```

## 范围

帧边界即契约:显式接口选择、经典 CAN 与 CAN FD 的帧收发
(EFF/RTR/ERR 标志、BRS/ESI)、按容量有界的接收队列(溢出丢弃最旧
帧——CAN 是最新者胜)加按调用超时、幂等的干净关闭。帧编解码是纯
Racket,随处可测;传输层仅限 Linux,含虚拟 `vcan` 接口。

内核接口配置、DBC 解码、ISO-TP、诊断操作、整车流程和厂商驱动属于
各自现有项目。第一批消费者是 [S2S](其 CAN 绑定暴露传输钩子)和
[Flashpilot](其诊断栈工作在帧层之上)。

验证计划区分自动化虚拟 CAN 测试(CI 在 Linux 上创建 `vcan0`;
macOS 与 Windows 跑编解码套件)与物理适配器验证,后者在
[实现 issue] 中单独跟踪。

## 许可

[MIT](LICENSE)

[SocketCAN]: https://docs.kernel.org/networking/can.html
[S2S]: https://github.com/turlamai/s2s/blob/main/binding/can.rkt
[Flashpilot]: https://github.com/turlamai/flashpilot/blob/main/racket/flashpilot/diagnostics/transport/socketcan.rkt
[实现 issue]: https://github.com/turlamai/socketcan/issues/1
