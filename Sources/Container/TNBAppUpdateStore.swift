import Foundation
import Combine
import CryptoKit
import SideSign
import UIKit
import ZIPFoundation

enum TNBAppUpdate {
    // 双更新通道：稳定版（正式验证过）/ 先行版（新功能与修复先发，可能有意外）。
    // 用户可在「关于 → 更新树 App」顶部切换，避免再出现"更新完反而更差"却无退路的情况。
    enum Channel: String, CaseIterable, Identifiable {
        case stable = "stable"
        case beta = "beta"

        var id: String { rawValue }
        var title: String {
            switch self {
            case .stable: return "稳定版"
            case .beta: return "先行版"
            }
        }
        var subtitle: String {
            switch self {
            case .stable: return "经过验证的正式版本"
            case .beta: return "最新修复，可能不稳定"
            }
        }
        var manifestURL: URL {
            let name = (self == .stable) ? "latest.json" : "beta.json"
            return URL(string: "https://treenb.idoer.help/updates/\(name)")!
        }
    }

    static let manifestURL = Channel.stable.manifestURL
    static let maximumPackageSize: Int64 = 536_870_912
    static let maximumManifestSize = 131_072
    static let maximumArchiveEntries = 100_000
    static let maximumExpandedSize: Int64 = 1_073_741_824
    static let maximumCentralDirectorySize = 16_777_216
    static let maximumExecutableSize = 134_217_728

    struct Release: Codable, Sendable {
        let schemaVersion: Int
        let channel: String
        let bundleIdentifier: String
        let displayName: String
        let version: String
        let systemVersion: String
        let build: String
        let minimumOSVersion: String
        let releasedAt: String
        let installMode: String
        let packageType: String
        let downloadUrl: URL
        let sha256: String
        let size: Int64
        let notes: [String]

        func validated(expectedChannel: Channel? = nil) throws -> Release {
            let knownChannel = Channel(rawValue: channel)
            guard schemaVersion == 1, knownChannel != nil else {
                throw UpdateError.invalidManifest("更新服务协议或发布渠道不受支持")
            }
            if let expectedChannel, knownChannel != expectedChannel {
                throw UpdateError.invalidManifest("更新清单渠道与所选通道不一致")
            }
            guard bundleIdentifier == Bundle.Info.appbundleIdentifier else {
                throw UpdateError.invalidManifest("更新包不属于当前 TreeNB")
            }
            guard installMode == "resign_and_install", packageType == "unsigned_ipa" else {
                throw UpdateError.invalidManifest("更新安装方式不受支持")
            }
            guard downloadUrl.scheme?.lowercased() == "https", downloadUrl.host?.isEmpty == false,
                  downloadUrl.user == nil, downloadUrl.password == nil else {
                throw UpdateError.invalidManifest("更新下载地址必须是不含凭据的 HTTPS 地址")
            }
            guard Int(build) != nil, build.count <= 32, !version.isEmpty, version.count <= 100,
                  !systemVersion.isEmpty, systemVersion.count <= 100, !displayName.isEmpty, displayName.count <= 100,
                  !notes.isEmpty, notes.count <= 50, notes.allSatisfy({ !$0.isEmpty && $0.count <= 2_000 }),
                  Self.isValidOSVersion(minimumOSVersion), Self.parseDate(releasedAt) != nil else {
                throw UpdateError.invalidManifest("版本、系统要求、发布日期或更新说明无效")
            }
            guard size > 0, size <= maximumPackageSize,
                  sha256.count == 64, sha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
                throw UpdateError.invalidManifest("安装包大小或 SHA256 无效")
            }
            return self
        }

        var releaseDate: Date? { Self.parseDate(releasedAt) }
        var isSupportedByCurrentOS: Bool { Self.isSupportedOS(minimumOSVersion) }

