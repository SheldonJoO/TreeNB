//
//  ContainerRootView.swift
//  TreeNB —— 容器 Tab 主界面（SwiftUI）
//
//  功能闭环：导入 IPA → 容器内安装 → 列表 → 点按启动 guest → 悬浮键返回。
//  数据全部来自 LCEngineEntry（内嵌 LC 引擎 framework 的适配层）。
//
//  这是从上游 LCAppListView (~1500 行) 精简出的 TreeNB 专用子集，
//  只保留"多 App 侧载 + 启动"最小闭环；应用源/JIT/多任务/tweak 等高级功能
//  在 Stage 2 按需从 LiveContainerSwiftUI.framework 搬进来。
//

import SwiftUI
import UniformTypeIdentifiers
import LiveContainerShared

struct ContainerRootView: View {
    @StateObject private var model = ContainerViewModel()
    @State private var showImporter = false
    @State private var showWidgetSettings = false
    @State private var showCertificate = false
    @State private var showAccountVault = false
    @State private var showDiagnostics = false
    @State private var showImportMenu = false
    @State private var showAPK = false
    @State private var showBootstrap = false
    @State private var guestSettingsBundle: String?
    @State private var guestDetail: GuestApp?
    @State private var uninstallCandidate: GuestApp?
    @State private var fullDeleteCandidate: GuestApp?

