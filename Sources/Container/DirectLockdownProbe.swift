//
//  DirectLockdownProbe.swift
//  TreeNB
//
//  TREENB_DIRECT_LOCKDOWN_P0 —— 免 VPN 经典 lockdown 直连探测
//
//  参照 SideKite 2.3.0 的 DirectLockdownProbe / RankedIPv4Candidate 机制。
//  上游 minimuxer 已经具备完整经典 lockdown 链路：
//    ConnectionConfig(.remoteServer) → DeviceConnectionManager.tcpProbe →
//    NetworkObserverService.endpoint.update → IdeviceGateway(deviceEndpointIp:62078)
//  唯一缺口是「remoteServerIp 填什么」（上游默认 10.7.0.1，需要回环 VPN）。
//  本探测器枚举本机真实 IPv4 接口、逐个探测 lockdownd:62078，命中即作为直连端点，
//  复用上游全部加密/握手/心跳，不引入私有 API，不碰 entitlements。
//
//  安全边界：仅在配对文件为经典 lockdown 格式时启用；
//  RPPairing 配对文件保持原回环配置不变。
//

import Foundation
import Darwin

enum TNBDirectLockdownProbe {

    struct ProbeResult {
        let ip: String
        let candidateCount: Int
        let elapsedMs: Int
    }

    /// 导入/启动配对文件后调用。仅当配对文件是经典 lockdown 格式时自动配置直连端点。
    /// 未命中任何候选时保持上游默认（10.7.0.1 回环兜底），不影响既有链路。
    @discardableResult
    static func autoConfigureIfNeeded(pairingFile: String?) -> ProbeResult? {
        // TREENB_DIRECT_LOCKDOWN_PROBE_DISABLED: 真机导入经典配对文件时两次
        // EXC_BREAKPOINT/SIGTRAP，无法符号化定位。先关探针入口做二分对照，
        // 源码全部保留，恢复时把 #if false 改回 #if true 即可。
        #if false
        guard let pairingFile, isClassicLockdownPairingFile(pairingFile) else {
            return nil
        }
        let started = Date()
        guard let hit = probe() else {
            NSLog("[TreeNB][DirectLockdown] 未找到可达本机 IPv4 候选，保持回环兜底配置")
            return nil
        }
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let config = ConnectionConfig.shared
        // 异步回主线程写配置，绝不在 UIDocumentPicker 回调链上做 main.sync 阻塞等待。
        Task { @MainActor in
            config.useLocalVPN = false
            config.remoteServerIp = hit.ip
        }
        NSLog("[TreeNB][DirectLockdown] 直连端点已配置: \(hit.ip):62078 (候选 \(hit.candidateCount), \(elapsed)ms)")
        return ProbeResult(ip: hit.ip, candidateCount: hit.candidateCount, elapsedMs: elapsed)
        #endif
        return nil
    }

    /// 枚举本机真实 IPv4 候选并按优先级排序，逐个探测 lockdownd:62078。
    @discardableResult
    static func probe(port: UInt16 = 62078, timeoutMs: Int = 250) -> ProbeResult? {
        let started = Date()
        let candidates = rankedIPv4Candidates()
        for candidate in candidates {
            if tcpReachable(localIP: candidate.ip, interface: candidate.interface,
                            port: port, timeoutMs: timeoutMs) {
                let elapsed = Int(Date().timeIntervalSince(started) * 1000)
                NSLog("[TreeNB][DirectLockdown] 命中可达候选 \(candidate.ip)@\(candidate.interface):\(port) (共 \(candidates.count) 个)")
                return ProbeResult(ip: candidate.ip, candidateCount: candidates.count, elapsedMs: elapsed)
            }
        }
        NSLog("[TreeNB][DirectLockdown] 探测完成，\(candidates.count) 个候选均不可达")
        return nil
    }

    struct Candidate: Sendable {
        let ip: String
        let interface: String
    }

