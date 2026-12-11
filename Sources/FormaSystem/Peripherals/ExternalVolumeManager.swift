import AppKit
import FormaCore
import Foundation

public enum ExternalVolumeManager {
    public struct RawVolumeCandidate: Sendable, Equatable {
        public let mountPath: String
        public let name: String
        public let uuidString: String?
        public let isInternal: Bool?
        public let isEjectable: Bool
        public let isRemovable: Bool
        public let isRootFileSystem: Bool
        public let isLocal: Bool
        public let totalBytes: UInt64?
        public let availableBytes: UInt64?
        public let fileSystemName: String?

        public init(
            mountPath: String,
            name: String,
            uuidString: String? = nil,
            isInternal: Bool?,
            isEjectable: Bool,
            isRemovable: Bool,
            isRootFileSystem: Bool,
            isLocal: Bool = true,
            totalBytes: UInt64? = nil,
            availableBytes: UInt64? = nil,
            fileSystemName: String? = nil
        ) {
            self.mountPath = mountPath
            self.name = name
            self.uuidString = uuidString
            self.isInternal = isInternal
            self.isEjectable = isEjectable
            self.isRemovable = isRemovable
            self.isRootFileSystem = isRootFileSystem
            self.isLocal = isLocal
            self.totalBytes = totalBytes
            self.availableBytes = availableBytes
            self.fileSystemName = fileSystemName
        }
    }

    /// Strictly excludes macOS internal APFS volumes, root `/`, `/System/*`, `/Library/*`, and Xcode `CoreDevice`/`CoreSimulator` virtual mounts.
    public static func filterExternalVolumes(_ candidates: [RawVolumeCandidate]) -> [ExternalVolumeInfo] {
        var results: [ExternalVolumeInfo] = []

        for item in candidates {
            guard shouldIncludeVolume(item) else { continue }
            let cleanName = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackName = URL(fileURLWithPath: item.mountPath).lastPathComponent
            let resolvedName = cleanName.isEmpty ? fallbackName : cleanName
            let resolvedID = item.uuidString ?? item.mountPath

            results.append(
                ExternalVolumeInfo(
                    id: resolvedID,
                    name: resolvedName,
                    mountPath: item.mountPath,
                    isEjectable: item.isEjectable || item.isRemovable || (item.isInternal == false),
                    totalBytes: item.totalBytes,
                    availableBytes: item.availableBytes,
                    fileSystemName: item.fileSystemName,
                    isRemovable: item.isRemovable
                )
            )
        }

        return results.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    public static func shouldIncludeVolume(_ item: RawVolumeCandidate) -> Bool {
        if item.isRootFileSystem {
            return false
        }
        let rawPath = item.mountPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if rawPath.isEmpty || rawPath == "/" {
            return false
        }
        let path = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        if path.isEmpty || path == "/" || path == "/Volumes" {
            return false
        }
        let excludedPathPrefixes = [
            "/System/",
            "/Library/",
            "/private/",
            "/dev"
        ]
        if excludedPathPrefixes.contains(where: { path.hasPrefix($0) }) {
            return false
        }
        if path.contains("/Library/Developer/") || path.contains("/CoreSimulator/") || path.contains("/CoreDevice/") {
            return false
        }
        guard path.hasPrefix("/Volumes/") else {
            return false
        }
        if item.isInternal == true && !item.isEjectable && !item.isRemovable {
            return false
        }
        return item.isEjectable || item.isRemovable || item.isInternal == false
    }

    public static func listLiveExternalVolumes() -> [ExternalVolumeInfo] {
        let keys: [URLResourceKey] = [
            .volumeLocalizedNameKey,
            .volumeNameKey,
            .volumeUUIDStringKey,
            .volumeIsInternalKey,
            .volumeIsEjectableKey,
            .volumeIsRemovableKey,
            .volumeIsRootFileSystemKey,
            .volumeIsLocalKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeLocalizedFormatDescriptionKey
        ]

        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else {
            return []
        }

        var candidates: [RawVolumeCandidate] = []
        candidates.reserveCapacity(urls.count)

        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                continue
            }
            let name = values.volumeLocalizedName ?? values.volumeName ?? url.lastPathComponent
            let total = values.volumeTotalCapacity.flatMap { $0 > 0 ? UInt64($0) : nil }
            let availImportant = values.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? UInt64($0) : nil }
            let availStandard = values.volumeAvailableCapacity.flatMap { $0 >= 0 ? UInt64($0) : nil }

            candidates.append(
                RawVolumeCandidate(
                    mountPath: url.path,
                    name: name,
                    uuidString: values.volumeUUIDString,
                    isInternal: values.volumeIsInternal,
                    isEjectable: values.volumeIsEjectable ?? false,
                    isRemovable: values.volumeIsRemovable ?? false,
                    isRootFileSystem: values.volumeIsRootFileSystem ?? false,
                    isLocal: values.volumeIsLocal ?? true,
                    totalBytes: total,
                    availableBytes: availImportant ?? availStandard,
                    fileSystemName: values.volumeLocalizedFormatDescription
                )
            )
        }

        return filterExternalVolumes(candidates)
    }

    public static func validatedEjectURL(for mountPath: String) throws -> URL {
        let trimmed = mountPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FormaError.invalidParameter("拒绝推出空挂载路径")
        }

        let resolvedURL = URL(fileURLWithPath: trimmed)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let resolvedPath = resolvedURL.path

        let canonicalVolumesRoot = URL(fileURLWithPath: "/Volumes")
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
        let requiredPrefix = canonicalVolumesRoot.hasSuffix("/")
            ? canonicalVolumesRoot
            : (canonicalVolumesRoot + "/")

        guard resolvedPath != "/",
              resolvedPath != canonicalVolumesRoot,
              resolvedPath.hasPrefix(requiredPrefix)
        else {
            throw FormaError.invalidParameter("拒绝推出非外接挂载路径：\(mountPath)")
        }

        return resolvedURL
    }

    public static func ejectLiveVolume(mountPath: String) throws {
        let url = try validatedEjectURL(for: mountPath)
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
        } catch let nsError as NSError {
            throw FormaError.hardwareIOFailed(
                component: "VolumeEject",
                code: Int32(clamping: nsError.code),
                message: nsError.localizedDescription
            )
        }
    }
}