        static func parseDate(_ value: String) -> Date? {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: value) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: value)
        }

        static func isValidOSVersion(_ value: String) -> Bool {
            let components = value.split(separator: ".", omittingEmptySubsequences: false)
            guard (2...3).contains(components.count),
                  components.allSatisfy({ Int($0).map { $0 >= 0 } == true }) else { return false }
            return true
        }

        static func isSupportedOS(_ value: String) -> Bool {
            guard isValidOSVersion(value) else { return false }
            let required = value.split(separator: ".").compactMap { Int($0) }
            let current = ProcessInfo.processInfo.operatingSystemVersion
            for (actual, minimum) in zip([current.majorVersion, current.minorVersion, current.patchVersion], required) {
                if actual != minimum { return actual > minimum }
            }
            return true
        }

        static func buildNumber(_ bundle: Bundle = .main) -> Int {
            Int(bundle.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
        }
    }

    enum UpdateError: LocalizedError {
        case invalidResponse
        case invalidManifest(String)
        case network(String)
        case verification(String)
        case prerequisites([String])
        case install(String)

        var errorDescription: String? {
            switch self {
            case .invalidResponse: return "更新服务器返回了无效响应。"
            case .invalidManifest(let message): return message
            case .network(let message): return "无法获取更新：\(message)"
            case .verification(let message): return "更新包校验失败：\(message)"
            case .prerequisites(let items): return "缺少安装条件：\(items.joined(separator: "、"))"
            case .install(let message): return "安装失败：\(message)"
            }
        }
    }

    static func fetchRelease(channel: Channel = .stable) async throws -> Release {
        let manifestURL = channel.manifestURL
        let session = secureSession()
        var request = URLRequest(url: manifestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.setValue("TreeNB", forHTTPHeaderField: "User-Agent")
        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw UpdateError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              http.url?.host?.lowercased() == manifestURL.host?.lowercased() else {
            throw UpdateError.invalidResponse
        }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                guard data.count <= maximumManifestSize else {
                    throw UpdateError.invalidManifest("更新清单过大")
                }
            }
        } catch let error as UpdateError {
            throw error
        } catch {
            throw UpdateError.network(error.localizedDescription)
        }
        do {
            return try JSONDecoder().decode(Release.self, from: data).validated(expectedChannel: channel)
        } catch let error as UpdateError {
            throw error
        } catch {
            throw UpdateError.invalidManifest("无法读取更新清单：\(error.localizedDescription)")
        }
    }

    static func download(_ release: Release, progress: @escaping (Double) -> Void) async throws -> URL {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("TreeNB-Update-\(UUID().uuidString).ipa")
        do {
            let session = secureSession()
            var request = URLRequest(url: release.downloadUrl, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            request.httpMethod = "GET"
            request.setValue("TreeNB", forHTTPHeaderField: "User-Agent")
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  http.url?.host?.lowercased() == release.downloadUrl.host?.lowercased() else {
                throw UpdateError.invalidResponse
            }
            guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
                throw UpdateError.network("无法创建临时文件")
            }
            let handle = try FileHandle(forWritingTo: destination)
            defer { try? handle.close() }

            var hash = SHA256()
            var buffer = Data()
            var received: Int64 = 0
            for try await byte in bytes {
                try Task.checkCancellation()
                received += 1
                guard received <= release.size else { throw UpdateError.verification("文件大小超过服务器声明") }
                buffer.append(byte)
                if buffer.count >= 262_144 {
                    hash.update(data: buffer)
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                    let value = Double(received) / Double(release.size)
                    await MainActor.run { progress(value) }
                }
            }
            hash.update(data: buffer)
            try handle.write(contentsOf: buffer)
            try handle.synchronize()
            guard received == release.size else {
                throw UpdateError.verification("文件大小不完整（\(received) / \(release.size) 字节）")
            }
            let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
            guard digest == release.sha256 else {
                throw UpdateError.verification("SHA256 不匹配")
            }
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            if let updateError = error as? UpdateError { throw updateError }
            if error is CancellationError { throw error }
            throw UpdateError.network(error.localizedDescription)
        }
    }

    static func validatePackage(at url: URL, release: Release) async throws {
        try await Task.detached(priority: .userInitiated) {
            try validatePackageSynchronously(at: url, release: release)
        }.value
    }

    private static func validatePackageSynchronously(at url: URL, release: Release) throws {
        let expectedEntryCount = try validateArchiveDirectory(at: url)
        let archive = try ZIPFoundation.Archive(url: url, accessMode: .read)
        let entries = Array(archive)
        guard !entries.isEmpty, entries.count == expectedEntryCount else {
            throw UpdateError.verification("安装包目录不完整")
        }
        let package = try packageEntries(entries, maximumCompressedSize: release.size)
        let prefix = "Payload/\(package.appName)"
        let executable = try validatePackageInfo(archive, entriesByPath: package.entriesByPath, prefix: prefix, release: release)
        guard let executableEntry = package.entriesByPath["\(prefix)/\(executable)"],
              executableEntry.type == .file,
              executableEntry.uncompressedSize <= UInt64(maximumExecutableSize) else {
            throw UpdateError.verification("安装包缺少主程序或主程序过大")
        }
        let executableData = try readEntry(archive, executableEntry)
        guard executableData.count >= 8 else { throw UpdateError.verification("主程序无效") }
        let magic = executableData.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let cpu = executableData.dropFirst(4).prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        guard magic == 0xfeedfacf, cpu == 0x0100000c else {
            throw UpdateError.verification("主程序不是 arm64 Mach-O")
        }
    }

    private static func packageEntries(
        _ entries: [Entry],
        maximumCompressedSize: Int64
    ) throws -> (appName: String, entriesByPath: [String: Entry]) {
        var paths = Set<String>()
        var entriesByPath = [String: Entry]()
        var apps = Set<String>()
        var expandedSize: UInt64 = 0
        for entry in entries {
            try Task.checkCancellation()
            guard entry.compressedSize <= UInt64(maximumCompressedSize),
                  entry.uncompressedSize <= UInt64(maximumExpandedSize),
                  entry.uncompressedSize <= UInt64(maximumExpandedSize) - expandedSize,
                  isSafeEntry(entry) else {
                throw UpdateError.verification("安装包包含不安全路径、链接或异常大小")
            }
            expandedSize += entry.uncompressedSize
            let path = normalizedPath(entry.path)
            guard paths.insert(path).inserted else {
                throw UpdateError.verification("安装包包含重复路径")
            }
            entriesByPath[path] = entry
            let components = path.split(separator: "/").map(String.init)
            if components.count >= 2, components[0] == "Payload", components[1].hasSuffix(".app") {
                apps.insert(components[1])
            }
        }
        guard apps.count == 1, let appName = apps.first else {
            throw UpdateError.verification("安装包必须恰好包含一个 Payload/*.app")
        }
        return (appName, entriesByPath)
    }

    private static func validatePackageInfo(
        _ archive: ZIPFoundation.Archive,
        entriesByPath: [String: Entry],
        prefix: String,
        release: Release
    ) throws -> String {
        guard let infoEntry = entriesByPath["\(prefix)/Info.plist"],
              infoEntry.type == .file,
              infoEntry.uncompressedSize <= 2_097_152 else {
            throw UpdateError.verification("安装包缺少 Info.plist 或该文件过大")
        }
        let infoData = try readEntry(archive, infoEntry)
        guard infoData.count <= 2_097_152,
              let info = try PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any] else {
            throw UpdateError.verification("Info.plist 无效")
        }
        guard info["CFBundleIdentifier"] as? String == Bundle.Info.appbundleIdentifier,
              info["CFBundleVersion"] as? String == release.build,
              info["CFBundleShortVersionString"] as? String == release.systemVersion,
              info["MinimumOSVersion"] as? String == release.minimumOSVersion,
              let executable = info["CFBundleExecutable"] as? String,
              !executable.isEmpty, !executable.contains("/"), !executable.contains("\\"),
              executable != ".", executable != ".." else {
            throw UpdateError.verification("安装包标识、构建号、系统要求或可执行文件名不匹配")
        }
        return executable
    }

    static func validateArchiveDirectory(at url: URL) throws -> Int {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22, fileSize <= maximumPackageSize else {
            throw UpdateError.verification("安装包文件大小无效")
        }
        let searchSize = Int(min(fileSize, 65_557))
        let searchOffset = fileSize - UInt64(searchSize)
        try handle.seek(toOffset: searchOffset)
        guard let searchData = try handle.read(upToCount: searchSize), searchData.count == searchSize else {
            throw UpdateError.verification("无法读取安装包目录")
        }

        func uint16(_ data: Data, _ offset: Int) -> UInt16 {
            UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        }

        func uint32(_ data: Data, _ offset: Int) -> UInt32 {
            UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8) |
            (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
        }

        var eocdOffset: Int?
        for index in stride(from: searchData.count - 22, through: 0, by: -1) {
            guard uint32(searchData, index) == 0x06054b50 else { continue }
            let commentLength = Int(uint16(searchData, index + 20))
            if index + 22 + commentLength == searchData.count {
                eocdOffset = index
                break
            }
        }
        guard let eocd = eocdOffset,
              uint16(searchData, eocd + 4) == 0, uint16(searchData, eocd + 6) == 0,
              uint16(searchData, eocd + 8) == uint16(searchData, eocd + 10) else {
            throw UpdateError.verification("安装包不是有效的单卷 ZIP")
        }
        let entryCount = Int(uint16(searchData, eocd + 10))
        let directorySize = UInt64(uint32(searchData, eocd + 12))
        let directoryOffset = UInt64(uint32(searchData, eocd + 16))
        let eocdFileOffset = searchOffset + UInt64(eocd)
        guard entryCount > 0, entryCount <= maximumArchiveEntries,
              directorySize <= UInt64(maximumCentralDirectorySize),
              directorySize >= UInt64(entryCount) * 46,
              directoryOffset <= eocdFileOffset,
              directorySize <= eocdFileOffset - directoryOffset else {
            throw UpdateError.verification("安装包目录过大、越界或为空")
        }
        return entryCount
    }

    static func secureSession() -> URLSession {
        URLSession(configuration: .ephemeral, delegate: SecureRedirectDelegate(), delegateQueue: nil)
    }

    static func readEntry(_ archive: ZIPFoundation.Archive, _ entry: Entry) throws -> Data {
        var data = Data()
        _ = try archive.extract(entry) { chunk in
            data.append(chunk)
        }
        return data
    }

    static func isSafeEntry(_ entry: Entry) -> Bool {
        let name = entry.path
        guard entry.type != .symlink,
              !name.contains("\\"), !name.contains("\0"), !name.hasPrefix("/") else { return false }
        return !name.split(separator: "/").contains("..")
    }

    static func normalizedPath(_ name: String) -> String {
        name.split(separator: "/").filter { !$0.isEmpty && $0 != "." }.joined(separator: "/")
    }
}