    var body: some View {
        AdaptiveNavigation {
            Group {
                if model.isBootstrapping {
                    ProgressView("正在初始化容器引擎…")
                } else if model.guestApps.isEmpty {
                    emptyState
                } else if model.visibleGuestApps.isEmpty {
                    filteredEmptyState
                } else {
                    guestList
                }
            }
            .overlay {
                if let progress = model.installProgress {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text(progress).font(.caption)
                    }
                    .padding(16)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .navigationTitle("🌲TreeApps")
            // 用户要求标题回到导航栏顶部：large 会让大标题落到内容区半中，inline 才是顶部。
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // TreeNB[B1r]: 顶栏只保留最左侧的布局切换；其余功能统一收进
                // 右侧「⋯」二级菜单，避免标题被挤成 “Tree...”。
                ToolbarItem(placement: .navigationBarLeading) {
                    SwiftUI.Button {
                        model.toggleLayout()
                    } label: {
                        Image(systemName: model.layoutMode == .list ? "square.grid.2x2" : "list.bullet")
                    }
                    .accessibilityLabel(model.layoutMode == .list ? "切换到宫格" : "切换到列表")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        #if DEBUG || TNB_SPIKE
                        NavigationLink {
                            SpikeResultView()
                        } label: {
                            Label("Spike 自检", systemImage: "flask.fill")
                        }
                        #endif
                        SwiftUI.Button {
                            showWidgetSettings = true
                        } label: {
                            Label("小组件应用设置", systemImage: "star.fill")
                        }
                        SwiftUI.Button {
                            showBootstrap = true
                        } label: {
                            Label("一键自举中心", systemImage: "wand.and.stars")
                        }
                        SwiftUI.Button {
                            showCertificate = true
                        } label: {
                            Label("无 JIT 证书设置", systemImage: "key.fill")
                        }
                        SwiftUI.Button {
                            showAccountVault = true
                        } label: {
                            Label("Apple ID 证书", systemImage: "person.2.badge.key.fill")
                        }
                        SwiftUI.Button {
                            showDiagnostics = true
                        } label: {
                            Label("错误对照与日志", systemImage: "doc.text.magnifyingglass")
                        }
                        Divider()
                        SwiftUI.Button {
                            model.showFavoritesOnly.toggle()
                        } label: {
                            Label(model.showFavoritesOnly ? "显示全部应用" : "只看收藏",
                                  systemImage: model.showFavoritesOnly ? "line.3.horizontal.decrease" : "star")
                        }
                        SwiftUI.Picker("排序方式", selection: $model.sortOrder) {
                            ForEach(GuestApp.SortOrder.allCases) { order in
                                Text(order.rawValue).tag(order)
                            }
                        }
                        Divider()
                        SwiftUI.Button {
                            showImportMenu = true
                        } label: {
                            Label("安装应用", systemImage: "plus.circle.fill")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("更多功能")
                }
            }
            .sheet(isPresented: $showImporter) {
                IPAImporter { url in
                    showImporter = false
                    Task { await model.install(ipaURL: url) }
                } onCancel: {
                    showImporter = false
                }
            }
            .sheet(isPresented: $showWidgetSettings) {
                AdaptiveNavigation {
                    WidgetAppSelectionView()
                        .toolbar {
                            ToolbarItem(placement: .navigationBarTrailing) {
                                SwiftUI.Button("完成") { showWidgetSettings = false }
                            }
                        }
                }
            }
            .sheet(isPresented: $showCertificate) {
                AdaptiveNavigation {
                    JITLessCertificateView()
                        .toolbar {
                            ToolbarItem(placement: .navigationBarTrailing) {
                                SwiftUI.Button("完成") { showCertificate = false }
                            }
                        }
                }
            }
            .sheet(isPresented: $showAccountVault) {
                AdaptiveNavigation {
                    TNAccountVaultView()
                        .toolbar {
                            ToolbarItem(placement: .navigationBarTrailing) {
                                SwiftUI.Button("完成") { showAccountVault = false }
                            }
                        }
                }
            }
            .sheet(isPresented: $showDiagnostics) {
                AdaptiveNavigation {
                    TNBErrorGuideView()
                        .toolbar {
                            ToolbarItem(placement: .navigationBarTrailing) {
                                SwiftUI.Button("完成") { showDiagnostics = false }
                            }
                        }
                }
            }
            .sheet(isPresented: Binding(
                get: { guestSettingsBundle != nil },
                set: { if !$0 { guestSettingsBundle = nil } }
            )) {
                AdaptiveNavigation {
                    GuestCompatibilityView(bundleName: guestSettingsBundle ?? "")
                }
            }
            .sheet(item: $guestDetail) { app in
                AdaptiveNavigation {
                    GuestAppDetailView(
                        app: app,
                        isUninstalling: model.uninstallingBundleNames.contains(app.bundleName),
                        onLaunch: {
                            guestDetail = nil
                            Task { await model.launch(bundle: app.bundleName) }
                        },
                        onToggleFavorite: { model.toggleFavorite(app) },
                        onCompatibility: {
                            guestDetail = nil
                            guestSettingsBundle = app.bundleName
                        },
                        onUninstall: {
                            guestDetail = nil
                            uninstallCandidate = app
                        }
                    )
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            SwiftUI.Button("完成") { guestDetail = nil }
                        }
                    }
                }
            }
            .sheet(isPresented: $showAPK) {
                AdaptiveNavigation {
                    HuskyAPKView()
                        .toolbar {
                            ToolbarItem(placement: .navigationBarTrailing) {
                                SwiftUI.Button("完成") { showAPK = false }
                            }
                        }
                }
            }
            .sheet(isPresented: $showBootstrap) {
                AdaptiveNavigation {
                    BootstrapCenterView()
                }
            }
            .confirmationDialog("选择要安装的应用类型", isPresented: $showImportMenu, titleVisibility: .visible) {
                SwiftUI.Button("安装 IPA（iOS 应用）") { showImporter = true }
                SwiftUI.Button("安装安卓 APK") { showAPK = true }
                SwiftUI.Button("取消", role: .cancel) {}
            }
            .alert("容器错误", isPresented: Binding(
                get: { model.lastError != nil },
                set: { if !$0 { model.lastError = nil } }
            )) {
                SwiftUI.Button("查看对照与日志") { showDiagnostics = true }
                SwiftUI.Button("好", role: .cancel) {}
            } message: {
                Text(model.lastError ?? "")
            }
            .confirmationDialog(
                "卸载“\(uninstallCandidate?.displayName ?? "")”",
                isPresented: Binding(
                    get: { uninstallCandidate != nil },
                    set: { if !$0 { uninstallCandidate = nil } }
                ),
                titleVisibility: .visible
            ) {
                SwiftUI.Button("删除应用，保留数据") {
                    guard let app = uninstallCandidate else { return }
                    uninstallCandidate = nil
                    Task {
                        await model.uninstall(bundle: app.bundleName, preserveData: true)
                    }
                }
                SwiftUI.Button("删除应用和全部数据", role: .destructive) {
                    fullDeleteCandidate = uninstallCandidate
                    uninstallCandidate = nil
                }
                SwiftUI.Button("取消", role: .cancel) {}
            } message: {
                Text("保留数据可用于下次重新安装后恢复聊天记录、登录态和设置。")
            }
            .alert("彻底删除不可恢复", isPresented: Binding(
                get: { fullDeleteCandidate != nil },
                set: { if !$0 { fullDeleteCandidate = nil } }
            )) {
                SwiftUI.Button("取消", role: .cancel) {}
                SwiftUI.Button("彻底删除", role: .destructive) {
                    guard let app = fullDeleteCandidate else { return }
                    fullDeleteCandidate = nil
                    Task {
                        await model.uninstall(bundle: app.bundleName, preserveData: false)
                    }
                }
            } message: {
                if let app = fullDeleteCandidate {
                    Text("将删除“\(app.displayName)”及其 \(GuestAppDetailView.byteText(app.dataSize)) 数据，且无法撤销。")
                }
            }
            .onReceive(NotificationCenter.default.publisher(
                for: Notification.Name("TNBGuestDidExitNotification"))) { _ in
                    Task { await model.refresh() }
                }
            .task {
                await model.bootstrap()
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "shippingbox")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("还没有侧载的应用")
                .font(.headline)
            Text("点右上角 ⋯ → 安装应用，即可在本机容器内安装并运行")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            SwiftUI.Button("导入 IPA") { showImporter = true }
                .buttonStyle(.borderedProminent)
        }
    }

    private var filteredEmptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("没有匹配的应用")
                .font(.headline)
            Text("试试其他关键词，或清除收藏筛选。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            SwiftUI.Button("显示全部应用") {
                model.searchText = ""
                model.showFavoritesOnly = false
            }
            .buttonStyle(.bordered)
        }
        .padding(32)
    }

    @ViewBuilder
    private var guestList: some View {
        switch model.layoutMode {
        case .list:
            listView
        case .grid:
            gridView
        }
    }

    private var listView: some View {
        List {
            Section {
                ForEach(model.visibleGuestApps) { app in
                    GuestRow(app: app, isUninstalling: model.uninstallingBundleNames.contains(app.bundleName)) {
                        Task { await model.launch(bundle: app.bundleName) }
                    }
                    .contextMenu { guestContextMenu(for: app) }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        SwiftUI.Button(role: .destructive) {
                            uninstallCandidate = app
                        } label: {
                            Label("卸载", systemImage: "trash")
                        }
                    }
                }
            } header: {
                Text("已安装 \(model.guestApps.count) 个应用")
            } footer: {
                Text("点按全屏运行；长按可查看详情、收藏、诊断或卸载。卸载默认保留数据。")
            }
        }
        .searchable(text: $model.searchText, prompt: "搜索名称或 Bundle ID")
        .refreshable { await model.refresh() }
    }

    private var gridView: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 16)], spacing: 20) {
                ForEach(model.visibleGuestApps) { app in
                    GuestTile(app: app, isUninstalling: model.uninstallingBundleNames.contains(app.bundleName)) {
                        Task { await model.launch(bundle: app.bundleName) }
                    }
                    .contextMenu { guestContextMenu(for: app) }
                }
            }
            .padding()
        }
        .searchable(text: $model.searchText, prompt: "搜索名称或 Bundle ID")
        .refreshable { await model.refresh() }
    }

    @ViewBuilder
    private func guestContextMenu(for app: GuestApp) -> some View {
        SwiftUI.Button {
            guestDetail = app
        } label: {
            Label("应用详情", systemImage: "info.circle")
        }
        SwiftUI.Button {
            model.toggleFavorite(app)
        } label: {
            Label(app.isFavorite ? "取消收藏" : "收藏", systemImage: app.isFavorite ? "star.slash" : "star")
        }
        SwiftUI.Button {
            guestSettingsBundle = app.bundleName
        } label: {
            Label("兼容与诊断", systemImage: "stethoscope")
        }
        SwiftUI.Button(role: .destructive) {
            uninstallCandidate = app
        } label: {
            Label("卸载…", systemImage: "trash")
        }
    }
}

