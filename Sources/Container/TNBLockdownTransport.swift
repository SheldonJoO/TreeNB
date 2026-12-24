//
//  TNBLockdownTransport.swift
//  TreeNB
//
//  TREENB_LDPROBE_TRANSPORT —— ldprobe 传输层自检与诊断
//
//  参考 zhosix/ldprobe (AGPL-3.0-only), poc/LDProbe/ProbeApp.swift
//  Copyright (c) 2026 zhosix. 本文件按其原理独立实现并保留署名与协议。
//
//  实际连接由 Rust idevice 的 TcpProvider::connect 执行
//  （scripts/patch_idevice_ldprobe.py 注入的 AF_INET6 + IPV6_V6ONLY=0
//   + IPV6_BOUND_IF=lo0 + IPv4-mapped 源绑定），与 PoC 一致。
//  本 Swift 层只做可用性自检与中文诊断，不切端口、不改连接配置、不开本地转发桥。
//

import Foundation
import Darwin

enum TNBLockdownTransport {

    private static let lockdowndPort: UInt16 = 62078
    private static let lock = NSLock()
    private static var started = false
    /// 中文诊断摘要，附在操作失败弹窗里（无需抓系统日志）
    private(set) static var diagnosticSummary: String = "ldprobe 尚未执行自检"

    @discardableResult
    static func ensureStartedIfNeeded() async -> Bool {
        await ensureStarted()
    }

    /// 后台跑一次 QueryType 自检，确认有可用接口（en0 / bridge100），仅写诊断。
    @discardableResult
    static func ensureStarted() async -> Bool {
        lock.lock()
        if started { lock.unlock(); return true }
        started = true
        lock.unlock()

        let result = await Task.detached(priority: .utility) {
            TNBDirectLockdownProbe.probe(port: lockdowndPort)
        }.value
        guard let result else {
            lock.lock(); started = false; lock.unlock()
            diagnosticSummary = "ldprobe 自检未通过（62078 QueryType 无响应）：请连 Wi-Fi 或开个人热点，再用经典 Lockdown 配对文件"
            NSLog("[TreeNB][LdprobeTransport] QueryType 自检未通过")
            return false
        }
        diagnosticSummary = "ldprobe 传输层就绪（\(result.interface) \(result.ip):62078，由 Rust TcpProvider 直连）"
        NSLog("[TreeNB][LdprobeTransport] %@", diagnosticSummary)
        return true
    }
}