@MainActor
final class TNBAppUpdateStore: ObservableObject {
    enum Phase: Equatable {
        case idle, checking, available, current, downloading, verifying, installing, completed, failed
    }

    @Published var channel: TNBAppUpdate.Channel = .stable {
        didSet {
            // 切换通道后清空上一通道结果，强制重新检查，避免看到错通道的版本。
            guard oldValue != channel else { return }
            phase = .idle
            release = nil
            progress = nil
            lastChecked = nil
            message = "已切换到\(channel.title)，正在检查…"
            Task { await check() }
        }
    }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var release: TNBAppUpdate.Release?
    @Published private(set) var message = "点击检查更新，只读取 TreeNB 官方更新清单。"
    @Published private(set) var progress: Double?
    @Published private(set) var lastChecked: Date?

    var isBusy: Bool {
        [.checking, .downloading, .verifying, .installing].contains(phase)
    }

    var currentBuild: Int { TNBAppUpdate.Release.buildNumber() }

    func check() async {
        guard !isBusy else { return }
        phase = .checking
        message = "正在检查官方更新服务…"
        progress = nil
        do {
            let release = try await TNBAppUpdate.fetchRelease(channel: channel)
            self.release = release
            lastChecked = Date()
            if release.build == String(currentBuild) {
                phase = .current
                message = "当前已是最新\(channel.title)（\(release.version)，构建 \(release.build)）"
            } else if let serverBuild = Int(release.build), serverBuild > currentBuild {
                if release.isSupportedByCurrentOS {
                    phase = .available
                    message = "发现新版本 \(release.version)，构建 \(release.build)"
                } else {
                    phase = .failed
                    message = "此更新需要 iOS \(release.minimumOSVersion) 或更高，当前系统不支持。已隐藏安装按钮。"
                }
            } else {
                phase = .current
                message = "当前版本不低于服务器\(channel.title)，已阻止降级安装。"
            }
        } catch is CancellationError {
            phase = .idle
            message = "已取消检查。"
        } catch {
            phase = .failed
            message = error.localizedDescription
        }
    }

