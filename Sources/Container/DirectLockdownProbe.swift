//
//  DirectLockdownProbe.swift
//  TreeNB
//
//  TREENB_LDPROBE_TRANSPORT —— 免回环 VPN 直连自检（ldprobe 绕法）
//
//  参考实现：zhosix/ldprobe (AGPL-3.0-only), poc/LDProbe/ProbeApp.swift
//  Copyright (c) 2026 zhosix. 本文件按其原理独立实现并保留署名与协议。
//  原理：AF_INET6 双栈 socket + IPV6_BOUND_IF=lo0 绕过沙箱对 62078 的本地端口限制，
//       目的与源地址用 IPv4-mapped IPv6（::ffff:<本机 IPv4>）通过 lockdownd 的
//       iOS 26.4+ peer/source 检查；发送 QueryType 收到 com.apple.mobile.lockdown 即通。
//
//  边界：
//  · 仅自检 + 写 ConnectionConfig；上游网关传输层替换另立一步。
//  · QueryType 无需配对，特权服务仍需有效 Classic pairing record。
//  · Wi-Fi (en0) 与开启个人热点后的 bridge100 可用；纯蜂窝 pdp_ip0 与飞行模式不可用。
//  · 全部 socket 操作在后台线程执行，绝不在 UIDocumentPicker 回调链上同步阻塞。
//

import Foundation
import Darwin

enum TNBDirectLockdownProbe {

    struct ProbeResult {
        let ip: String
        let interface: String
        let candidateCount: Int
        let elapsedMs: Int
        /// true = 目的 ::ffff:<ip> 且不绑源；false = 目的 ::ffff:0.0.0.0 + 绑源 ::ffff:<ip>
        let directDestination: Bool
    }

    /// 导入/启动配对文件后调用。仅经典 lockdown 配对文件启用，后台异步探测并写配置。
    @discardableResult
    static func autoConfigureIfNeeded(pairingFile: String?) -> ProbeResult? {
        // TREENB_DIRECT_LOCKDOWN_PROBE_DISABLED: 真机导入经典配对文件两次 SIGTRAP，
        // 而 2305 关探针版不闪退，已坐实探针为因。保留 ldprobe 源码供传输层立项，
        // 入口先关闭；后续按 MD 文档换传输层时再启用。
        #if false
        guard let pairingFile, isClassicLockdownPairingFile(pairingFile) else {
            return nil
        }
        // 后台执行，避免阻塞 UIDocumentPicker dismiss 回调链
        Task.detached(priority: .utility) {
            let started = Date()
            guard let hit = probe() else {
                NSLog("[TreeNB][DirectLockdown] 未找到可达本机 IPv4 候选，保持回环兜底配置")
                return
            }
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            let config = ConnectionConfig.shared
            await MainActor.run {
                config.useLocalVPN = false
                config.remoteServerIp = hit.ip
            }
            NSLog("[TreeNB][DirectLockdown] QueryType 直连自检通过: \(hit.ip)@\(hit.interface):62078 (候选 \(hit.candidateCount), \(elapsed)ms)")
        }
        #endif
        return nil
    }

    /// 枚举候选并按 ldprobe 绕法逐个试 QueryType，返回第一个通过的真实 IPv4 接口地址。
    static func probe(port: UInt16 = 62078) -> ProbeResult? {
        let started = Date()
        let candidates = rankedIPv4Candidates()
        if candidates.isEmpty {
            NSLog("[TreeNB][DirectLockdown] 无可用非 P2P IPv4 接口，请连 Wi-Fi 或开启个人热点")
            return nil
        }
        let frame = queryTypeFrame()
        for candidate in candidates {
            // 两组参数取自 ldprobe PoC：目的直指本机 IP，或目的 0.0.0.0 + 绑定本地源。
            // 记录真正通过的那组，供本地转发桥原样复用（避免自检走 A 模式、转发走 B 模式失败）。
            if ldProbe(destination: "::ffff:\(candidate.ip)", sourceBind: nil,
                       port: port, frame: frame, timeoutMs: 600) {
                let elapsed = Int(Date().timeIntervalSince(started) * 1000)
                return ProbeResult(ip: candidate.ip, interface: candidate.interface,
                                   candidateCount: candidates.count, elapsedMs: elapsed,
                                   directDestination: true)
            }
            if ldProbe(destination: "::ffff:0.0.0.0", sourceBind: candidate.ip,
                       port: port, frame: frame, timeoutMs: 600) {
                let elapsed = Int(Date().timeIntervalSince(started) * 1000)
                return ProbeResult(ip: candidate.ip, interface: candidate.interface,
                                   candidateCount: candidates.count, elapsedMs: elapsed,
                                   directDestination: false)
            }
        }
        NSLog("[TreeNB][DirectLockdown] \(candidates.count) 个候选 QueryType 均未通过，请检查配对文件与系统版本(iOS 26.4+)")
        return nil
    }

    struct Candidate: Sendable {
        let ip: String
        let interface: String
    }

    /// getifaddrs 枚举非 loopback、非 link-local、非 P2P、非 utun 的 IPv4 地址。
    /// en0（Wi-Fi）/ bridge100（个人热点）优先，pdp_ip*（蜂窝点对点）排除。
    static func rankedIPv4Candidates() -> [Candidate] {
        var ifaceHead: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaceHead) == 0, let head = ifaceHead else { return [] }
        defer { freeifaddrs(head) }

