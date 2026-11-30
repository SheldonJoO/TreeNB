import Foundation
import ZIPFoundation
import SideSign

enum TNBIPAPreflight {
    struct Report: Sendable {
        let bundleIdentifier: String
        let displayName: String
        let version: String
        let build: String
        let minimumOSVersion: String
        let executable: String
        let entitlementKeys: [String]
        let extensionNames: [String]
        let urlSchemes: [String]
        let warnings: [String]
    }

    enum Failure: LocalizedError {
        case invalid(String)
        case unsupportedOS(required: String, current: String)
        case unsupportedArchitecture

        var errorDescription: String? {
            switch self {
            case .invalid(let message):
                return "IPA 预检失败：\(message)"
            case .unsupportedOS(let required, let current):
                return "这个应用需要 iOS \(required) 或更高版本，当前设备是 iOS \(current)。"
            case .unsupportedArchitecture:
                return "这个 IPA 不包含可在 iPhone 上运行的 arm64 主程序，可能只是模拟器包或架构不符。"
            }
        }
    }

    private static let maximumInfoSize = 2_097_152
    private static let maximumProfileSize = 2_097_152

    static func inspect(at url: URL) async throws -> Report {
        try await Task.detached(priority: .userInitiated) {
            try inspectSynchronously(at: url)
        }.value
    }

    private static func inspectSynchronously(at url: URL) throws -> Report {
        let expectedEntryCount: Int
        do {
            expectedEntryCount = try TNBAppUpdate.validateArchiveDirectory(at: url)
        } catch let error as TNBAppUpdate.UpdateError {
            if case .verification(let message) = error {
                throw Failure.invalid(message)
            }
            throw Failure.invalid(error.localizedDescription)
        } catch {
            throw Failure.invalid(error.localizedDescription)
        }

        let archive = try ZIPFoundation.Archive(url: url, accessMode: .read)
        let entries = Array(archive)
        guard !entries.isEmpty, entries.count == expectedEntryCount else {
            throw Failure.invalid("安装包目录不完整")
        }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        let package = try indexPackage(entries, maximumCompressedSize: max(fileSize, 0))
        let prefix = "Payload/\(package.appName)"
        let info = try readInfo(archive, entriesByPath: package.entriesByPath, prefix: prefix)

        guard let bundleIdentifier = nonEmptyString(info["CFBundleIdentifier"]),
              bundleIdentifier.count <= 255,
              bundleIdentifier.split(separator: ".").count >= 2,
              bundleIdentifier.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else {
            throw Failure.invalid("CFBundleIdentifier 缺失或格式无效")
        }
        guard let executable = nonEmptyString(info["CFBundleExecutable"]),
              !executable.contains("/"), !executable.contains("\\"), executable != ".", executable != ".." else {
            throw Failure.invalid("CFBundleExecutable 缺失或格式无效")
        }
        guard let executableEntry = package.entriesByPath["\(prefix)/\(executable)"],
              executableEntry.type == .file,
              executableEntry.uncompressedSize <= UInt64(TNBAppUpdate.maximumExecutableSize) else {
            throw Failure.invalid("应用缺少主程序或主程序过大")
        }

        let executableData = try readEntry(
            archive,
            path: "\(prefix)/\(executable)",
            entries: package.entriesByPath,
            maximumSize: TNBAppUpdate.maximumExecutableSize
        )
        let machO = try inspectMachO(executableData)
        guard machO.hasDeviceARM64 else {
            throw Failure.unsupportedArchitecture
        }

        let minimumOSVersion = nonEmptyString(info["MinimumOSVersion"]) ?? "15.0"
        guard TNBAppUpdate.Release.isValidOSVersion(minimumOSVersion) else {
            throw Failure.invalid("MinimumOSVersion 格式无效")
        }
        guard TNBAppUpdate.Release.isSupportedOS(minimumOSVersion) else {
            let current = ProcessInfo.processInfo.operatingSystemVersion
            throw Failure.unsupportedOS(
                required: minimumOSVersion,
                current: "\(current.majorVersion).\(current.minorVersion).\(current.patchVersion)"
            )
        }

        var warnings = [String]()
        if info["MinimumOSVersion"] == nil {
            warnings.append("Info.plist 未声明 MinimumOSVersion，已按 iOS 15.0 检查。")
        }

        let extensionNames = try validateExtensions(archive, entriesByPath: package.entriesByPath, prefix: prefix)
        if !extensionNames.isEmpty {
            warnings.append("检测到 \(extensionNames.count) 个 App Extension，签名时会一并处理。")
        }

        var entitlementKeys = [String]()
        if let profileEntry = package.entriesByPath["\(prefix)/embedded.mobileprovision"] {
            guard profileEntry.type == .file,
                  profileEntry.uncompressedSize <= UInt64(maximumProfileSize) else {
                throw Failure.invalid("embedded.mobileprovision 过大或类型无效")
            }
            let profileData = try readEntry(
                archive,
                path: "\(prefix)/embedded.mobileprovision",
                entries: package.entriesByPath,
                maximumSize: maximumProfileSize
            )
            if let profile = try? ProvisioningProfile(data: profileData) {
                entitlementKeys = profile.entitlements.keys.sorted()
            } else {
                warnings.append("原有描述文件无法解析，将按当前账号重新申请签名权限。")
            }
        } else {
            warnings.append("IPA 不含原有描述文件，将按当前账号重新申请签名权限。")
        }

        let displayName = nonEmptyString(info["CFBundleDisplayName"])
            ?? nonEmptyString(info["CFBundleName"])
            ?? package.appName
        let version = nonEmptyString(info["CFBundleShortVersionString"]) ?? "未知"
        let build = nonEmptyString(info["CFBundleVersion"]) ?? "未知"
        let urlSchemes = (info["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { type in
            (type["CFBundleURLSchemes"] as? [String]) ?? []
        }.filter { !$0.isEmpty }.sorted()

        return Report(
            bundleIdentifier: bundleIdentifier,
            displayName: displayName,
            version: version,
            build: build,
            minimumOSVersion: minimumOSVersion,
            executable: executable,
            entitlementKeys: entitlementKeys,
            extensionNames: extensionNames,
            urlSchemes: urlSchemes,
            warnings: warnings
        )
    }

    private static func indexPackage(
        _ entries: [Entry],
        maximumCompressedSize: Int64
    ) throws -> (appName: String, entriesByPath: [String: Entry]) {
        var paths = Set<String>()
        var entriesByPath = [String: Entry]()
        var appNames = Set<String>()
        var expandedSize: UInt64 = 0
        for entry in entries {
            guard entry.compressedSize <= UInt64(maximumCompressedSize),
                  entry.uncompressedSize <= UInt64(TNBAppUpdate.maximumExpandedSize),
                  entry.uncompressedSize <= UInt64(TNBAppUpdate.maximumExpandedSize) - expandedSize,
                  TNBAppUpdate.isSafeEntry(entry) else {
                throw Failure.invalid("安装包包含不安全路径、链接或异常大小")
            }
            expandedSize += entry.uncompressedSize
            let path = TNBAppUpdate.normalizedPath(entry.path)
            guard paths.insert(path).inserted else {
                throw Failure.invalid("安装包包含重复路径")
            }
            entriesByPath[path] = entry
            let components = path.split(separator: "/").map(String.init)
            if components.count >= 2, components[0] == "Payload", components[1].hasSuffix(".app") {
                appNames.insert(components[1])
            }
        }
        guard appNames.count == 1, let appName = appNames.first else {
            throw Failure.invalid("安装包必须恰好包含一个 Payload/*.app")
        }
        return (appName, entriesByPath)
    }

    private static func readInfo(
        _ archive: ZIPFoundation.Archive,
        entriesByPath: [String: Entry],
        prefix: String
    ) throws -> [String: Any] {
        guard let infoEntry = entriesByPath["\(prefix)/Info.plist"],
              infoEntry.type == .file,
              infoEntry.uncompressedSize <= UInt64(maximumInfoSize) else {
            throw Failure.invalid("应用缺少 Info.plist 或该文件过大")
        }
        let data = try readEntry(
            archive,
            path: "\(prefix)/Info.plist",
            entries: entriesByPath,
            maximumSize: maximumInfoSize
        )
        guard let info = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw Failure.invalid("Info.plist 格式无效")
        }
        return info
    }

