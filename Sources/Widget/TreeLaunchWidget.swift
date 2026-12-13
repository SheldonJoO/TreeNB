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

struct TreeLaunchWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: TreeLaunchEntry

    /// Clear / Tinted 外观下系统用 accented 模式重绘：背景被换成玻璃，
    /// 颜色失效。此时图标走 accented 渲染，避免彩色 icon 被压成白块糊成一片。
    private var isAccented: Bool {
        if #available(iOS 17.0, *) {
            return renderingMode != .fullColor
        }
        return false
    }

    var body: some View {
        Group {
            if entry.apps.isEmpty {
                VStack(spacing: 4) {
                    Image(systemName: "tree.fill").font(.title3).foregroundStyle(.green)
                    Text("树应用：暂无侧载应用").font(.caption2).multilineTextAlignment(.center)
                }
            } else {
                switch family {
                case .systemSmall:
                    // 主屏图标是 60pt；2×2 布局用 60pt 与原生物理尺寸一致。
                    // 行距收紧到 8pt：60 图标 + 2 spacing + 13 文字 ≈ 75pt/tile，
                    // 2 行 + 8 = 158pt 正好塞满 small widget，避免底部文字被裁。
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 2), spacing: 8) {
                        ForEach(Array(entry.apps.prefix(4))) { AppTile(app: $0, iconSize: 60, accented: isAccented) }
                    }
                case .systemMedium:
                    // 4 列每列约 75pt；58pt 图标 + 2 spacing + 13 文字 ≈ 73pt/tile，
                    // 2 行 + 8 = 154pt < 158pt，完整显示不裁切。
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 8) {
                        ForEach(Array(entry.apps.prefix(8))) { AppTile(app: $0, iconSize: 58, accented: isAccented) }
                    }
                case .systemLarge:
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                        ForEach(entry.apps) { AppTile(app: $0, iconSize: 58, accented: isAccented) }
                    }
                default:
                    // iOS 27 iPhone 整页小组件用的是 systemExtraLargePortrait（竖屏 4×6 占满主屏页），
                    // 不是 systemExtraLarge（那是 iPad/Mac 家族，iPhone 主屏 Gallery 不展示）。
                    // 之前注册错家族，导致 Gallery 里根本没有"特大号"选项。
                    if #available(iOS 27.0, *), family == .systemExtraLargePortrait {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 20) {
                            ForEach(entry.apps) { AppTile(app: $0, iconSize: 64, accented: isAccented) }
                        }
                    } else if #available(iOS 17.0, *), family == .systemExtraLarge {
                        // iPad / Mac 的整页家族，保留兼容。
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 16) {
                            ForEach(entry.apps) { AppTile(app: $0, iconSize: 68, accented: isAccented) }
                        }
                    } else if #available(iOS 16.0, *) {
                        switch family {
                        case .accessoryCircular:
                            if let app = entry.apps.first {
                                LaunchLabel(app: app) {
                                    ZStack {
                                        AccessoryWidgetBackground()
                                        if let img = app.image {
                                            Image(uiImage: img).resizable().scaledToFit().padding(8)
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

    @ViewBuilder
    private func appIcon(_ app: TNBWidgetAppEntry) -> some View {
        if let img = app.image {
            Image(uiImage: img).resizable().scaledToFit().frame(width: 32, height: 32)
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
    /// Clear / Tinted 外观下系统以 accented 模式重绘：指定图标走 accented 单色，
    /// 避免彩色 app icon 被系统压成一团糊白；不透明图标在 accented 下会变白形状，
    /// 因此这里用 desaturated 保留可辨识度。
    var accented: Bool = false
    var body: some View {
        LaunchLabel(app: app) { tile }
    }
    private var tile: some View {
        VStack(spacing: 2) {
            if let img = app.image {
                Image(uiImage: img).resizable().scaledToFit()
                    .frame(width: iconSize, height: iconSize)
                    .clipShape(RoundedRectangle(cornerRadius: iconSize * 0.2237))
                    .modifier(AccentAwareImage(accented: accented))
            } else {
                Image(systemName: "app.fill").resizable().scaledToFit()
                    .frame(width: iconSize, height: iconSize)
                    .foregroundStyle(.tint)
            }
            Text(app.name).font(.caption2).lineLimit(1).foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// 在 iOS 18+ 的 accented（Clear/Tinted）模式下给图片指定渲染策略：
/// 真彩色图标在透明玻璃上会被压成白色块，desaturated 能保留图标轮廓的可辨识度。
private struct AccentAwareImage: ViewModifier {
    let accented: Bool
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), accented {
            content.widgetAccentedRenderingMode(.desaturated)
        } else {
            content
        }
    }
}

private struct WidgetBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            // 系统级透明：containerBackground 用 clear，让主屏壁纸/桌面直接透出。
            // 之前用 Color(.systemBackground) 是不透明的——这是真机"透明没生效"的病灶。
            content.containerBackground(for: .widget) { Color.clear }
        } else { content }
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
        if #available(iOS 17.0, *) {
            families.append(.systemExtraLarge) // iPad / Mac 整页家族
        }
        if #available(iOS 27.0, *) {
            // iOS 27 iPhone 主屏整页小组件（4×6 竖屏占满一页）用的是这个家族。
            // 之前只注册了 systemExtraLarge（iPad 专属），iPhone 的 Widget Gallery
            // 根本不展示整页选项 —— 这是"特大号没得选"的根因。
            families.append(.systemExtraLargePortrait)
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
