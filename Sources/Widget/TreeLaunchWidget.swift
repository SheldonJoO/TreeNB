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
    /// Gallery 预览与主屏 timeline 跑在同一个 appex 进程、同一套 entitlements 下，
    /// Keychain 通道（TNBWidgetStore）对两者一视同仁。预览直接读真实快照，
    /// 显示【已安装 app 的真实 logo】——不再塞假数据。
    /// （历史教训：塞假彩色图标 sampleIcon 会被 gallery 的 accented 渲染压成灰方块，
    ///   观感就是"预览挂了"；根因是假数据分支，不是预览进程读不到数据。）
    func placeholder(in context: Context) -> TreeLaunchEntry {
        TreeLaunchEntry(date: Date(), apps: load())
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
    // 深色透明 / 浅色透明：内容前景色显式跟随系统深浅。
    // 背景透明由 descriptor hook 负责，这一层只管文字/图标在深浅两种透明下的可读性。
    @Environment(\.colorScheme) private var colorScheme
    let entry: TreeLaunchEntry

    var body: some View {
        Group {
            if entry.apps.isEmpty {
                VStack(spacing: 4) {
                    Image(systemName: "tree.fill").font(.title3).foregroundStyle(.green)
                    Text("树应用：暂无侧载应用")
                        .font(.caption2)
                        .foregroundStyle(TreeWidgetPalette.secondary(colorScheme))
                        .multilineTextAlignment(.center)
                        // fixedSize 防止 gallery 的缩放渲染把文字压成一根线。
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                switch family {
                case .systemSmall:
                    // 主屏图标是 60pt；2×2 布局用 60pt 与原生物理尺寸一致。
                    // 行距收紧到 8pt：60 图标 + 2 spacing + 13 文字 ≈ 75pt/tile，
                    // 2 行 + 8 = 158pt 正好塞满 small widget，避免底部文字被裁。
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 2), spacing: 8) {
                        ForEach(Array(entry.apps.prefix(4))) { AppTile(app: $0, iconSize: 60) }
                    }
                case .systemMedium:
                    // 4 列每列约 75pt；58pt 图标 + 2 spacing + 13 文字 ≈ 73pt/tile，
                    // 2 行 + 8 = 154pt < 158pt，完整显示不裁切。
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 8) {
                        ForEach(Array(entry.apps.prefix(8))) { AppTile(app: $0, iconSize: 58) }
                    }
                case .systemLarge:
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                        ForEach(entry.apps) { AppTile(app: $0, iconSize: 58) }
                    }
                default:
                    // iOS 27 iPhone 整页小组件用的是 systemExtraLargePortrait（竖屏 4×6 占满主屏页），
                    // 不是 systemExtraLarge（那是 iPad/Mac 家族，iPhone 主屏 Gallery 不展示）。
                    // 之前注册错家族，导致 Gallery 里根本没有"特大号"选项。
                    if #available(iOS 27.0, *), family == .systemExtraLargePortrait {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 20) {
                            ForEach(entry.apps) { AppTile(app: $0, iconSize: 64) }
                        }
                    } else if #available(iOS 17.0, *), family == .systemExtraLarge {
                        // iPad / Mac 的整页家族，保留兼容。
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 16) {
                            ForEach(entry.apps) { AppTile(app: $0, iconSize: 68) }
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
            // Clear/Tinted(accented) 模式下 app 图标保持原色（对齐联系人头像效果）。
            // widgetAccentedRenderingMode / .fullColor 都是 Image 专用且 iOS 18+。
            if #available(iOS 18.0, *) {
                Image(uiImage: img).resizable()
                    .widgetAccentedRenderingMode(.fullColor)
                    .scaledToFit()
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
            } else {
                Image(uiImage: img).resizable().scaledToFit().frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
            }
        } else {
            Image(systemName: "app.fill").frame(width: 32, height: 32)
        }
    }
}

/// 深浅透明两套前景色。透明背景下没有自定义底，文字必须按系统 colorScheme 给对比色，
/// 否则浅色透明下白字糊在浅壁纸上、深色透明下黑字糊在深壁纸上。
private enum TreeWidgetPalette {
    static func primary(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .white : .black
    }
    static func secondary(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.65) : Color.black.opacity(0.6)
    }
}

