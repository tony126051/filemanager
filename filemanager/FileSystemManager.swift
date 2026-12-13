//
//  FileSystemManager.swift
//  filemanager
//

import AppKit
import DiskArbitration
import Foundation

public struct VolumeInfo: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let name: String
    public let totalBytes: Int64
    public let freeBytes: Int64
    public let isRemovable: Bool
    public let isRoot: Bool
    public let isSDCard: Bool
    public let isEjectable: Bool
    
    public init(
        url: URL,
        name: String,
        totalBytes: Int64,
        freeBytes: Int64,
        isRemovable: Bool,
        isRoot: Bool,
        isSDCard: Bool = false,
        isEjectable: Bool = false
    ) {
        self.url = url
        self.name = name
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.isRemovable = isRemovable
        self.isRoot = isRoot
        self.isSDCard = isSDCard
        self.isEjectable = isEjectable
    }
    
    public var usedBytes: Int64 {
        max(0, totalBytes - freeBytes)
    }
    
    public var freePercentage: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(freeBytes) / Double(totalBytes)
    }
    
    @MainActor
    private static let volumeByteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB, .useTB]
        formatter.countStyle = .file
        return formatter
    }()
    
    @MainActor
    public var formattedDescription: String {
        let freeStr = Self.volumeByteFormatter.string(fromByteCount: freeBytes)
        let totalStr = Self.volumeByteFormatter.string(fromByteCount: totalBytes)
        return LocalizationManager.shared.tr("volume_free_description", freeStr, totalStr)
    }
}

public final class FileSystemManager: Sendable {
    public static let shared = FileSystemManager()
    
    private init() {}
    
    private struct StatFSInfo {
        let mountPath: String
        let bsdName: String
        let fsType: String
        let totalBytes: Int64
        let freeBytes: Int64
    }
    
    private struct DADiskMetadata {
        var volumePath: URL?
        var volumeName: String?
        var mediaSize: Int64?
        var isRemovable: Bool?
        var isEjectable: Bool?
        var isInternal: Bool?
        var isSDCard: Bool = false
        var isMountable: Bool = false
        var isLeaf: Bool = false
        var volumeKind: String?
    }
    
    private nonisolated static let hiddenSystemVolumeNames: Set<String> = [
        "recovery",
        "preboot",
        "vm",
        "update",
        "xart",
        "xarts",
        "iscpreboot",
        "hardware",
        "efi",
        "com.apple.timemachine.localsnapshots",
        ".timemachine"
    ]
    
    /// Returns true if the URL/name represents an internal macOS system volume that should not appear in the sidebar.
    public nonisolated static func isSystemHiddenVolume(url: URL, name: String) -> Bool {
        let path = url.standardizedFileURL.path
        if path == "/" {
            return false
        }
        
        if path.hasPrefix("/System/Volumes/") ||
            path.hasPrefix("/private/") ||
            path.hasPrefix("/Library/Developer/") ||
            path.hasPrefix("/dev") ||
            path.hasPrefix("/Users/") {
            return true
        }
        
        guard path.hasPrefix("/Volumes/") else {
            return true
        }
        
        let candidateName = name.isEmpty ? url.lastPathComponent : name
        let lowerName = candidateName.lowercased()
        let lowerLast = url.lastPathComponent.lowercased()
        
        if hiddenSystemVolumeNames.contains(lowerName) || hiddenSystemVolumeNames.contains(lowerLast) {
            return true
        }
        if lowerName.hasPrefix("com.apple.timemachine") || lowerLast.hasPrefix("com.apple.timemachine") {
            return true
        }
        return false
    }
    
    /// Loads children for a given directory URL synchronously (uses prefetched URLResourceValues to avoid extra syscalls).
    public func contents(of directoryURL: URL, showHidden: Bool = false) -> [FileItem] {
        let folderLabel = LocalizationManager.shared.tr("folder")
        let fileLabel = LocalizationManager.shared.tr("file")
        return Self.loadContentsOffMain(
            of: directoryURL,
            showHidden: showHidden,
            folderLabel: folderLabel,
            fileLabel: fileLabel
        )
    }
    
