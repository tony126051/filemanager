//
//  FileItem.swift
//  filemanager
//

import AppKit
import Foundation
import UniformTypeIdentifiers

/// Thread-safe shared formatters to avoid allocating DateFormatter / ByteCountFormatter on every render.
private final class FileItemFormatters: @unchecked Sendable {
    nonisolated static let shared = FileItemFormatters()
    
    private let lock = NSLock()
    private let dateFormatter: DateFormatter
    private let byteFormatter: ByteCountFormatter
    
    private nonisolated init() {
        let df = DateFormatter()
        df.dateFormat = "yyyy/MM/dd HH:mm"
        self.dateFormatter = df
        
        let bf = ByteCountFormatter()
        bf.allowedUnits = [.useAll]
        bf.countStyle = .file
        self.byteFormatter = bf
    }
    
    nonisolated func formatDate(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return dateFormatter.string(from: date)
    }
    
    nonisolated func formatSize(_ bytes: Int64) -> String {
        lock.lock()
        defer { lock.unlock() }
        return byteFormatter.string(fromByteCount: bytes)
    }
}

/// Main-actor icon cache to avoid repeated NSWorkspace.shared.icon(forFile:) IPC calls during scrolling & selection.
@MainActor
public final class FileIconCache {
    public static let shared = FileIconCache()
    
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 1000
        return c
    }()
    
    private let specialFolderNames: Set<String> = [
        "desktop", "documents", "downloads", "pictures", "music", "movies", "applications", "library", "public"
    ]
    
    private init() {}
    
    public func icon(for item: FileItem) -> NSImage {
        let key: String
        if item.isDirectory {
            if item.isPackage || item.isVolume || specialFolderNames.contains(item.name.lowercased()) {
                key = "path:\(item.url.path)"
            } else {
                key = "dir:generic"
            }
        } else if !item.extensionName.isEmpty {
            key = "ext:\(item.extensionName)"
        } else {
            key = "path:\(item.url.path)"
        }
        
        if let cached = cache.object(forKey: key as NSString) {
            return cached
        }
        
        let image: NSImage
        if key == "dir:generic" {
            image = NSWorkspace.shared.icon(for: .folder)
        } else if key.hasPrefix("ext:"), let uttype = UTType(filenameExtension: item.extensionName) {
            image = NSWorkspace.shared.icon(for: uttype)
        } else {
            image = NSWorkspace.shared.icon(forFile: item.url.path)
        }
        
        cache.setObject(image, forKey: key as NSString)
        return image
    }
}