    /// 用 getifaddrs 枚举所有 IPv4 地址，排除 loopback / link-local / 未指定地址。
    /// 排序：物理网卡与热点接口（en* / bridge* / pdp*）优先，虚拟隧道（utun*）最后。
    static func rankedIPv4Candidates() -> [Candidate] {
        var ifaceHead: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaceHead) == 0, let head = ifaceHead else { return [] }
        defer { freeifaddrs(head) }

        struct Entry { let ip: String; let interface: String; let rank: Int }
        var entries: [Entry] = []
        var seen = Set<String>()

        var cursor = head
        while true {
            defer { cursor = cursor.pointee.ifa_next }
            let addr = cursor.pointee.ifa_addr
            guard let addr, addr.pointee.sa_family == AF_INET else { continue }
            let name = String(cString: cursor.pointee.ifa_name)
            let sin = withUnsafePointer(to: addr) { ptr -> sockaddr_in in
                ptr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            }
            var host = sin.sin_addr
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &host, &buf, socklen_t(buf.count)) != nil else { continue }
            let ip = String(cString: buf)

            // 排除 loopback、link-local、0.0.0.0
            if ip.hasPrefix("127.") || ip.hasPrefix("169.254.") || ip == "0.0.0.0" { continue }
            // 排除虚拟隧道接口（utun 是回环 VPN 地址，不是 SideKite 直连要找的本机真实网卡）
            let lower = name.lowercased()
            if lower.hasPrefix("utun") { continue }
            guard seen.insert(ip).inserted else { continue }

            let rank: Int
            if lower.hasPrefix("en") { rank = 0 }        // Wi-Fi / 以太网 / 个人热点
            else if lower.hasPrefix("bridge") { rank = 1 }
            else if lower.hasPrefix("pdp") || lower.hasPrefix("ipd") { rank = 2 } // 蜂窝数据接口
            else { rank = 3 }
            entries.append(Entry(ip: ip, interface: name, rank: rank))
            if cursor.pointee.ifa_next == nil { break }
        }

        return entries.sorted { $0.rank < $1.rank }
            .map { Candidate(ip: $0.ip, interface: $0.interface) }
    }

    /// 参照 SideKite DirectLockdownProbe：socket → IP_BOUND_IF → bind(local) → 非阻塞 connect → poll。
    /// 关键：必须把 socket 钉在指定物理网卡并从该网卡的源 IP 发出，让包真正从网卡绕一圈回来；
    /// 普通裸 connect 到本机 Wi-Fi IP 在 iOS 上会被内核当本机回路处理，lockdownd 收不到。
    private static func tcpReachable(localIP: String, interface: String, port: UInt16, timeoutMs: Int) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        let ifIndex = interface.withCString { if_nametoindex($0) }
        guard ifIndex != 0 else { return false }
        var idx = ifIndex
        guard setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &idx,
                         socklen_t(MemoryLayout<UInt32>.size)) == 0 else { return false }

        var localAddr = sockaddr_in()
        localAddr.sin_len = __uint8_t(MemoryLayout<sockaddr_in>.size)
        localAddr.sin_family = sa_family_t(AF_INET)
        localAddr.sin_port = 0
        guard inet_pton(AF_INET, localIP, &localAddr.sin_addr) == 1 else { return false }
        let bindErr = withUnsafePointer(to: &localAddr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindErr == 0 else { return false }

        var flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

        var addr = sockaddr_in()
        addr.sin_len = __uint8_t(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, localIP, &addr.sin_addr) == 1 else { return false }

        let connectResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if connectResult == 0 { return true }
        guard errno == EINPROGRESS || errno == EALREADY else { return false }

        // Swift 的 Darwin 不导入 FD_ZERO/FD_SET 宏，用 poll 等价等待可写。
        var pfd = pollfd(fd: Int32(fd), events: Int16(POLLOUT), revents: 0)
        let ready = withUnsafeMutablePointer(to: &pfd) { Darwin.poll($0, 1, Int32(timeoutMs)) }
        guard ready > 0 else { return false }

        var soError: Int32 = 0
        var errLen = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &errLen) == 0 else { return false }
        return soError == 0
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