    func downloadAndInstall() async {
        guard !isBusy, let release, phase == .available else { return }
        let missing = TNBInstallEngine.shared.missingPrerequisites()
        guard missing.isEmpty else {
            phase = .failed
            message = TNBAppUpdate.UpdateError.prerequisites(missing).localizedDescription
            return
        }
        phase = .downloading
        progress = 0
        message = "正在下载并核对 SHA256…"
        var downloadedURL: URL?
        defer {
            if let downloadedURL { try? FileManager.default.removeItem(at: downloadedURL) }
        }
        do {
            let url = try await TNBAppUpdate.download(release) { value in
                Task { @MainActor in self.progress = value }
            }
            downloadedURL = url
            phase = .verifying
            progress = nil
            message = "下载完成，正在检查安装包结构…"
            try await TNBAppUpdate.validatePackage(at: url, release: release)
            phase = .installing
            message = "校验通过，正在签名并安装 TreeNB…"
            let presenter = Self.presentingViewController()
            let result = await TNBInstallEngine.shared.install(
                ipaURL: url,
                presentingViewController: presenter,
                isTreeNBSelfUpdate: true
            ) { event in
                Task { @MainActor in
                    self.message = event.message
                    if let value = event.progress { self.progress = value }
                }
            }
            switch result {
            case .success:
                phase = .completed
                message = "更新安装请求已完成。请重新打开 TreeNB，并在本页确认构建号。"
            case .failure(let error):
                phase = .failed
                message = error.localizedDescription
            }
        } catch is CancellationError {
            phase = .available
            message = "已取消下载。"
        } catch {
            phase = .failed
            message = error.localizedDescription
        }
    }

    private static func presentingViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
            ?? UIApplication.shared.connectedScenes.first as? UIWindowScene
        var root = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
        while let presented = root?.presentedViewController { root = presented }
        return root
    }
}

private final class SecureRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}