/// Represents a single file or directory item in the file explorer.
public struct FileItem: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    
    public let url: URL
    public let name: String
    public let extensionName: String
    public let isDirectory: Bool
    public let isPackage: Bool
    public let isSymlink: Bool
    public let isVolume: Bool
    public let isHidden: Bool
    public let fileSize: Int64
    public let creationDate: Date
    public let modificationDate: Date
    public let kindDescription: String
    public let permissionsString: String
    
    /// Pre-formatted strings (computed once at init to keep SwiftUI rendering O(1)).
    public let formattedSize: String
    public let formattedDate: String
    public let formattedCreationDate: String

    /// Resource keys prefetched during directory enumeration.
    public nonisolated static let directoryPrefetchKeys: [URLResourceKey] = [
        .isDirectoryKey,
        .isPackageKey,
        .isVolumeKey,
        .isSymbolicLinkKey,
        .isHiddenKey,
        .fileSizeKey,
        .creationDateKey,
        .contentModificationDateKey,
        .localizedTypeDescriptionKey
    ]
    
    @MainActor
    public init(url: URL) {
        self.init(
            url: url,
            prefetchedValues: nil,
            folderLabel: LocalizationManager.shared.tr("folder"),
            fileLabel: LocalizationManager.shared.tr("file"),
            includePermissions: true
        )
    }
    
    /// Nonisolated initializer that consumes prefetched URLResourceValues from directory enumeration (zero extra disk syscalls).
    public nonisolated init(
        url: URL,
        prefetchedValues: URLResourceValues?,
        folderLabel: String,
        fileLabel: String,
        includePermissions: Bool = false
    ) {
        self.url = url
        self.name = url.lastPathComponent
        self.extensionName = url.pathExtension.lowercased()
        
        let values: URLResourceValues?
        if let prefetchedValues {
            values = prefetchedValues
        } else {
            values = try? url.resourceValues(forKeys: Set(Self.directoryPrefetchKeys))
        }
        
        if let values {
            self.isDirectory = values.isDirectory ?? false
            self.isPackage = values.isPackage ?? false
            self.isVolume = values.isVolume ?? false
            self.isSymlink = values.isSymbolicLink ?? false
            self.isHidden = url.lastPathComponent.hasPrefix(".") || (values.isHidden ?? false)
            self.fileSize = Int64(values.fileSize ?? 0)
            self.creationDate = values.creationDate ?? Date.distantPast
            self.modificationDate = values.contentModificationDate ?? Date.distantPast
        } else {
            let fileManager = FileManager.default
            var isDir: ObjCBool = false
            fileManager.fileExists(atPath: url.path, isDirectory: &isDir)
            self.isDirectory = isDir.boolValue
            self.isPackage = false
            self.isVolume = false
            self.isHidden = url.lastPathComponent.hasPrefix(".")
            if let attrs = try? fileManager.attributesOfItem(atPath: url.path) {
                self.isSymlink = (attrs[.type] as? FileAttributeType) == .typeSymbolicLink
                self.fileSize = (attrs[.size] as? Int64) ?? 0
                self.creationDate = (attrs[.creationDate] as? Date) ?? Date.distantPast
                self.modificationDate = (attrs[.modificationDate] as? Date) ?? Date.distantPast
            } else {
                self.isSymlink = false
                self.fileSize = 0
                self.creationDate = Date.distantPast
                self.modificationDate = Date.distantPast
            }
        }
        
        if includePermissions,
           let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let posixPerms = attrs[.posixPermissions] as? NSNumber {
            self.permissionsString = String(format: "%o", posixPerms.intValue)
        } else {
            self.permissionsString = ""
        }
        
        // Resolve localized kind description (e.g. "Folder", "PDF document")
        if self.isDirectory && !self.isPackage {
            self.kindDescription = folderLabel
        } else if let localizedType = values?.localizedTypeDescription, !localizedType.isEmpty {
            self.kindDescription = localizedType
        } else if !self.extensionName.isEmpty, let uttype = UTType(filenameExtension: self.extensionName) {
            self.kindDescription = uttype.localizedDescription ?? uttype.preferredFilenameExtension?.uppercased() ?? fileLabel
        } else {
            self.kindDescription = fileLabel
        }
        
        let formatters = FileItemFormatters.shared
        self.formattedSize = (self.isDirectory && !self.isPackage) ? "" : formatters.formatSize(self.fileSize)
        self.formattedDate = formatters.formatDate(self.modificationDate)
        self.formattedCreationDate = formatters.formatDate(self.creationDate)
    }
    
    /// Lazily resolves POSIX permissions string when needed (e.g. Properties / Details pane).
    public nonisolated func resolvedPermissionsString() -> String {
        if !permissionsString.isEmpty {
            return permissionsString
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let posixPerms = attrs[.posixPermissions] as? NSNumber {
            return String(format: "%o", posixPerms.intValue)
        }
        return ""
    }
    
    /// Cached system icon for the file or directory
    @MainActor
    public var systemIcon: NSImage {
        FileIconCache.shared.icon(for: self)
    }
    
    public nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(url)
    }
    
    public nonisolated static func == (lhs: FileItem, rhs: FileItem) -> Bool {
        lhs.url == rhs.url
    }
}
