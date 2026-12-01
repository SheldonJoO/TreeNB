//
//  TreeLaunchWidget.swift
//  TreeNB —— 树应用小组件（并入 openSSS AltWidgetBundle）
//
//  并入方式：在 AltWidget/AltWidgetBundle.swift 的 body 里加一行：
//      TreeLaunchWidget()
//  （本文件不含 @main，因为 openSSS 已有唯一 @main AltWidgetBundle）
//
//  显示 TreeNB 容器里侧载的 App。点击统一用 Link 深链（上游 LC 真机验证方案）：
//    openssai://livecontainer-launch?bundle-name=X
//  host 必须是 livecontainer-launch —— guest 前台时 LiveContainer 的 TweakLoader
//  hook 只认这个 host 做 App 切换；用 container-launch 会被静默吞掉（点组件无反应）。
//  两条路径都能精确启动指定 guest：
//    · guest 前台：hook → launchToGuestAppWithURL → 写 selected + 新鲜度标记 → 重启接管
//    · 宿主前台/冷启：SceneDelegate → TNBDeepLinkRouter → launchGuestApp → 重启接管
//  App Intent（Button(intent:)）方案在侧载 widget 上实测点击无响应，已弃用。
//

import SwiftUI
import WidgetKit

// MARK: - Timeline

struct TreeLaunchProvider: TimelineProvider {
    func placeholder(in context: Context) -> TreeLaunchEntry {
        TreeLaunchEntry(date: Date(), apps: [])
    }
    func getSnapshot(in context: Context, completion: @escaping (TreeLaunchEntry) -> Void) {
        completion(TreeLaunchEntry(date: Date(), apps: load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<TreeLaunchEntry>) -> Void) {
        let entry = TreeLaunchEntry(date: Date(), apps: load())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(15 * 60))))
    }
    private func load() -> [TNBWidgetAppEntry] {
        if let snapshot = TNBWidgetStore.read(), !snapshot.apps.isEmpty {
            return Array(snapshot.apps.prefix(12))
        }
        // App Group 兜底
        for gid in ["group.openssai.app", "group.com.SideStore.SideStore"] {
            guard let root = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: gid)?
                .appendingPathComponent("TreeWidget/apps.json"),
                  let data = try? Data(contentsOf: root),
                  let snapshot = try? JSONDecoder().decode(TNBWidgetSnapshot.self, from: data),
                  !snapshot.apps.isEmpty else { continue }
            return Array(snapshot.apps.prefix(12))
        }
        return []
    }
}

struct TreeLaunchEntry: TimelineEntry {
    let date: Date
    let apps: [TNBWidgetAppEntry]
}

// MARK: - 点击封装：Link 深链（所有系统统一，上游真机验证方案）

private struct LaunchLabel<Content: View>: View {
    let app: TNBWidgetAppEntry
    let content: Content

    init(app: TNBWidgetAppEntry, @ViewBuilder content: () -> Content) {
        self.app = app
        self.content = content()
    }

    var body: some View {
        Group {
            if let url = app.launchURL {
                Link(destination: url) { content }
            } else {
                content
            }
        }
    }
}

// MARK: - Views

/// TreeNB[C6]: iOS 27「整页」family（systemExtraLargePortrait）运行时探测器。
/// Xcode 26 的 iOS 26 SDK 里没有这个常量，且 WidgetFamily.RawValue 在 Xcode 26
/// 是 Int（不是 String），所以既不能引用静态常量、也不能用 String rawValue 构造。
/// 方案：运行时遍历 Int rawValue，用 CustomStringConvertible 的描述匹配名字。
/// 仅在 iOS 27+ 探测；iOS 26 上返回 nil，不声明未知 family，安全回落。
private func tnbExtraPortraitFamily() -> WidgetFamily? {
    guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 else { return nil }
    for i in 0..<64 {
        // 兼容 init(rawValue:) 可选/非可选两种签名：先取 Optional 再解包。
        guard let f = (WidgetFamily(rawValue: i) as WidgetFamily?) else { continue }
        let desc = String(describing: f).lowercased()
        if desc.contains("extralarge") && desc.contains("portrait") {
            return f
        }
    }
    return nil
}