private struct AppTile: View {
    let app: TNBWidgetAppEntry
    /// 图标边长，默认接近 iOS 主屏原生图标（60pt）。圆角按主屏比例 ≈ 22.37% 缩放。
    var iconSize: CGFloat = 60
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        LaunchLabel(app: app) { tile }
    }
    @ViewBuilder
    private var iconView: some View {
        if let img = app.image {
            // Clear/Tinted(accented) 模式下 app 图标保持原色，避免被系统压成白块。
            // widgetAccentedRenderingMode / .fullColor 都是 Image 专用且 iOS 18+。
            if #available(iOS 18.0, *) {
                Image(uiImage: img).resizable()
                    .widgetAccentedRenderingMode(.fullColor)
                    .scaledToFit()
                    .frame(width: iconSize, height: iconSize)
                    .clipShape(RoundedRectangle(cornerRadius: iconSize * 0.2237))
            } else {
                Image(uiImage: img).resizable().scaledToFit()
                    .frame(width: iconSize, height: iconSize)
                    .clipShape(RoundedRectangle(cornerRadius: iconSize * 0.2237))
            }
        } else {
            Image(systemName: "app.fill").resizable().scaledToFit()
                .frame(width: iconSize, height: iconSize)
                .foregroundStyle(.tint)
        }
    }

    private var tile: some View {
        VStack(spacing: 2) {
            iconView
            Text(app.name)
                .font(.caption2)
                .lineLimit(1)
                .foregroundStyle(TreeWidgetPalette.primary(colorScheme))
        }
        .frame(maxWidth: .infinity)
    }
}

private struct WidgetBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            // 背景交给系统 Liquid Glass：把背景声明进 containerBackground（可移除），
            // 主屏切 Clear/Tinted 外观时系统自动移除自定义背景、叠加系统玻璃，透出壁纸。
            //
            // 【审查记录 · 别再踩】widget 里不能自绘玻璃，三条路全堵死：
            //  1) .glassEffect 套在 content 上 → 它的"前景效果"会把图标文字一起玻璃化/染色，
            //     毁掉 AppTile 里逐个设的 .widgetAccentedRenderingMode(.fullColor) 保色；
            //  2) .glassEffect 放进 .background → 与 containerBackground 并用会 clash，
            //     变浑浊不透明；且 WidgetKit 离屏渲染下系统常覆盖掉 glassEffect；
            //  3) .glassEffect 放进 containerBackground → 默认(fullColor)外观下系统容器
            //     本身不透明，玻璃后面没有壁纸可透。
            // 结论：单个 widget 无法用公开 API 强制"不跟随系统"的玻璃，这是 WidgetKit
            // 硬限制。默认外观下保持 .clear 不自绘底色，Clear/Tinted 交系统，是最稳形态。
            content.containerBackground(.clear, for: .widget)
        } else { content }
    }
}

// MARK: - Widget 定义（无 @main）

struct TreeLaunchWidget: Widget {
    // v2：换 kind 强制 WidgetKit gallery 丢弃旧预览缓存、重新生成（旧缓存是 11-app 无图标时代）。
    let kind = "com.openssai.app.treeLaunchWidget.v2"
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

    @WidgetConfigurationBuilder
    var body: some WidgetConfiguration {
        let configuration = StaticConfiguration(kind: kind, provider: TreeLaunchProvider()) { entry in
            TreeLaunchWidgetView(entry: entry)
        }
        .configurationDisplayName("🌲树应用")
        .description("一键打开树应用容器中已安装的应用")
        .supportedFamilies(families)

        // gallery 的"添加小组件"预览默认走 accented 单色渲染，把真实图标染成灰方块。
        // 配置层强制 fullColor —— Image 级的 widgetAccentedRenderingMode 在预览里不吃。
        if #available(iOS 17.0, *) {
            configuration.widgetRenderingMode(.fullColor)
        } else {
            configuration
        }
    }
}

/// 全透小组件：与 TreeLaunchWidget 共用数据源/视图，但 kind 独立。
/// hook（TreeNBWidgetHook.mm）只钉这个 kind，强制 preferredBackgroundStyle=0x1(Clear) 纯全透，
/// 不跟随系统面板。TreeLaunchWidget 保持公开 API、跟随面板——两套共存、互不干扰。
struct TreeClearWidget: Widget {
    let kind = "com.openssai.app.treeClearWidget"
    private var families: [WidgetFamily] {
        var families: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge]
        if #available(iOS 16.0, *) {
            families.append(contentsOf: [.accessoryCircular, .accessoryRectangular, .accessoryInline])
        }
        if #available(iOS 17.0, *) {
            families.append(.systemExtraLarge)
        }
        if #available(iOS 27.0, *) {
            families.append(.systemExtraLargePortrait)
        }
        return families
    }

    @WidgetConfigurationBuilder
    var body: some WidgetConfiguration {
        let configuration = StaticConfiguration(kind: kind, provider: TreeLaunchProvider()) { entry in
            TreeLaunchWidgetView(entry: entry)
        }
        .configurationDisplayName("全透小组件")
        .description("纯透明 · 壁纸透出（不跟随系统外观）")
        .supportedFamilies(families)

        if #available(iOS 17.0, *) {
            configuration.widgetRenderingMode(.fullColor)
        } else {
            configuration
        }
    }
}