    /// Loads children for a given directory URL on a background thread without blocking the UI.
    public func contentsAsync(of directoryURL: URL, showHidden: Bool = false) async -> [FileItem] {
        let folderLabel = LocalizationManager.shared.tr("folder")
        let fileLabel = LocalizationManager.shared.tr("file")
        return await Task.detached(priority: .userInitiated) {
            Self.loadContentsOffMain(
                of: directoryURL,
                showHidden: showHidden,
                folderLabel: folderLabel,
                fileLabel: fileLabel
            )
        }.value
    }
    
    private nonisolated static func loadContentsOffMain(
        of directoryURL: URL,
        showHidden: Bool,
        folderLabel: String,
        fileLabel: String
    ) -> [FileItem] {
        let fileManager = FileManager()
        let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
        let prefetchKeys = FileItem.directoryPrefetchKeys
        let prefetchKeySet = Set(prefetchKeys)
        var items: [FileItem]
        
        do {
            let urls = try fileManager.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: prefetchKeys,
                options: options
            )
            items = urls.map { url in
                let values = try? url.resourceValues(forKeys: prefetchKeySet)
                return FileItem(
                    url: url,
                    prefetchedValues: values,
                    folderLabel: folderLabel,
                    fileLabel: fileLabel
                )
            }
        } catch {
            // Fallback to contentsOfDirectory(atPath:) for FSKit / FAT32 / exFAT volumes where resource key prefetch may fail
            if let names = try? fileManager.contentsOfDirectory(atPath: directoryURL.path) {
                let filteredNames = showHidden ? names : names.filter { !$0.hasPrefix(".") }
                items = filteredNames.map { name in
                    FileItem(
                        url: directoryURL.appendingPathComponent(name),
                        prefetchedValues: nil,
                        folderLabel: folderLabel,
                        fileLabel: fileLabel
                    )
                }
            } else {
                print("Failed to load contents of \(directoryURL.path): \(error)")
                items = []
            }
        }
        
        if directoryURL.standardizedFileURL.path == "/" {
            var seenPaths = Set(items.map { $0.url.standardizedFileURL.path })
            for vol in Self.scanMountedVolumesOffMain() where !vol.isRoot {
                let volPath = vol.url.standardizedFileURL.path
                if !seenPaths.contains(volPath) {
                    seenPaths.insert(volPath)
                    items.append(FileItem(
                        url: vol.url,
                        prefetchedValues: nil,
                        folderLabel: folderLabel,
                        fileLabel: fileLabel
                    ))
                }
            }
        }
        