struct TreeLaunchWidgetView: View {
    @Environment(\.widgetFamily) private var family
    /// TreeNB[C10]: 全局玻璃透明 + 彩色图标。
    /// · 背景：所有 family 的 containerBackground 都给 clear —— accented（清晰/色调）下
    ///   系统自动换成原生 Liquid Glass；fullColor（默认/深色）下壁纸直接透出。
    /// · 图标：加 .widgetAccentedRenderingMode(.fullColor) 让系统在 accented 下**保留原彩**，
    ///   否则系统会把不透明图标拍成纯白块（C9 图1的白色方块就是这么来的）。
    /// · 不再画任何彩色磁贴底板——C9 的半透明彩色底板在 accented 下被染白盖住玻璃。
    let entry: TreeLaunchEntry

    private var isExtraPortrait: Bool {
        guard let extra = tnbExtraPortraitFamily() else { return false }
        return family == extra
    }

    /// 图标在 accented（清晰/色调）外观下保住原彩；iOS 18 以下系统无 accented 模式，用原图。
    @ViewBuilder
    private func launchIcon(_ img: UIImage) -> some View {
        if #available(iOS 18.0, *) {
            // widgetAccentedRenderingMode 是 Image 专用修饰符，必须在 scaledToFit
            // （返回 some View）之前调用，否则类型已擦除、找不到该成员。
            Image(uiImage: img).resizable()
                .widgetAccentedRenderingMode(.fullColor)
                .scaledToFit()
        } else {
            Image(uiImage: img).resizable().scaledToFit()
        }
    }

    var body: some View {
        Group {
            if entry.apps.isEmpty {
                VStack(spacing: 4) {
                    Image(systemName: "tree.fill").font(.title3).foregroundStyle(.green)
                    Text("树应用：暂无侧载应用").font(.caption2).multilineTextAlignment(.center)
                }
            } else if isExtraPortrait {
                extraPortraitView
            } else {
                switch family {
                case .systemSmall:
                    // TreeNB[C6]: 图标统一 60pt（与主屏原生图标物理尺寸一致）。
                    // 2 行 + 8 spacing = 158pt 塞满 small widget，避免底部文字被裁。
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 2), spacing: 8) {
                        ForEach(Array(entry.apps.prefix(4))) { AppTile(app: $0, iconSize: 60) }
                    }
                case .systemMedium:
                    // TreeNB[C6]: 58 → 60pt，全部尺寸与主屏图标一致。
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 8) {
                        ForEach(Array(entry.apps.prefix(8))) { AppTile(app: $0, iconSize: 60) }
                    }
                case .systemLarge:
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                        ForEach(entry.apps) { AppTile(app: $0, iconSize: 60) }
                    }
                default:
                    if #available(iOS 16.0, *) {
                        switch family {
                        case .accessoryCircular:
                            if let app = entry.apps.first {
                                LaunchLabel(app: app) {
                                    ZStack {
                                        AccessoryWidgetBackground()
                                        if let img = app.image {
                                            launchIcon(img).padding(8)
                                        } else {
                                            Image(systemName: "tree.fill")
                                        }
                                    }
                                }
                            }
                        case .accessoryRectangular:
                            HStack(spacing: 8) {
                                ForEach(Array(entry.apps.prefix(3))) { app in
                                    LaunchLabel(app: app) {
                                        VStack { appIcon(app); Text(app.name).font(.caption2).lineLimit(1) }
                                    }
                                }
                            }
                        case .accessoryInline:
                            if let app = entry.apps.first {
                                LaunchLabel(app: app) {
                                    Label(app.name, systemImage: "tree.fill")
                                }
                            }
                        default:
                            EmptyView()
                        }
                    } else {
                        EmptyView()
                    }
                }
            }
        }
        .modifier(WidgetBackground())
    }

    /// TreeNB[C10]: iOS 26/27 整页（4×6）视图。4 列图标铺满整页，图标 60pt 与主屏一致。
    /// 不画任何底板——系统玻璃当背景，图标原彩浮在玻璃上（对齐图2彩色图标 + 图1玻璃底）。
    private var extraPortraitView: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4),
            spacing: 14
        ) {
            ForEach(Array(entry.apps.prefix(24))) { app in
                LaunchLabel(app: app) {
                    VStack(spacing: 6) {
                        Group {
                            if let img = app.image {
                                launchIcon(img)
                            } else {
                                Image(systemName: "app.fill").resizable().scaledToFit()
                            }
                        }
                        .frame(width: 60, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 13.4))  // 60 × 22.37%
                        Text(app.name)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 100)
                    // C10：无底板，玻璃透出；图标与文字直接浮在玻璃上。
                }
            }
        }
    }

    @ViewBuilder
    private func appIcon(_ app: TNBWidgetAppEntry) -> some View {
        if let img = app.image {
            launchIcon(img).frame(width: 32, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 7))
        } else {
            Image(systemName: "app.fill").frame(width: 32, height: 32)
        }
    }
}

