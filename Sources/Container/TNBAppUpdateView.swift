import SwiftUI

@MainActor
struct TNBAppUpdateView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = TNBAppUpdateStore()

    var body: some View {
        AdaptiveNavigation {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    channelPicker
                    statusCard
                    if let release = model.release {
                        releaseCard(release)
                    }
                    if let progress = model.progress {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(value: progress)
                            Text("\(Int(progress * 100))%")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    actionButtons
                    Text("更新会锁定当前 TreeNB 的 App 身份和开发团队，在本机重签后覆盖安装，不会新增另一个树 App。账号、证书、私钥和配对文件不会上传到 TreeNB 服务器。安装过程中 TreeNB 可能返回主屏幕，完成后请重新打开并核对构建号。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let lastChecked = model.lastChecked {
                        Text("上次检查：\(lastChecked.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("更新树 App")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    SwiftUI.Button("完成") { dismiss() }
                        .disabled(model.isBusy)
                }
            }
            .interactiveDismissDisabled(model.isBusy)
            .task { await model.check() }
        }
    }

    private var channelPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("更新通道")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Picker("更新通道", selection: $model.channel) {
                ForEach(TNBAppUpdate.Channel.allCases) { channel in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(channel.title).font(.body)
                        Text(channel.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(channel)
                }
            }
            .pickerStyle(.segmented)
            .disabled(model.isBusy)
            Text(model.channel == .stable
                 ? "稳定版：经过验证的正式构建，适合日常使用。"
                 : "先行版：最新修复与新功能，可能不稳定；出问题时可切回稳定版。")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(model.phase == .failed ? Color.red : Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(model.message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
                if model.isBusy {
                    ProgressView()
                }
            }
            Text("当前构建：\(model.currentBuild)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private func releaseCard(_ release: TNBAppUpdate.Release) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(release.displayName).font(.title3.bold())
                Spacer()
                Text(model.channel.title).font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background((model.channel == .stable ? Color.green : Color.orange).opacity(0.14), in: Capsule())
            }
            detail("版本", "\(release.version) · \(release.systemVersion)")
            detail("构建", release.build)
            detail("系统要求", "iOS \(release.minimumOSVersion) 或更高")
            detail("安装包大小", ByteCountFormatter.string(fromByteCount: release.size, countStyle: .file))
            if let date = release.releaseDate {
                detail("发布日期", date.formatted(date: .abbreviated, time: .shortened))
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("更新内容").font(.subheadline.weight(.semibold))
                ForEach(Array(release.notes.enumerated()), id: \.offset) { index, note in
                    Label {
                        Text(note).font(.footnote)
                    } icon: {
                        Text("\(index + 1)").font(.caption2.bold())
                    }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            if model.phase == .available {
                SwiftUI.Button {
                    Task { await model.downloadAndInstall() }
                } label: {
                    Label("下载并覆盖更新", systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            } else if model.phase == .failed {
                SwiftUI.Button {
                    Task { await model.check() }
                } label: {
                    Label("重新检查", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            } else if !model.isBusy {
                SwiftUI.Button {
                    Task { await model.check() }
                } label: {
                    Label("再次检查更新", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .disabled(model.isBusy)
    }

    private var title: String {
        switch model.phase {
        case .idle: return "尚未检查"
        case .checking: return "正在检查"
        case .available: return "可以更新"
        case .current: return "版本正常"
        case .downloading: return "正在下载"
        case .verifying: return "正在校验"
        case .installing: return "正在安装"
        case .completed: return "安装请求已完成"
        case .failed: return "更新未完成"
        }
    }

    private var symbol: String {
        switch model.phase {
        case .current: return "checkmark.seal.fill"
        case .available: return "arrow.up.circle.fill"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        default: return "arrow.down.circle.fill"
        }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.footnote)
    }
}