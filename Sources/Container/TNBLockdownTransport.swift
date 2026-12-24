//
//  TNBLockdownTransport.swift
//  TreeNB
//
//  TREENB_LDPROBE_TRANSPORT —— ldprobe 双栈本地转发桥
//
//  参考 zhosix/ldprobe (AGPL-3.0-only), poc/LDProbe/ProbeApp.swift
//  Copyright (c) 2026 zhosix. 本文件按其原理独立实现并保留署名与协议。
//
//  为什么需要桥：上游 IdeviceGateway 的 socket 在 Rust FFI 侧创建，Swift 层
//  无法给它设 IPV6_BOUND_IF=lo0。本桥在 127.0.0.1:62079 监听，上游照常以
//  经典 lockdown 协议连这个本地端口；桥内部用 ldprobe 双栈绕法
//  （AF_INET6 + IPV6_V6ONLY=0 + IPV6_BOUND_IF=lo0 + IPv4-mapped IPv6）
//  连本机 lockdownd:62078，双向转发字节。代理 VPN 全程不用关。
//
//  安全：仅当 ldprobe QueryType 自检通过才启用桥；失败则完全不动配置，
//  保持原回环通道可用。启动在异步线程，绝不在 UIDocumentPicker 回调链执行。
//

import Foundation
import Darwin

enum TNBLockdownTransport {

    static let bridgePort: UInt16 = 62079
    private static let lockdowndPort: UInt16 = 62078
    private static let lock = NSLock()
    private static var started = false
    private static var enabled = false

    /// 签名/安装/续签前调用。自检通过 → 启动本地桥并切换上游网关；否则保持原样。
    @discardableResult
    static func ensureStarted() async -> Bool {
        lock.lock()
        if enabled { lock.unlock(); return true }
        if started { lock.unlock(); return false }
        started = true
        lock.unlock()

        // 自检必须在后台线程跑，块内不做任何主线程同步等待
        let ok = await Task.detached(priority: .utility) {
            TNBDirectLockdownProbe.probe(port: lockdowndPort) != nil
        }.value
        guard ok else {
            NSLog("[TreeNB][LdprobeTransport] QueryType 自检未通过，保持原回环配置")
            return false
        }

        DispatchQueue.global(qos: .utility).async { acceptLoop() }
        // 上游网关端口改为桥端口（MinimuxerConstants.lockdowndPort 由 D8 注入改为 var）
        MinimuxerConstants.lockdowndPort = bridgePort
        await MainActor.run {
            ConnectionConfig.shared.useLocalVPN = false
            ConnectionConfig.shared.remoteServerIp = "127.0.0.1"
        }
        lock.lock(); enabled = true; lock.unlock()
        NSLog("[TreeNB][LdprobeTransport] 桥已启用 127.0.0.1:\(bridgePort) -> ldprobe 62078")
        return true
    }

    // MARK: - 本地监听与转发

    private static func acceptLoop() {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { NSLog("[TreeNB][LdprobeTransport] listen socket failed"); return }
        defer { Darwin.close(fd) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = bridgePort.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindErr = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindErr == 0, Darwin.listen(fd, 16) == 0 else {
            NSLog("[TreeNB][LdprobeTransport] bind/listen 127.0.0.1:\(bridgePort) failed errno=\(errno)")
            return
        }
        NSLog("[TreeNB][LdprobeTransport] listening 127.0.0.1:\(bridgePort)")

        while true {
            var peer = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &peer) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(fd, $0, &len)
                }
            }
            if clientFD >= 0 {
                DispatchQueue.global(qos: .utility).async { handle(clientFD) }
            }
        }
    }

    private static func handle(_ clientFD: Int32) {
        defer { Darwin.close(clientFD) }
        guard let candidate = TNBDirectLockdownProbe.rankedIPv4Candidates().first else {
            NSLog("[TreeNB][LdprobeTransport] no IPv4 candidate")
            return
        }
        guard let remoteFD = openLDProbe(sourceIP: candidate.ip, port: lockdowndPort) else {
            NSLog("[TreeNB][LdprobeTransport] ldprobe connect failed for \(candidate.ip)")
            return
        }
        defer { Darwin.close(remoteFD) }
        NSLog("[TreeNB][LdprobeTransport] bridge connected via \(candidate.interface) \(candidate.ip)")

        let group = DispatchGroup()
        DispatchQueue.global(qos: .utility).async { group.enter(); pump(clientFD, remoteFD); group.leave() }
        DispatchQueue.global(qos: .utility).async { group.enter(); pump(remoteFD, clientFD); group.leave() }
        group.wait()
    }

    /// AF_INET6 双栈 + IPV6_BOUND_IF=lo0 + IPv4-mapped IPv6，返回已连接 fd。
    private static func openLDProbe(sourceIP: String, port: UInt16) -> Int32? {
        let fd = Darwin.socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var v6only: Int32 = 0
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &v6only, socklen_t(MemoryLayout<Int32>.size))
        let loIndex = "lo0".withCString { if_nametoindex($0) }
        guard loIndex != 0 else { Darwin.close(fd); return nil }
        var idx = loIndex
        guard setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &idx,
                         socklen_t(MemoryLayout<UInt32>.size)) == 0 else { Darwin.close(fd); return nil }

        var source = sockaddr_in6()
        source.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        source.sin6_family = sa_family_t(AF_INET6)
        let mapped = "::ffff:\(sourceIP)"
        guard mapped.withCString({ inet_pton(AF_INET6, $0, &source.sin6_addr) }) == 1 else { Darwin.close(fd); return nil }
        let bindErr = withUnsafePointer(to: &source) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        guard bindErr == 0 else { Darwin.close(fd); return nil }

        var flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

        var dest = sockaddr_in6()
        dest.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        dest.sin6_family = sa_family_t(AF_INET6)
        dest.sin6_port = port.bigEndian
        guard "::ffff:0.0.0.0".withCString({ inet_pton(AF_INET6, $0, &dest.sin6_addr) }) == 1 else { Darwin.close(fd); return nil }
        let cr = withUnsafePointer(to: &dest) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        if cr != 0 {
            let e = errno
            guard e == EINPROGRESS || e == EWOULDBLOCK else { Darwin.close(fd); return nil }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard Darwin.poll(&pfd, 1, 600) > 0 else { Darwin.close(fd); return nil }
            var soErr: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len) == 0, soErr == 0 else { Darwin.close(fd); return nil }
        }
        return fd
    }

    private static func pump(_ from: Int32, _ to: Int32) {
        var buf = [UInt8](repeating: 0, count: 8192)
        while true {
            var pfd = pollfd(fd: from, events: Int16(POLLIN), revents: 0)
            let ready = withUnsafeMutablePointer(to: &pfd) { Darwin.poll($0, 1, 30000) }
            if ready == 0 { continue }
            if ready < 0 { break }
            let n = buf.withUnsafeMutableBytes { Darwin.recv(from, $0.baseAddress!, $0.count, 0) }
            if n <= 0 { break }
            var sent = 0
            while sent < n {
                let w = buf.withUnsafeBytes { Darwin.send(to, $0.baseAddress!.advanced(by: sent), n - sent, 0) }
                if w <= 0 { return }
                sent += w
            }
        }
    }
}