private struct AppTile: View {
    let app: TNBWidgetAppEntry
    /// 图标边长，默认接近 iOS 主屏原生图标（60pt）。圆角按主屏比例 ≈ 22.37% 缩放。
    var iconSize: CGFloat = 60
    var body: some View {
        LaunchLabel(app: app) { tile }
    }
    private var tile: some View {
        VStack(spacing: 2) {
            if let img = app.image {
                appIconView(img)
                    .frame(width: iconSize, height: iconSize)
                    .clipShape(RoundedRectangle(cornerRadius: iconSize * 0.2237))
            } else {
                Image(systemName: "app.fill").resizable().scaledToFit()
                    .frame(width: iconSize, height: iconSize)
                    .foregroundStyle(.tint)
            }
            Text(app.name).font(.caption2).lineLimit(1).foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity)
    }

    /// C10：accented 下保住图标原彩。
    @ViewBuilder
    private func appIconView(_ img: UIImage) -> some View {
        if #available(iOS 18.0, *) {
            Image(uiImage: img).resizable()
                .widgetAccentedRenderingMode(.fullColor)
                .scaledToFit()
        } else {
            Image(uiImage: img).resizable().scaledToFit()
        }
    }
}

private struct WidgetBackground: ViewModifier {
    /// TreeNB[C10]: 全局透明——所有 family 的 containerBackground 一律给 clear。
    /// · accented（清晰/色调外观）：系统移除此值、自动换成原生 Liquid Glass。
    /// · fullColor（默认/深色外观）：壁纸直接透出。
    /// 用户要求「透明必须是全局的」，不再对整页 family 特殊化处理。
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.containerBackground(for: .widget) {
                Color.clear
            }
        } else {
            content.background(AnyView(EmptyView()))
        }
    }
}

// MARK: - Widget 定义（无 @main）

struct TreeLaunchWidget: Widget {
    let kind = "com.openssai.app.treeLaunchWidget"
    private var families: [WidgetFamily] {
        var families: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge]
        if #available(iOS 16.0, *) {
            families.append(contentsOf: [.accessoryCircular, .accessoryRectangular, .accessoryInline])
        }
        // TreeNB[C6]: iOS 27 起支持「整页」4×6 组件。运行时探测（见 tnbExtraPortraitFamily），
        // 绕开 Xcode 26 SDK 无此常量的限制；仅在 iOS 27+ 声明未知 family 不会加载。
        if let extra = tnbExtraPortraitFamily() {
            families.append(extra)
        }
        return families
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: TreeLaunchProvider()) { entry in
            TreeLaunchWidgetView(entry: entry)
        }
        .configurationDisplayName("🌲树应用")
        .description("一键打开树应用容器中已安装的应用")
        .supportedFamilies(families)
    }
}
