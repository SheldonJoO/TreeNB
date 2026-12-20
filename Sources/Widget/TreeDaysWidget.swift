//
//  TreeDaysWidget.swift
//  TreeNB —— 锁屏天数小组件（并入 openSSS AltWidgetBundle）
//
//  显示 TreeNB 自身签名还剩几天到期。数据走自己的 Keychain（identity.v1），
//  由主 App 的 TNBWidgetSnapshotWriter.refresh() 写入 —— 侧载 appex 读不到
//  主 App 的 Core Data，所以不能照搬上游 AppsTimelineProvider。
//

import SwiftUI
import WidgetKit

// MARK: - Timeline

struct TreeDaysProvider: TimelineProvider {
    func placeholder(in context: Context) -> TreeDaysEntry {
        TreeDaysEntry(date: Date(), identity: TNBWidgetStore.readIdentity())
    }

    func getSnapshot(in context: Context, completion: @escaping (TreeDaysEntry) -> Void) {
        completion(TreeDaysEntry(date: Date(), identity: TNBWidgetStore.readIdentity()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TreeDaysEntry>) -> Void) {
        let entry = TreeDaysEntry(date: Date(), identity: TNBWidgetStore.readIdentity())
        // 每天早上刷新一次即可（天数是按自然日算的）。
        let calendar = Calendar.current
        let next = calendar.nextDate(after: Date(),
                                     matching: DateComponents(hour: 0, minute: 1),
                                     matchingPolicy: .nextTime) ?? Date().addingTimeInterval(3600)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct TreeDaysEntry: TimelineEntry {
    let date: Date
    let identity: TNBWidgetStore.Identity?
}

// MARK: - View

struct TreeDaysWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TreeDaysEntry

    private var daysRemaining: Int? {
        guard let identity = entry.identity else { return nil }
        return Calendar.current.dateComponents([.day], from: calendarStart(entry.date),
                                               to: calendarStart(identity.expirationDate)).day
    }

    private func calendarStart(_ date: Date) -> Date {
        Calendar.current.startOfDay(for: date)
    }

    private var progress: Double {
        guard let identity = entry.identity else { return 0 }
        let total = calendarStart(identity.expirationDate).timeIntervalSince(calendarStart(identity.refreshedDate))
        guard total > 0, let days = daysRemaining else { return 0 }
        return min(max(Double(days) * 86400 / total, 0), 1)
    }

    @ViewBuilder
    private var daysContent: some View {
        if let days = daysRemaining {
            switch family {
            case .accessoryCircular:
                if #available(iOS 16.0, *) {
                    Gauge(value: progress) {
                        VStack(spacing: -2) {
                            Text(days < 0 ? "×" : "\(days)")
                                .font(.system(size: days > 99 ? 16 : 20, weight: .bold, design: .rounded))
                            Text(days < 0 ? "EXPIRED" : "DAYS")
                                .font(.system(size: 8, weight: .semibold))
                        }
                        .minimumScaleFactor(0.7)
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .widgetBackground(Color.clear)
                } else {
                    VStack(spacing: -2) {
                        Text(days < 0 ? "×" : "\(days)")
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                        Text(days < 0 ? "EXPIRED" : "DAYS")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .widgetBackground(Color.clear)
                }
            case .accessoryRectangular:
                HStack(spacing: 6) {
                    Image(systemName: "tree.fill").foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(days < 0 ? "签名已过期" : "签名剩余 \(days) 天")
                            .font(.system(size: 13, weight: .semibold))
                        Text("🌲树应用").font(.system(size: 10))
                    }
                }
                .widgetBackground(Color.clear)
            default:
                VStack(spacing: 2) {
                    Text(days < 0 ? "×" : "\(days)")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                    Text(days < 0 ? "已过期" : "天后续签")
                        .font(.caption)
                }
                .widgetBackground(Color.clear)
            }
        } else {
            // 还没写入身份（首次安装/未刷新）：显示占位，不崩。
            VStack(spacing: -1) {
                Text("-").font(.system(size: 20, weight: .bold, design: .rounded))
                Text("DAYS").font(.system(size: 8))
            }
            .widgetBackground(Color.clear)
        }
    }

    var body: some View {
        daysContent
    }
}

// MARK: - Widget 定义

struct TreeDaysWidget: Widget {
    let kind = "com.openssai.app.treeDaysWidget"

    private var families: [WidgetFamily] {
        var families: [WidgetFamily] = [.systemSmall]
        if #available(iOS 16.0, *) {
            families.append(contentsOf: [.accessoryCircular, .accessoryRectangular])
        }
        return families
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: TreeDaysProvider()) { entry in
            TreeDaysWidgetView(entry: entry)
        }
        .configurationDisplayName("🌲签名天数")
        .description("TreeNB 签名还剩几天到期")
        .supportedFamilies(families)
    }
}