    private static func validateExtensions(
        _ archive: ZIPFoundation.Archive,
        entriesByPath: [String: Entry],
        prefix: String
    ) throws -> [String] {
        let extensionNames = entriesByPath.keys.compactMap { path -> String? in
            guard path.hasPrefix("\(prefix)/PlugIns/") else { return nil }
            let relative = String(path.dropFirst(prefix.count + "/PlugIns/".count))
            guard let name = relative.split(separator: "/").first,
                  name.hasSuffix(".appex"),
                  path.hasSuffix("/Info.plist") else { return nil }
            return String(name)
        }.sorted()
        for extensionName in extensionNames {
            guard let entry = entriesByPath["\(prefix)/PlugIns/\(extensionName)/Info.plist"],
                  entry.type == .file,
                  entry.uncompressedSize <= UInt64(maximumInfoSize) else {
                throw Failure.invalid("扩展 \(extensionName) 缺少 Info.plist 或该文件过大")
            }
            let data = try readEntry(
                archive,
                path: "\(prefix)/PlugIns/\(extensionName)/Info.plist",
                entries: entriesByPath,
                maximumSize: maximumInfoSize
            )
            guard let info = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  nonEmptyString(info["CFBundleIdentifier"]) != nil else {
                throw Failure.invalid("扩展 \(extensionName) 的 Info.plist 无效")
            }
        }
        return extensionNames
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func readEntry(
        _ archive: ZIPFoundation.Archive,
        path: String,
        entries: [String: Entry],
        maximumSize: Int
    ) throws -> Data {
        guard let entry = entries[path], entry.type == .file,
              entry.uncompressedSize <= UInt64(maximumSize) else {
            throw Failure.invalid("安装包条目无效或过大")
        }
        var data = Data()
        _ = try archive.extract(entry) { chunk in
            data.append(chunk)
            guard data.count <= maximumSize else {
                throw Failure.invalid("安装包条目解压后过大")
            }
        }
        return data
    }

    private struct MachOInfo {
        let hasDeviceARM64: Bool
    }

    private static func inspectMachO(_ data: Data) throws -> MachOInfo {
        guard data.count >= 8 else { throw Failure.invalid("主程序不是有效的 Mach-O") }
        let bigMagic = uint32(data, 0, littleEndian: false)
        if bigMagic == 0xcafebabe || bigMagic == 0xcafebabf {
            let is64 = bigMagic == 0xcafebabf
            let architectureCount = uint32(data, 4, littleEndian: false) ?? 0
            guard architectureCount > 0, architectureCount <= 32 else {
                throw Failure.invalid("主程序的通用二进制结构无效")
            }
            let entrySize = is64 ? 32 : 20
            let tableSize = 8 + Int(architectureCount) * entrySize
            guard tableSize <= data.count else { throw Failure.invalid("主程序的通用二进制目录越界") }

            var hasDeviceARM64 = false
            for index in 0..<Int(architectureCount) {
                let offset = 8 + index * entrySize
                let cpu = uint32(data, offset, littleEndian: false) ?? 0
                let sliceOffset: UInt64
                let sliceSize: UInt64
                if is64 {
                    sliceOffset = uint64(data, offset + 8, littleEndian: false) ?? 0
                    sliceSize = uint64(data, offset + 16, littleEndian: false) ?? 0
                } else {
                    sliceOffset = UInt64(uint32(data, offset + 8, littleEndian: false) ?? 0)
                    sliceSize = UInt64(uint32(data, offset + 12, littleEndian: false) ?? 0)
                }
                guard sliceOffset <= UInt64(data.count),
                      sliceSize <= UInt64(data.count) - sliceOffset,
                      let slice = inspectThinSlice(data, offset: Int(sliceOffset), size: Int(sliceSize)) else {
                    throw Failure.invalid("主程序的通用二进制切片越界")
                }
                if cpu == 0x0100000c, !slice.isSimulator {
                    hasDeviceARM64 = true
                }
            }
            return MachOInfo(hasDeviceARM64: hasDeviceARM64)
        }

        guard let slice = inspectThinSlice(data, offset: 0, size: data.count) else {
            throw Failure.invalid("主程序不是有效的 Mach-O")
        }
        return MachOInfo(hasDeviceARM64: slice.cpuType == 0x0100000c && !slice.isSimulator)
    }

    private struct ThinSlice {
        let cpuType: UInt32
        let isSimulator: Bool
    }

    private static func inspectThinSlice(_ data: Data, offset: Int, size: Int) -> ThinSlice? {
        guard offset >= 0, size >= 28, offset <= data.count, size <= data.count - offset else { return nil }
        let littleMagic = uint32(data, offset, littleEndian: true)
        let bigMagic = uint32(data, offset, littleEndian: false)
        let littleEndian: Bool
        let magic: UInt32
        if littleMagic == 0xfeedface || littleMagic == 0xfeedfacf {
            littleEndian = true
            magic = littleMagic ?? 0
        } else if bigMagic == 0xfeedface || bigMagic == 0xfeedfacf {
            littleEndian = false
            magic = bigMagic ?? 0
        } else {
            return nil
        }

        let is64 = magic == 0xfeedfacf
        let headerSize = is64 ? 32 : 28
        guard size >= headerSize,
              let cpuType = uint32(data, offset + 4, littleEndian: littleEndian),
              let commandCount = uint32(data, offset + 16, littleEndian: littleEndian),
              let commandsSize = uint32(data, offset + 20, littleEndian: littleEndian),
              UInt64(headerSize) + UInt64(commandsSize) <= UInt64(size) else {
            return nil
        }

        var commandOffset = offset + headerSize
        let commandsEnd = commandOffset + Int(commandsSize)
        var isSimulator = false
        for _ in 0..<commandCount {
            guard commandOffset + 8 <= commandsEnd,
                  let command = uint32(data, commandOffset, littleEndian: littleEndian),
                  let commandSize = uint32(data, commandOffset + 4, littleEndian: littleEndian),
                  commandSize >= 8, commandOffset + Int(commandSize) <= commandsEnd else {
                return nil
            }
            if command == 0x00000032, commandSize >= 12,
               let platform = uint32(data, commandOffset + 8, littleEndian: littleEndian) {
                isSimulator = platform == 7
            }
            commandOffset += Int(commandSize)
        }
        return ThinSlice(cpuType: cpuType, isSimulator: isSimulator)
    }

    private static func uint32(_ data: Data, _ offset: Int, littleEndian: Bool) -> UInt32? {
        guard offset >= 0, offset <= data.count - 4 else { return nil }
        let value = data.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
        }
        return littleEndian ? value : value.byteSwapped
    }

    private static func uint64(_ data: Data, _ offset: Int, littleEndian: Bool) -> UInt64? {
        guard offset >= 0, offset <= data.count - 8 else { return nil }
        let value = data.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
        }
        return littleEndian ? value : value.byteSwapped
    }
}