        return items
    }
    
    /// Returns mounted local volumes (disks), including SD cards and removable drives that macOS may hide from skipHiddenVolumes.
    public func getMountedVolumes(autoMountRemovable: Bool = true) -> [VolumeInfo] {
        Self.scanMountedVolumesOffMain()
    }
    
    /// Returns mounted local volumes on a background thread without blocking the UI.
    public func getMountedVolumesAsync() async -> [VolumeInfo] {
        await Task.detached(priority: .userInitiated) {
            Self.scanMountedVolumesOffMain()
        }.value
    }
    
    private nonisolated static func scanMountedVolumesOffMain() -> [VolumeInfo] {
        let fileManager = FileManager()
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeLocalizedNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeIsInternalKey,
            .volumeIsRootFileSystemKey
        ]
        
        var candidateURLsByPath: [String: URL] = [:]
        var statfsByPath: [String: StatFSInfo] = [:]
        var daByPath: [String: DADiskMetadata] = [:]
        var existingBSDNames = Set<String>()
        
        func addCandidate(_ rawURL: URL) {
            let normalized = normalizeVolumeURL(rawURL)
            let path = normalized.path
            guard !isSystemHiddenVolume(url: normalized, name: normalized.lastPathComponent) else {
                return
            }
            if candidateURLsByPath[path] == nil {
                candidateURLsByPath[path] = normalized
            }
        }
        
        // Source 1: Standard Cocoa mountedVolumeURLs (skipping hidden volumes)
        if let visibleURLs = fileManager.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) {
            for url in visibleURLs {
                addCandidate(url)
            }
        }
        
        // Source 2: All mountedVolumeURLs including hidden volumes (catches FAT32/exFAT SD cards marked UF_HIDDEN)
        if let allURLs = fileManager.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) {
            for url in allURLs {
                addCandidate(url)
            }
        }
        
        // Source 3: Kernel mount table via getfsstat
        for info in readStatFSMounts() {
            let url = normalizeVolumeURL(URL(fileURLWithPath: info.mountPath))
            statfsByPath[url.path] = info
            if info.bsdName.hasPrefix("/dev/disk") {
                existingBSDNames.insert(String(info.bsdName.dropFirst("/dev/".count)))
            }
            addCandidate(url)
        }
        
        // Source 4: DiskArbitration scan ONLY for actually existing /dev/disk* nodes (avoids 1,088 blind calls)
        if let devEntries = try? fileManager.contentsOfDirectory(atPath: "/dev") {
            for entry in devEntries where entry.hasPrefix("disk") {
                existingBSDNames.insert(entry)
            }
        }
        
        let daSession = DASessionCreate(kCFAllocatorDefault)
        if let session = daSession {
            for bsdName in existingBSDNames {
                guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsdName) else { continue }
                let meta = extractDADiskMetadata(for: disk)
                if let pathURL = meta.volumePath {
                    daByPath[pathURL.path] = meta
                    addCandidate(pathURL)
                }
            }
        }
        
        // Source 5: Direct /Volumes scan for mountpoints missed by Cocoa enumerator
        if let volumeEntries = try? fileManager.contentsOfDirectory(atPath: "/Volumes") {
            for entry in volumeEntries where !entry.hasPrefix(".") {
                let volURL = URL(fileURLWithPath: "/Volumes").appendingPathComponent(entry)
                var isDir: ObjCBool = false
                if fileManager.fileExists(atPath: volURL.path, isDirectory: &isDir), isDir.boolValue {
                    addCandidate(volURL)
                }
            }
        }
        
        var list: [VolumeInfo] = []
        for (path, url) in candidateURLsByPath {
            let values = try? url.resourceValues(forKeys: Set(keys))
            
            var daMeta = daByPath[path]
            if daMeta == nil, let session = daSession,
               let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL) {
                daMeta = extractDADiskMetadata(for: disk)
            }
            
            let isRoot = (path == "/") || (values?.volumeIsRootFileSystem ?? false)
            let resolvedName = resolveVolumeName(url: url, values: values, daMeta: daMeta, isRoot: isRoot)
            
            if isSystemHiddenVolume(url: url, name: resolvedName) {
                continue
            }
            
            let (totalBytes, freeBytes) = resolveVolumeCapacity(url: url, values: values, statInfo: statfsByPath[path], daMeta: daMeta)
            let isSDCard = daMeta?.isSDCard ?? false
            let isRemovable = (values?.volumeIsRemovable ?? false)
                || (daMeta?.isRemovable ?? false)
                || isSDCard
                || (!isRoot && path.hasPrefix("/Volumes/"))
            let isEjectable = (values?.volumeIsEjectable ?? false)
                || (daMeta?.isEjectable ?? false)
                || (!isRoot && isRemovable)
            
            list.append(VolumeInfo(
                url: url,
                name: resolvedName,
                totalBytes: totalBytes,
                freeBytes: freeBytes,
                isRemovable: isRemovable,
                isRoot: isRoot,
                isSDCard: isSDCard,
                isEjectable: isEjectable
            ))
        }
        
        return list.sorted { lhs, rhs in
            if lhs.isRoot != rhs.isRoot {
                return lhs.isRoot && !rhs.isRoot
            }
            if lhs.isSDCard != rhs.isSDCard {
                return lhs.isSDCard && !rhs.isSDCard
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
    
    /// Unmounts and ejects a removable volume (such as an SD card or external USB drive).
    public func ejectVolume(url: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
        }.value
    }
    
    // MARK: - Volume Discovery Helpers
    
    private nonisolated static func normalizeVolumeURL(_ url: URL) -> URL {
        let standardized = url.standardizedFileURL
        if standardized.path == "/" {
            return URL(fileURLWithPath: "/")
        }
        if standardized.path.hasPrefix("/Volumes/") {
            let resolved = standardized.resolvingSymlinksInPath().standardizedFileURL
            if resolved.path == "/" {
                return URL(fileURLWithPath: "/")
            }
        }
        return URL(fileURLWithPath: standardized.path)
    }
    
    private nonisolated static func readStatFSMounts() -> [StatFSInfo] {
        var count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        
        let capacity = Int(count) + 4
        var mounts = Array(repeating: statfs(), count: capacity)
        count = getfsstat(&mounts, Int32(MemoryLayout<statfs>.stride * capacity), MNT_NOWAIT)
        guard count > 0 else { return [] }
        
        var result: [StatFSInfo] = []
        result.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            var entry = mounts[i]
            let on = withUnsafePointer(to: &entry.f_mntonname) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            let from = withUnsafePointer(to: &entry.f_mntfromname) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            let fsType = withUnsafePointer(to: &entry.f_fstypename) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
            }
            let blockSize = Int64(entry.f_bsize)
            let total = Int64(entry.f_blocks) * blockSize
            let free = Int64(entry.f_bavail) * blockSize
            result.append(StatFSInfo(mountPath: on, bsdName: from, fsType: fsType, totalBytes: total, freeBytes: free))
        }
        return result
    }
    
    private nonisolated static func extractDADiskMetadata(for disk: DADisk) -> DADiskMetadata {
        let desc = (DADiskCopyDescription(disk) as? [String: Any]) ?? [:]
        var wholeDesc: [String: Any] = [:]
        if let whole = DADiskCopyWholeDisk(disk),
           let wDesc = DADiskCopyDescription(whole) as? [String: Any] {
            wholeDesc = wDesc
        }
        
        var meta = DADiskMetadata()
        if let volumeURL = desc[kDADiskDescriptionVolumePathKey as String] as? URL {
            meta.volumePath = normalizeVolumeURL(volumeURL)
        }
        meta.volumeName = desc[kDADiskDescriptionVolumeNameKey as String] as? String
        meta.volumeKind = desc[kDADiskDescriptionVolumeKindKey as String] as? String
        if let size = desc[kDADiskDescriptionMediaSizeKey as String] as? NSNumber {
            meta.mediaSize = size.int64Value
        }
        meta.isRemovable = (desc[kDADiskDescriptionMediaRemovableKey as String] as? Bool)
            ?? (wholeDesc[kDADiskDescriptionMediaRemovableKey as String] as? Bool)
        meta.isEjectable = (desc[kDADiskDescriptionMediaEjectableKey as String] as? Bool)
            ?? (wholeDesc[kDADiskDescriptionMediaEjectableKey as String] as? Bool)
        meta.isInternal = (desc[kDADiskDescriptionDeviceInternalKey as String] as? Bool)
            ?? (wholeDesc[kDADiskDescriptionDeviceInternalKey as String] as? Bool)
        meta.isMountable = (desc[kDADiskDescriptionVolumeMountableKey as String] as? Bool) ?? false
        meta.isLeaf = (desc[kDADiskDescriptionMediaLeafKey as String] as? Bool) ?? false
        meta.isSDCard = isSDCardDescription(desc) || isSDCardDescription(wholeDesc)
        return meta
    }
    
    private nonisolated static func isSDCardDescription(_ desc: [String: Any]) -> Bool {
        if let proto = desc[kDADiskDescriptionDeviceProtocolKey as String] as? String {
            let lower = proto.lowercased()
            if lower.contains("secure digital") || lower == "sd" || lower.contains("sd ") || lower.contains(" sd") || lower.contains("sdio") {
                return true
            }
        }
        let model = (desc[kDADiskDescriptionDeviceModelKey as String] as? String)?.lowercased() ?? ""
        let mediaName = (desc[kDADiskDescriptionMediaNameKey as String] as? String)?.lowercased() ?? ""
        let sdKeywords = ["sd card", "sdxc", "sdhc", "card reader", "sd reader", "secure digital"]
        for keyword in sdKeywords {
            if model.contains(keyword) || mediaName.contains(keyword) {
                return true
            }
        }
        return false
    }
    
    private nonisolated static func resolveVolumeName(url: URL, values: URLResourceValues?, daMeta: DADiskMetadata?, isRoot: Bool) -> String {
        if let localized = values?.volumeLocalizedName, !localized.isEmpty {
            return localized
        }
        if let name = values?.volumeName, !name.isEmpty {
            return name
        }
        if let daName = daMeta?.volumeName, !daName.isEmpty {
            return daName
        }
        if isRoot {
            return "Macintosh HD"
        }
        let last = url.lastPathComponent
        return last.isEmpty ? url.path : last
    }
    
    private nonisolated static func resolveVolumeCapacity(
        url: URL,
        values: URLResourceValues?,
        statInfo: StatFSInfo?,
        daMeta: DADiskMetadata?
    ) -> (Int64, Int64) {
        var total = Int64(values?.volumeTotalCapacity ?? 0)
        var free = Int64(values?.volumeAvailableCapacity ?? 0)
        if free <= 0, let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            free = important
        }
        
        if total <= 0 || free <= 0 {
            if let statInfo, statInfo.totalBytes > 0 {
                if total <= 0 { total = statInfo.totalBytes }
                if free <= 0 { free = statInfo.freeBytes }
            } else {
                var st = statfs()
                if statfs(url.path, &st) == 0 {
                    let blockSize = Int64(st.f_bsize)
                    let statTotal = Int64(st.f_blocks) * blockSize
                    let statFree = Int64(st.f_bavail) * blockSize
                    if total <= 0 { total = statTotal }
                    if free <= 0 { free = statFree }
                }
            }
        }
        
        if total <= 0, let fsAttrs = try? FileManager.default.attributesOfFileSystem(forPath: url.path) {
            if let sysSize = fsAttrs[.systemSize] as? NSNumber {
                total = sysSize.int64Value
            }
            if free <= 0, let sysFree = fsAttrs[.systemFreeSize] as? NSNumber {
                free = sysFree.int64Value
            }
        }
        
        if total <= 0, let daSize = daMeta?.mediaSize, daSize > 0 {
            total = daSize
        }
        
        return (max(0, total), max(0, free))
    }
    
    /// Create new folder.
    public func createFolder(in parentURL: URL, name: String = "新資料夾") throws -> URL {
        let fileManager = FileManager.default
        var folderName = name
        var targetURL = parentURL.appendingPathComponent(folderName)
        var counter = 2
        
        while fileManager.fileExists(atPath: targetURL.path) {
            folderName = "\(name) (\(counter))"
            targetURL = parentURL.appendingPathComponent(folderName)
            counter += 1
        }
        
        try fileManager.createDirectory(at: targetURL, withIntermediateDirectories: false)
        return targetURL
    }
    
    /// Create new file (e.g. text document).
    public func createFile(in parentURL: URL, name: String = "新增文字文件.txt", content: Data = Data()) throws -> URL {
        let fileManager = FileManager.default
        var fileName = name
        var targetURL = parentURL.appendingPathComponent(fileName)
        var counter = 2
        
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        
        while fileManager.fileExists(atPath: targetURL.path) {
            if ext.isEmpty {
                fileName = "\(base) (\(counter))"
            } else {
                fileName = "\(base) (\(counter)).\(ext)"
            }
            targetURL = parentURL.appendingPathComponent(fileName)
            counter += 1
        }
        
        fileManager.createFile(atPath: targetURL.path, contents: content)
        return targetURL
    }
    
    /// Rename file or folder.
    public func rename(itemURL: URL, newName: String) throws -> URL {
        let fileManager = FileManager.default
        let newURL = itemURL.deletingLastPathComponent().appendingPathComponent(newName)
        if newURL != itemURL {
            try fileManager.moveItem(at: itemURL, to: newURL)
        }
        return newURL
    }
    
    /// Move items to Trash or permanently delete.
    public func delete(items: [URL], moveToTrash: Bool = true) throws {
        let fileManager = FileManager.default
        for url in items {
            if moveToTrash {
                try fileManager.trashItem(at: url, resultingItemURL: nil)
            } else {
                try fileManager.removeItem(at: url)
            }
        }
    }
    
    /// Copy items to a directory.
    public func copy(items: [URL], to destinationDirectory: URL) throws {
        let fileManager = FileManager.default
        for url in items {
            var destURL = destinationDirectory.appendingPathComponent(url.lastPathComponent)
            var counter = 2
            let ext = url.pathExtension
            let base = (url.lastPathComponent as NSString).deletingPathExtension
            
            while fileManager.fileExists(atPath: destURL.path) {
                if ext.isEmpty {
                    destURL = destinationDirectory.appendingPathComponent("\(base) - 複製本 (\(counter))")
                } else {
                    destURL = destinationDirectory.appendingPathComponent("\(base) - 複製本 (\(counter)).\(ext)")
                }
                counter += 1
            }
            try fileManager.copyItem(at: url, to: destURL)
        }
    }
    
    /// Move items to a directory.
    public func move(items: [URL], to destinationDirectory: URL) throws {
        let fileManager = FileManager.default
        for url in items {
            let destURL = destinationDirectory.appendingPathComponent(url.lastPathComponent)
            try fileManager.moveItem(at: url, to: destURL)
        }
    }
    
    /// Duplicate items in the same folder.
    public func duplicate(items: [URL]) throws {
        for url in items {
            let parent = url.deletingLastPathComponent()
            try copy(items: [url], to: parent)
        }
    }
    
    // MARK: - Background Async Batch File Operations
    
    private nonisolated static func uniqueCopyDestination(for sourceURL: URL, in destinationDirectory: URL, using fileManager: FileManager) -> URL {
        var destURL = destinationDirectory.appendingPathComponent(sourceURL.lastPathComponent)
        var counter = 2
        let ext = sourceURL.pathExtension
        let base = (sourceURL.lastPathComponent as NSString).deletingPathExtension
        
        while fileManager.fileExists(atPath: destURL.path) {
            if ext.isEmpty {
                destURL = destinationDirectory.appendingPathComponent("\(base) - 複製本 (\(counter))")
            } else {
                destURL = destinationDirectory.appendingPathComponent("\(base) - 複製本 (\(counter)).\(ext)")
            }
            counter += 1
        }
        return destURL
    }
    
    /// Copy items to a directory on a background thread with per-item progress callbacks.
    public func copyAsync(
        items: [URL],
        to destinationDirectory: URL,
        onProgress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async throws {
        let total = items.count
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager()
            for (idx, url) in items.enumerated() {
                onProgress?(idx + 1, total, url.lastPathComponent)
                let destURL = Self.uniqueCopyDestination(for: url, in: destinationDirectory, using: fm)
                try fm.copyItem(at: url, to: destURL)
            }
        }.value
    }
    
    /// Move items to a directory on a background thread with per-item progress callbacks.
    public func moveAsync(
        items: [URL],
        to destinationDirectory: URL,
        onProgress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async throws {
        let total = items.count
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager()
            for (idx, url) in items.enumerated() {
                onProgress?(idx + 1, total, url.lastPathComponent)
                let destURL = destinationDirectory.appendingPathComponent(url.lastPathComponent)
                try fm.moveItem(at: url, to: destURL)
            }
        }.value
    }
    
    /// Duplicate items in-place on a background thread with per-item progress callbacks.
    public func duplicateAsync(
        items: [URL],
        onProgress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async throws {
        let total = items.count
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager()
            for (idx, url) in items.enumerated() {
                onProgress?(idx + 1, total, url.lastPathComponent)
                let parent = url.deletingLastPathComponent()
                let destURL = Self.uniqueCopyDestination(for: url, in: parent, using: fm)
                try fm.copyItem(at: url, to: destURL)
            }
        }.value
    }
    
    /// Delete or trash items on a background thread with per-item progress callbacks.
    public func deleteAsync(
        items: [URL],
        moveToTrash: Bool = true,
        onProgress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async throws {
        let total = items.count
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager()
            for (idx, url) in items.enumerated() {
                onProgress?(idx + 1, total, url.lastPathComponent)
                if moveToTrash {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                } else {
                    try fm.removeItem(at: url)
                }
            }
        }.value
    }
    
    /// Open in default app.
    @MainActor
    public func openFile(url: URL) {
        NSWorkspace.shared.open(url)
    }
    
    /// Reveal in Finder.
    @MainActor
    public func revealInFinder(url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    
    /// Open in Terminal.
    @MainActor
    public func openInTerminal(url: URL) {
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        let dirURL = isDir ? url : url.deletingLastPathComponent()
        if let terminalAppURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([dirURL], withApplicationAt: terminalAppURL, configuration: config)
        }
    }
}