        struct Entry { let ip: String; let interface: String; let rank: Int }
        var entries: [Entry] = []
        var seen = Set<String>()

        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        // 必须在循环顶部推进 cursor：若在 defer 中推进，尾节点 ifa_next == nil
        // 且非 AF_INET 时，编译器生成的 continue 会对 nil cursor 强制解包触发 SIGTRAP。
        while let node = cursor {
            cursor = node.pointee.ifa_next
            let addr = node.pointee.ifa_addr
            guard let addr, addr.pointee.sa_family == AF_INET else { continue }
            let name = String(cString: node.pointee.ifa_name)
            let lower = name.lowercased()
            // 排除 loopback / utun / pdp_ip*（点对点不回环）
            if lower.hasPrefix("lo") || lower.hasPrefix("utun") || lower.hasPrefix("pdp_ip") { continue }
            let flags = node.pointee.ifa_flags
            if (flags & UInt32(IFF_POINTOPOINT)) != 0 { continue }

            // addr 是 UnsafeMutablePointer<sockaddr>，必须解引用 pointee 再取地址，
            // 否则 withUnsafePointer(to: addr) 拿到的是指针变量本身（8 字节），会越界读。
            let sin = withUnsafePointer(to: addr.pointee) { ptr -> sockaddr_in in
                ptr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            }
            var host = sin.sin_addr
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &host, &buf, socklen_t(buf.count)) != nil else { continue }
            let ip = String(cString: buf)
            if ip.hasPrefix("127.") || ip.hasPrefix("169.254.") || ip == "0.0.0.0" { continue }
            guard seen.insert(ip).inserted else { continue }

            let rank: Int
            if lower == "en0" { rank = 0 }
            else if lower.hasPrefix("bridge") { rank = 1 }   // 个人热点 bridge100
            else if lower.hasPrefix("en") { rank = 2 }
            else { rank = 3 }
            entries.append(Entry(ip: ip, interface: name, rank: rank))
        }

        return entries.sorted { $0.rank < $1.rank }
            .map { Candidate(ip: $0.ip, interface: $0.interface) }
    }

    // MARK: - ldprobe 双栈传输

    /// 4 字节大端长度 + QueryType XML plist（ldprobe PoC 同款）
    private static func queryTypeFrame() -> Data {
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
            + "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" "
            + "\"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">"
            + "<plist version=\"1.0\"><dict><key>Request</key><string>QueryType</string></dict></plist>"
        let body = Data(xml.utf8)
        var length = UInt32(body.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(body)
        return frame
    }

    /// AF_INET6 双栈 + IPV6_BOUND_IF=lo0 + IPv4-mapped IPv6 连接并校验 QueryType 响应。
    private static func ldProbe(destination: String, sourceBind: String?,
                                port: UInt16, frame: Data, timeoutMs: Int32) -> Bool {
        let fd = Darwin.socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var v6only: Int32 = 0
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &v6only, socklen_t(MemoryLayout<Int32>.size))

        let loIndex = "lo0".withCString { if_nametoindex($0) }
        guard loIndex != 0 else { return false }
        var idx = loIndex
        guard setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &idx,
                         socklen_t(MemoryLayout<UInt32>.size)) == 0 else { return false }

        if let sourceBind {
            var source = sockaddr_in6()
            source.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            source.sin6_family = sa_family_t(AF_INET6)
            let mapped = "::ffff:\(sourceBind)"
            guard mapped.withCString({ inet_pton(AF_INET6, $0, &source.sin6_addr) }) == 1 else { return false }
            let rc = withUnsafePointer(to: &source) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
            guard rc == 0 else { return false }
        }

        var flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

        var addr = sockaddr_in6()
        addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = port.bigEndian
        guard destination.withCString({ inet_pton(AF_INET6, $0, &addr.sin6_addr) }) == 1 else { return false }
        let connectResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        if connectResult != 0 {
            let err = errno
            guard err == EINPROGRESS || err == EWOULDBLOCK else { return false }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard Darwin.poll(&pfd, 1, timeoutMs) > 0 else { return false }
            var soError: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0, soError == 0 else { return false }
        }

        // 发送 QueryType 帧（非阻塞 socket 用 poll 等可写）
        var writePfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard Darwin.poll(&writePfd, 1, timeoutMs) > 0 else { return false }
        let sent = frame.withUnsafeBytes { buf -> Int in
            guard let base = buf.baseAddress else { return -1 }
            return Darwin.send(fd, base, buf.count, 0)
        }
        guard sent == frame.count else { return false }

        var response = Data()
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutMs) / 1000.0)
        while Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let remain = max(0, Int32(deadline.timeIntervalSinceNow * 1000))
            guard Darwin.poll(&pfd, 1, remain) > 0 else { break }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            response.append(chunk, count: n)
            if response.count >= 4 {
                // 逐字节拼 4 字节大端长度：Data 切片不保证 4 字节对齐，
                // UnsafeRawBufferPointer.load(as: UInt32.self) 会触发 Swift 对齐断言(SIGTRAP)。
                let b = Array(response.prefix(4))
                let expected = (Int(b[0]) << 24) | (Int(b[1]) << 16) | (Int(b[2]) << 8) | Int(b[3])
                if expected > 0 && response.count >= 4 + expected { break }
            }
        }
        return String(data: response, encoding: .utf8)?.contains("com.apple.mobile.lockdown") == true
    }

    /// 经典 lockdown 配对文件识别：含 UDID / HostPrivateKey / WiFiMACAddress 等字段。
    private static func isClassicLockdownPairingFile(_ content: String) -> Bool {
        guard let data = content.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return false
        }
        let required = ["UDID", "HostPrivateKey", "HostCertificate", "WiFiMACAddress", "SystemBUID"]
        return required.allSatisfy { plist[$0] != nil }
    }
}