struct GuestAppDetailView: View {
    let app: GuestApp
    let isUninstalling: Bool
    let onLaunch: () -> Void
    let onToggleFavorite: () -> Void
    let onCompatibility: () -> Void
    let onUninstall: () -> Void
    @State private var icon: UIImage?

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 18)
                            .fill(Color(uiColor: .secondarySystemBackground))
                        if let icon {
                            Image(uiImage: icon).resizable().scaledToFit()
                        } else {
                            Image(systemName: "app.fill").font(.largeTitle).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 72, height: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.displayName).font(.title3.bold())
                        Text("\(app.version) (\(app.build))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(app.signingState)
                            .font(.caption2)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.quaternary, in: Capsule())
                    }
                }
                if isUninstalling {
                    ProgressView("正在卸载…")
                } else {
                    SwiftUI.Button(action: onLaunch) {
                        Label("启动应用", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            Section("操作") {
                SwiftUI.Button(action: onToggleFavorite) {
                    Label(app.isFavorite ? "取消收藏" : "收藏应用", systemImage: app.isFavorite ? "star.slash.fill" : "star")
                }
                SwiftUI.Button(action: onCompatibility) {
                    Label("兼容与诊断", systemImage: "stethoscope")
                }
                SwiftUI.Button(role: .destructive, action: onUninstall) {
                    Label("卸载应用…", systemImage: "trash")
                }
                .disabled(isUninstalling)
            }
            Section("应用信息") {
                detailRow("Bundle ID", app.bundleIdentifier)
                detailRow("版本", "\(app.version) (\(app.build))")
                detailRow("来源", app.source)
                detailRow("应用大小", Self.byteText(app.appSize))
                detailRow("数据占用", Self.byteText(app.dataSize))
                detailRow("数据容器", "\(app.containerCount) 个")
                detailRow("安装时间", Self.dateText(app.installedAt))
                detailRow("最近使用", Self.dateText(app.lastLaunchDate))
                detailRow("插件模式", app.pluginIsolation ? "无插件兼容模式" : "正常加载")
            }
            Section {
                Text("重新安装同 Bundle ID 的应用后，保留的数据可继续使用。若数据仍占用空间，可返回容器页选择彻底删除。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("应用详情")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: app.id) { icon = await IconLoader.icon(for: app) }
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 16)
            Text(value).multilineTextAlignment(.trailing)
        }
    }

    static func byteText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    static func dateText(_ date: Date?) -> String {
        guard let date else { return "—" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

struct GuestCompatibilityView: View {
    let bundleName: String
    @State private var info: [String: Any] = [:]
    @State private var isolationEnabled = false
    @State private var isSaving = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    /// TreeNB[C7]: 微信已知空引用崩溃（getNetworkInfo / std::string::operator= at 0x17）
    /// 的无插件隔离入口识别。仅做对症引导，不替用户改签名状态。
    private var isKnownWeChat: Bool {
        let b = bundleName.lowercased()
        // 只认微信本体，避免把 QQ 等其他腾讯应用误判成微信闪退。
        return b.contains("wechat") || b.contains("weixin")
    }

    var body: some View {
        Form {
            if isKnownWeChat && !(info["pluginIsolation"] as? Bool ?? false) {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("微信启动闪退？建议开启无插件模式", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                        Text("已知问题：微信插件在 getNetworkInfo 线程触发空引用（崩溃地址 0x17），日志确认崩溃帧在微信主程序内。开启无插件兼容模式可绕过，且不会删除聊天数据。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        SwiftUI.Button {
                            isolationEnabled = true
                            apply(true)
                        } label: {
                            Label("一键开启无插件兼容模式", systemImage: "shield.lefthalf.filled")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(isSaving)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                Toggle("无插件兼容模式", isOn: Binding(
                    get: { isolationEnabled },
                    set: { newValue in
                        isolationEnabled = newValue
                        apply(newValue)
                    }
                ))
                .disabled(isSaving)
                if isSaving {
                    HStack {
                        ProgressView()
                        Text("正在重新修补并签名应用…")
                            .foregroundStyle(.secondary)
                    }
                }
                if let statusMessage {
                    Label(statusMessage, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            } footer: {
                Text("用于排查启动崩溃：开启后不注入、也不加载 TweakLoader 和第三方插件，并停用依赖注入的容器辅助 hook。不会删除应用或聊天数据。")
            }

            Section {
                diagnosticRow("应用版本", guestVersion)
                diagnosticRow("插件状态", pluginState)
                diagnosticRow("修补版本", patchRevision)
                diagnosticRow("SDK 伪装", (info["sdkSpoof"] as? Bool ?? false) ? "开启" : "关闭")
            } header: {
                Text("本次启动诊断")
            } footer: {
                Text("重新打开应用后，以上状态会写入 guest-launch.log。插件模式只影响当前这个应用。")
            }

            Section {
                Text("1. 开启无插件兼容模式，等待“已应用”。")
                Text("2. 返回树应用，再点这个应用，连续冷启动 3 次。")
                Text("3. 若仍崩溃，保存系统 .ips，并在“错误对照与日志”导出 guest-launch.log。")
                Text("4. 若崩溃消失，再关闭兼容模式复现，之后逐组恢复插件二分定位。")
            } header: {
                Text("最小隔离实验")
            } footer: {
                Text("这是排查开关，不代表已经修复微信或其他应用自身的空引用崩溃。")
            }
        }
        .navigationTitle("兼容与诊断")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                SwiftUI.Button("完成") { dismiss() }
                    .disabled(isSaving)
            }
        }
        .onAppear(perform: reload)
        .interactiveDismissDisabled(isSaving)
        .alert("无法应用兼容模式", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            SwiftUI.Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var guestVersion: String {
        let version = info["guestVersion"] as? String ?? "?"
        let build = info["guestBuild"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private var patchRevision: String {
        if let number = info["patchRevision"] as? NSNumber { return number.stringValue }
        return info["patchRevision"] as? String ?? "未知"
    }

    private var pluginState: String {
        if info["pluginIsolation"] as? Bool ?? false { return "无插件隔离" }
        if info["loaderInjectionDisabled"] as? Bool ?? false { return "保留容器辅助，不加载插件" }
        return "正常加载插件"
    }

    private func diagnosticRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
    }

    private func reload() {
        guard !bundleName.isEmpty else { return }
        info = LCEngineEntry.guestCompatibilityInfo(forBundleName: bundleName) ?? [:]
        isolationEnabled = info["pluginIsolation"] as? Bool ?? false
    }

    private func apply(_ enabled: Bool) {
        guard !isSaving, !bundleName.isEmpty else { return }
        isSaving = true
        statusMessage = nil
        errorMessage = nil
        LCEngineEntry.shared().configureGuestPluginIsolation(
            enabled,
            bundleName: bundleName
        ) { success, error in
            isSaving = false
            if success {
                reload()
                statusMessage = "已应用，可返回后冷启动验证。"
            } else {
                isolationEnabled = !enabled
                statusMessage = nil
                errorMessage = error?.localizedDescription ?? "无法应用兼容模式"
            }
        }
    }
}

private struct GuestRow: View {
    let app: GuestApp
    let isUninstalling: Bool
    let launch: () -> Void
    @State private var icon: UIImage?

    var body: some View {
        SwiftUI.Button(action: launch) {
            HStack(spacing: 12) {
                Group {
                    if let icon { Image(uiImage: icon).resizable().scaledToFit() }
                    else { Image(systemName: "app.fill").foregroundStyle(.tint) }
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(app.displayName).font(.body).lineLimit(1)
                        if app.isFavorite {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    Text("\(app.version) · \(app.signingState) · 数据 \(GuestAppDetailView.byteText(app.dataSize))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if isUninstalling {
                    ProgressView()
                } else {
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(isUninstalling)
        .task(id: app.id) { icon = await IconLoader.icon(for: app) }
    }
}

private struct GuestTile: View {
    let app: GuestApp
    let isUninstalling: Bool
    let launch: () -> Void
    @State private var icon: UIImage?

    var body: some View {
        SwiftUI.Button(action: launch) {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let icon {
                            Image(uiImage: icon).resizable().scaledToFit()
                        } else {
                            Image(systemName: "app.fill").resizable().scaledToFit()
                                .foregroundStyle(.tint)
                        }
                    }
                    .frame(width: 50, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 11))
                    if app.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .offset(x: 3, y: -3)
                    }
                }
                Text(app.displayName)
                    .font(.caption2)
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                if isUninstalling {
                    ProgressView().controlSize(.mini)
                } else {
                    Text(app.signingState)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.35), lineWidth: 0.6)
                    )
                    .shadow(color: Color.black.opacity(0.06), radius: 8, x: 0, y: 3)
            )
        }
        .buttonStyle(.plain)
        .disabled(isUninstalling)
        .task(id: app.id) { icon = await IconLoader.icon(for: app) }
    }
}

// MARK: - IPA 导入（UIDocumentPicker）

private struct IPAImporter: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> PickerHostViewController {
        let host = PickerHostViewController()
        host.coordinator = context.coordinator
        return host
    }

    func updateUIViewController(_ ui: PickerHostViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick, onCancel: onCancel) }

    /// 不能把 UIDocumentPickerViewController 直接当 sheet 的 root：
    /// 部分 iOS 版本上它不会正确进入文件选择流程，表现为"点+没反应"。
    /// 用一个空 VC 承载，在 viewDidAppear 里正常 present 文件选择器。
    final class PickerHostViewController: UIViewController {
        weak var coordinator: Coordinator?
        private var presented = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !presented, let coordinator else { return }
            presented = true
            // IPA 本质是 zip。用 .archive/.data/.item 静态 UTI 兜底，
            // 既能选到 .ipa，也不依赖 UTType(importedAs:) 的 Optional 行为。
            let types: [UTType] = [.archive, .data, .item]
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
            picker.delegate = coordinator
            picker.allowsMultipleSelection = false
            present(picker, animated: false)
        }
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        let onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            controller.dismiss(animated: false) { [weak self] in self?.onPick(url) }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            controller.dismiss(animated: false) { [weak self] in self?.onCancel() }
        }
    }
}

// MARK: - 图标缓存

private enum IconLoader {
    private static let cache = NSCache<NSString, UIImage>()

    static func icon(for app: GuestApp) async -> UIImage? {
        let key = "\(app.bundleName)|\(app.modifiedAt?.timeIntervalSince1970 ?? 0)|\(app.iconPath ?? "")" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        // TreeNB[C7]: 优先用安装期记录的 iconPath（ObjC TNBGuestIconPath 扫描结果）。
        // 该路径不存在时不要直接返回 nil 显示紫色 app.fill 占位符——guest 图标
        // 常驻多个容器根（Documents/Applications、两个 AppGroup），且部分 IPA 的
        // 图标文件名只在 CFBundleIcons 变体里。回退到与小组件写入端
        // (TNBWidgetSnapshotWriter.iconData) 完全一致的扫描逻辑，保证 App 内网格
        // 与小组件显示同一个图标。
        var image: UIImage?
        if let path = app.iconPath { image = UIImage(contentsOfFile: path) }
        if image == nil { image = scanIcon(for: app.bundleName) }

        guard let image else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }

    /// 与小组件写入端同款候选名 + 同款容器根，按 bundleName 就地重扫。
    private static func scanIcon(for bundleName: String) -> UIImage? {
        let fm = FileManager.default
        var roots: [URL] = []
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            roots.append(docs.appendingPathComponent("Applications", isDirectory: true))
        }
        for gid in ["group.openssai.app", "group.com.SideStore.SideStore"] {
            if let g = fm.containerURL(forSecurityApplicationGroupIdentifier: gid) {
                roots.append(g.appendingPathComponent("LiveContainer/Applications", isDirectory: true))
            }
        }
        let candidates = ["AppIcon", "Icon", "app", "icon", "AppIcon60x60", "AppIcon76x76"]
        for root in roots {
            let appURL = root.appendingPathComponent(bundleName, isDirectory: true)
            guard fm.fileExists(atPath: appURL.appendingPathComponent("Info.plist").path) else { continue }
            let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Info.plist")) as? [String: Any]
            var names: [String] = []
            if let f = info?["CFBundleIconFile"] as? String { names.append(f) }
            if let icons = info?["CFBundleIcons"] as? [String: Any],
               let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] {
                if let files = primary["CFBundleIconFiles"] as? [String] { names.append(contentsOf: files) }
                if let f = primary["CFBundleIconFiles"] as? String { names.append(f) }
            }
            names.append(contentsOf: candidates)
            for name in names {
                let p = appURL.appendingPathComponent(name).path
                let png = p.hasSuffix(".png") ? p : p + ".png"
                if let img = UIImage(contentsOfFile: png) { return img }
                if let img = UIImage(contentsOfFile: p) { return img }
            }
        }
        return nil
    }
}
