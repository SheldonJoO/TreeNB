//
//  ContainerViewModel.swift
//  TreeNB —— 容器 Tab 状态机
//

import Foundation
import SwiftUI
import LiveContainerShared

enum ContainerLayoutMode: String {
    case list
    case grid
}

@MainActor
final class ContainerViewModel: ObservableObject {
    @Published var guestApps: [GuestApp] = []
    @Published var isBootstrapping = true
    @Published var installProgress: String? = nil
    @Published var lastError: String? = nil
    @Published var searchText = ""
    @Published var sortOrder: GuestApp.SortOrder = .name
    @Published var showFavoritesOnly = false
    @Published private(set) var uninstallingBundleNames: Set<String> = []
    @Published var layoutMode: ContainerLayoutMode = {
        let raw = UserDefaults.standard.string(forKey: "TNBContainerLayoutMode")
        return ContainerLayoutMode(rawValue: raw ?? "") ?? .list
    }()

    private let engine = LCEngineEntry.shared()

    var visibleGuestApps: [GuestApp] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = guestApps.filter { app in
            (query.isEmpty || app.displayName.lowercased().contains(query) ||
             app.bundleIdentifier.lowercased().contains(query) ||
             app.bundleName.lowercased().contains(query)) &&
            (!showFavoritesOnly || app.isFavorite)
        }
        return filtered.sorted { lhs, rhs in
            switch sortOrder {
            case .name:
                return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
            case .recent:
                return (lhs.lastLaunchDate ?? .distantPast) > (rhs.lastLaunchDate ?? .distantPast)
            case .installed:
                return (lhs.installedAt ?? .distantPast) > (rhs.installedAt ?? .distantPast)
            case .size:
                return lhs.totalSize > rhs.totalSize
            }
        }
    }

    func toggleLayout() {
        layoutMode = (layoutMode == .list) ? .grid : .list
        UserDefaults.standard.set(layoutMode.rawValue, forKey: "TNBContainerLayoutMode")
    }

    func toggleFavorite(_ app: GuestApp) {
        GuestAppPreferences.toggleFavorite(app.bundleName)
        objectWillChange.send()
    }

    /// 引擎初始化（幂等）
    func bootstrap() async {
        var err: NSError?
        var ok = false
        do {
            try engine.bootstrap()
            ok = true
        } catch {
            err = error as NSError
            LCEngineEntry.recordGuestError(error, stage: "engine.bootstrap")
        }
        isBootstrapping = false
        if !ok { lastError = err?.localizedDescription ?? "引擎初始化失败" }
        if let guestErr = UserDefaults.standard.string(forKey: "TNBLastGuestLaunchError"),
           !guestErr.isEmpty {
            lastError = "应用启动失败：\(guestErr)"
            UserDefaults.standard.removeObject(forKey: "TNBLastGuestLaunchError")
        }
        await refresh()
    }

    /// 刷新已安装 guest 列表。文件大小扫描放到后台，避免列表卡顿。
    func refresh() async {
        let engine = self.engine
        let snapshots = await withCheckedContinuation { (continuation: CheckedContinuation<[[String: Any]], Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: engine.installedGuestApps())
            }
        }
        guestApps = snapshots.compactMap(GuestApp.init(metadata:))
        _ = TNBWidgetSnapshotWriter.refresh()
    }

    /// 导入并安装 IPA
    func install(ipaURL: URL) async {
        lastError = nil
        installProgress = "准备安装…"
        let accessed = ipaURL.startAccessingSecurityScopedResource()
        defer { if accessed { ipaURL.stopAccessingSecurityScopedResource() } }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            engine.installIPA(at: ipaURL, progress: { phase, pct in
                Task { @MainActor in
                    self.installProgress = "\(phase) \(Int(pct * 100))%"
                }
            }, completion: { [weak self] success, _, err in
                Task { @MainActor in
                    self?.installProgress = nil
                    if success {
                        await self?.refresh()
                    } else {
                        if let err { LCEngineEntry.recordGuestError(err, stage: "container.install") }
                        self?.lastError = err?.localizedDescription ?? "安装失败"
                    }
                    cont.resume()
                }
            })
        }
    }

    /// 卸载 guest。默认仅删除应用，保留聊天记录、登录态等数据。
    @discardableResult
    func uninstall(bundle: String, preserveData: Bool = true, refreshList: Bool = true) async -> Bool {
        uninstallingBundleNames.insert(bundle)
        defer { uninstallingBundleNames.remove(bundle) }
        var err: NSError?
        do {
            try engine.uninstallGuest(bundle, preserveData: preserveData)
        } catch {
            err = error as NSError
            LCEngineEntry.recordGuestError(error, stage: preserveData ?
                                           "container.uninstall.preserve_data" : "container.uninstall.all")
        }
        if let err {
            lastError = err.localizedDescription
        }
        if refreshList { await refresh() }
        return err == nil
    }

    /// 启动 guest（进程主线权交给 guest；返回时宿主已恢复）
    func launch(bundle: String) async {
        var err: NSError?
        var ok = false
        do {
            try engine.launchGuestApp(bundle,
                                      containerFolder: nil,
                                      launchURL: nil,
                                      classicMode: 0)
            ok = true
        } catch {
            err = error as NSError
            LCEngineEntry.recordGuestError(error, stage: "container.launch")
        }
        if !ok {
            lastError = err?.localizedDescription ?? "启动失败"
        } else {
            GuestAppPreferences.recordLaunch(bundle)
            objectWillChange.send()
        }
    }
}
