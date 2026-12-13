//
//  ExplorerViewModel.swift
//  filemanager
//

import AppKit
import Combine
import DiskArbitration
import Foundation
import SwiftUI

@MainActor
public final class ExplorerViewModel: ObservableObject {
    @Published public var tabs: [TabModel] = []
    @Published public var activeTabIndex: Int = 0
    
    @Published public var clipboardURLs: [URL] = []
    @Published public var isCutOperation: Bool = false
    
    @Published public var showHiddenFiles: Bool = false {
        didSet {
            activeTab?.refresh(showHidden: showHiddenFiles)
        }
    }
    
    @Published public var rightPaneMode: RightPaneMode = .none
    
    @Published public var pinnedFolders: [URL] = []
    @Published public var recentFolders: [URL] = []
    @Published public var mountedVolumes: [VolumeInfo] = []
    
    // Dialog states
    @Published public var showingPropertiesDialog: Bool = false
    @Published public var propertiesItem: FileItem? = nil
    
    @Published public var showingNewFolderDialog: Bool = false
    @Published public var newFolderNameInput: String = LocalizationManager.shared.tr("dialog_new_folder_default")
    
    @Published public var showingRenameDialog: Bool = false
    @Published public var renamingItem: FileItem? = nil
    @Published public var renameInput: String = ""
    
    @Published public var showingAboutDialog: Bool = false
    
    @Published public var statusMessage: String? = nil
    @Published public var isPerformingFileOperation: Bool = false
    
    nonisolated(unsafe) private var workspaceObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var defaultObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var daSession: DASession?
    nonisolated(unsafe) private var volumesWatchSource: DispatchSourceFileSystemObject?
    nonisolated(unsafe) private var volumeRefreshTask: Task<Void, Never>?
    nonisolated(unsafe) private var statusDismissTask: Task<Void, Never>?
    
    public init() {
        // Setup initial default pinned locations (Windows 11 Quick Access standard)
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        
        let defaults: [URL] = [
            home.appendingPathComponent("Desktop"),
            home.appendingPathComponent("Downloads"),
            home.appendingPathComponent("Documents"),
            home.appendingPathComponent("Pictures"),
            home.appendingPathComponent("Music"),
            home.appendingPathComponent("Movies")
        ].filter { fm.fileExists(atPath: $0.path) }
        
        self.pinnedFolders = defaults
        self.recentFolders = [home]
        
        // Initial Tab
        let initialTab = TabModel(initialURL: home)
        self.tabs = [initialTab]
        self.activeTabIndex = 0
        
        refreshVolumes()
        setupVolumeMonitoring()
    }
    
    deinit {
        volumeRefreshTask?.cancel()
        statusDismissTask?.cancel()
        volumesWatchSource?.cancel()
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        for observer in defaultObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        if let session = daSession {
            DASessionSetDispatchQueue(session, nil)
        }
    }
    
    public var activeTab: TabModel? {
        guard !tabs.isEmpty, activeTabIndex >= 0, activeTabIndex < tabs.count else {
            return nil
        }
        return tabs[activeTabIndex]
    }
    
    public func refreshVolumes() {
        self.mountedVolumes = FileSystemManager.shared.getMountedVolumes()
        if let tab = activeTab, tab.currentURL.standardizedFileURL.path == "/" {
            tab.refreshAsync(showHidden: showHiddenFiles)
        }
    }
    
    public func refreshVolumesAsync() {
        Task { @MainActor [weak self] in
            let volumes = await FileSystemManager.shared.getMountedVolumesAsync()
            guard let self else { return }
            if self.mountedVolumes != volumes {
                self.mountedVolumes = volumes
                if let tab = self.activeTab, tab.currentURL.standardizedFileURL.path == "/" {
                    tab.refreshAsync(showHidden: self.showHiddenFiles)
                }
            }
        }
    }
    
    public func scheduleVolumeRefresh() {
        refreshVolumesAsync()
        volumeRefreshTask?.cancel()
        volumeRefreshTask = Task { @MainActor [weak self] in
            let delaysNs: [UInt64] = [500_000_000, 1_000_000_000, 1_500_000_000, 3_000_000_000]
            for delay in delaysNs {
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled, let self else { return }
                self.refreshVolumesAsync()
            }
        }
    }
    
    public func ejectVolume(_ volume: VolumeInfo) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let volumePath = volume.url.standardizedFileURL.path
        for tab in tabs {
            let tabPath = tab.currentURL.standardizedFileURL.path
            if tabPath == volumePath || tabPath.hasPrefix(volumePath + "/") {
                tab.navigateTo(url: home)
            }
        }
        
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await FileSystemManager.shared.ejectVolume(url: volume.url)
                self.showStatus("\(LocalizationManager.shared.tr("menu_eject")): \(volume.name)")
                self.scheduleVolumeRefresh()
            } catch {
                self.showStatus("\(LocalizationManager.shared.tr("menu_eject")): \(error.localizedDescription)")
            }
        }
    }
    
    private func setupVolumeMonitoring() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        
        let mountObserver = wsCenter.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleVolumeRefresh()
            }
        }
        
        let renameObserver = wsCenter.addObserver(
            forName: NSWorkspace.didRenameVolumeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleVolumeRefresh()
            }
        }
        
        let unmountObserver = wsCenter.addObserver(
            forName: NSWorkspace.didUnmountNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let unmountedURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            Task { @MainActor [weak self] in
                self?.handleVolumeUnmounted(volumeURL: unmountedURL)
            }
        }
        
        workspaceObservers = [mountObserver, renameObserver, unmountObserver]
        
        let activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshVolumesAsync()
            }
        }
        defaultObservers = [activeObserver]
        
        if let session = DASessionCreate(kCFAllocatorDefault) {
            self.daSession = session
            let context = Unmanaged.passUnretained(self).toOpaque()
            DARegisterDiskAppearedCallback(session, nil, Self.diskAppearedCallback, context)
            DARegisterDiskDescriptionChangedCallback(session, nil, nil, Self.diskDescriptionChangedCallback, context)
            DARegisterDiskDisappearedCallback(session, nil, Self.diskDisappearedCallback, context)
            DASessionSetDispatchQueue(session, DispatchQueue.main)
        }
        
        let volumesFD = open("/Volumes", O_EVTONLY)
        if volumesFD >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: volumesFD,
                eventMask: [.write, .link, .delete, .rename],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleVolumeRefresh()
                }
            }
            source.setCancelHandler {
                close(volumesFD)
            }
            source.resume()
            self.volumesWatchSource = source
        }
    }
    
    private func handleVolumeUnmounted(volumeURL: URL?) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let unmountedPath = volumeURL?.standardizedFileURL.path
        for tab in tabs {
            let tabPath = tab.currentURL.standardizedFileURL.path
            let isInsideUnmounted: Bool
            if let unmountedPath {
                isInsideUnmounted = (tabPath == unmountedPath || tabPath.hasPrefix(unmountedPath + "/"))
            } else {
                isInsideUnmounted = false
            }
            if isInsideUnmounted || !FileManager.default.fileExists(atPath: tabPath) {
                tab.navigateTo(url: home)
            }
        }
        refreshVolumes()
    }
    
    nonisolated private static let diskAppearedCallback: DADiskAppearedCallback = { _, context in
        handleDiskArbitrationEvent(context)
    }
    
    nonisolated private static let diskDescriptionChangedCallback: DADiskDescriptionChangedCallback = { _, _, context in
        handleDiskArbitrationEvent(context)
    }
    
    nonisolated private static let diskDisappearedCallback: DADiskDisappearedCallback = { _, context in
        handleDiskArbitrationEvent(context)
    }
    
    nonisolated private static func handleDiskArbitrationEvent(_ context: UnsafeMutableRawPointer?) {
        guard let context else { return }
        let viewModel = Unmanaged<ExplorerViewModel>.fromOpaque(context).takeUnretainedValue()
        Task { @MainActor [weak viewModel] in
            viewModel?.scheduleVolumeRefresh()
        }
    }
    
    // MARK: - Tab Operations
    
    public func addNewTab(url: URL? = nil) {
        let targetURL = url ?? activeTab?.currentURL ?? FileManager.default.homeDirectoryForCurrentUser
        let newTab = TabModel(initialURL: targetURL)
        tabs.append(newTab)
        activeTabIndex = tabs.count - 1
    }
    
    public func closeTab(at index: Int) {
        guard tabs.count > 1 else { return } // Keep at least one tab
        tabs.remove(at: index)
        if activeTabIndex >= tabs.count {
            activeTabIndex = tabs.count - 1
        }
    }
    
    public func selectTab(at index: Int) {
        guard index >= 0, index < tabs.count else { return }
        activeTabIndex = index
    }
    
    // MARK: - Clipboard & File Actions
    
    public func cutSelectedItems(items: [URL]? = nil) {
        guard let tab = activeTab else { return }
        let urls = items ?? Array(tab.selectedURLs)
        guard !urls.isEmpty else { return }
        clipboardURLs = urls
        isCutOperation = true
        showStatus(LocalizationManager.shared.tr("menu_cut_count", urls.count))
    }
    
    public func copySelectedItems(items: [URL]? = nil) {
        guard let tab = activeTab else { return }
        let urls = items ?? Array(tab.selectedURLs)
        guard !urls.isEmpty else { return }
        clipboardURLs = urls
        isCutOperation = false
        
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        
        showStatus(LocalizationManager.shared.tr("menu_copy_count", urls.count))
    }
    
    public func copyPaths(urls: [URL]) {
        guard !urls.isEmpty else { return }
        let pathsString = urls.map { $0.path }.joined(separator: "\n")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(pathsString, forType: .string)
        showStatus(LocalizationManager.shared.tr("menu_path_copied"))
    }
    
    public func openItems(urls: [URL]) {
        guard let tab = activeTab else { return }
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                if urls.count == 1 {
                    tab.navigateTo(url: url)
                } else {
                    addNewTab(url: url)
                }
            } else {
                FileSystemManager.shared.openFile(url: url)
            }
        }
    }
    
    public func pasteItems() {
        guard let tab = activeTab else { return }
        let destination = tab.currentURL
        
        var urlsToPaste = clipboardURLs
        if urlsToPaste.isEmpty {
            // Check system pasteboard
            let pasteboard = NSPasteboard.general
            if let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
                urlsToPaste = objects
            }
        }
        
        guard !urlsToPaste.isEmpty else { return }
        
        let isCut = isCutOperation
        let showHidden = showHiddenFiles
        let totalCount = urlsToPaste.count
        isPerformingFileOperation = true
        showStatus(isCut ? "正在移動 0 / \(totalCount)..." : "正在複製 0 / \(totalCount)...", autoDismiss: false)
        
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isPerformingFileOperation = false }
            do {
                if isCut {
                    try await FileSystemManager.shared.moveAsync(items: urlsToPaste, to: destination) { current, total, name in
                        Task { @MainActor [weak self] in
                            self?.showStatus("正在移動 \(current) / \(total): \(name)", autoDismiss: false)
                        }
                    }
                    self.clipboardURLs.removeAll()
                    self.isCutOperation = false
                    self.showStatus("已移動 \(totalCount) 個項目")
                } else {
                    try await FileSystemManager.shared.copyAsync(items: urlsToPaste, to: destination) { current, total, name in
                        Task { @MainActor [weak self] in
                            self?.showStatus("正在複製 \(current) / \(total): \(name)", autoDismiss: false)
                        }
                    }
                    self.showStatus("已貼上 \(totalCount) 個項目")
                }
                tab.refreshAsync(showHidden: showHidden)
            } catch {
                self.showStatus("操作失敗: \(error.localizedDescription)")
            }
        }
    }
    
    public func copyDroppedItems(urls: [URL], to destination: URL, in tab: TabModel) {
        guard !urls.isEmpty else { return }
        let showHidden = showHiddenFiles
        let totalCount = urls.count
        isPerformingFileOperation = true
        showStatus("正在複製 0 / \(totalCount)...", autoDismiss: false)
        
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isPerformingFileOperation = false }
            do {
                try await FileSystemManager.shared.copyAsync(items: urls, to: destination) { current, total, name in
                    Task { @MainActor [weak self] in
                        self?.showStatus("正在複製 \(current) / \(total): \(name)", autoDismiss: false)
                    }
                }
                self.showStatus("已複製 \(totalCount) 個項目")
                tab.refreshAsync(showHidden: showHidden)
            } catch {
                self.showStatus("拖放複製失敗: \(error.localizedDescription)")
            }
        }
    }
    
    public func deleteSelectedItems(items: [URL]? = nil, moveToTrash: Bool = true) {
        guard let tab = activeTab else { return }
        let itemsToDelete = items ?? Array(tab.selectedURLs)
        guard !itemsToDelete.isEmpty else { return }
        
        do {
            try FileSystemManager.shared.delete(items: itemsToDelete, moveToTrash: moveToTrash)
            tab.selectedURLs.subtract(itemsToDelete)
            tab.refresh(showHidden: showHiddenFiles)
            showStatus(LocalizationManager.shared.tr("menu_delete_count", itemsToDelete.count))
        } catch {
            showStatus("刪除失敗: \(error.localizedDescription)")
        }
    }
    
    public func deleteSelectedItemsAsync(items: [URL]? = nil, moveToTrash: Bool = true) {
        guard let tab = activeTab else { return }
        let itemsToDelete = items ?? Array(tab.selectedURLs)
        guard !itemsToDelete.isEmpty else { return }
        
        let showHidden = showHiddenFiles
        let totalCount = itemsToDelete.count
        isPerformingFileOperation = true
        showStatus("正在刪除 0 / \(totalCount)...", autoDismiss: false)
        
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isPerformingFileOperation = false }
            do {
                try await FileSystemManager.shared.deleteAsync(items: itemsToDelete, moveToTrash: moveToTrash) { current, total, name in
                    Task { @MainActor [weak self] in
                        self?.showStatus("正在刪除 \(current) / \(total): \(name)", autoDismiss: false)
                    }
                }
                tab.selectedURLs.subtract(itemsToDelete)
                tab.refreshAsync(showHidden: showHidden)
                self.showStatus(LocalizationManager.shared.tr("menu_delete_count", totalCount))
            } catch {
                self.showStatus("刪除失敗: \(error.localizedDescription)")
            }
        }
    }
    
    public func duplicateSelectedItems(items: [URL]? = nil) {
        guard let tab = activeTab else { return }
        let items = items ?? Array(tab.selectedURLs)
        guard !items.isEmpty else { return }
        do {
            try FileSystemManager.shared.duplicate(items: items)
            tab.refresh(showHidden: showHiddenFiles)
            showStatus(LocalizationManager.shared.tr("menu_duplicate_count", items.count))
        } catch {
            showStatus("重製失敗: \(error.localizedDescription)")
        }
    }
    
    public func duplicateSelectedItemsAsync(items: [URL]? = nil) {
        guard let tab = activeTab else { return }
        let targets = items ?? Array(tab.selectedURLs)
        guard !targets.isEmpty else { return }
        
        let showHidden = showHiddenFiles
        let totalCount = targets.count
        isPerformingFileOperation = true
        showStatus("正在製作複本 0 / \(totalCount)...", autoDismiss: false)
        
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isPerformingFileOperation = false }
            do {
                try await FileSystemManager.shared.duplicateAsync(items: targets) { current, total, name in
                    Task { @MainActor [weak self] in
                        self?.showStatus("正在製作複本 \(current) / \(total): \(name)", autoDismiss: false)
                    }
                }
                tab.refreshAsync(showHidden: showHidden)
                self.showStatus(LocalizationManager.shared.tr("menu_duplicate_count", totalCount))
            } catch {
                self.showStatus("重製失敗: \(error.localizedDescription)")
            }
        }
    }
    
    public func startNewFolder() {
        newFolderNameInput = LocalizationManager.shared.tr("dialog_new_folder_default")
        showingNewFolderDialog = true
    }
    
    public func confirmNewFolder() {
        guard let tab = activeTab else { return }
        do {
            let newURL = try FileSystemManager.shared.createFolder(in: tab.currentURL, name: newFolderNameInput)
            tab.refresh(showHidden: showHiddenFiles)
            tab.selectedURLs = [newURL]
            showStatus("已建立資料夾: \(newURL.lastPathComponent)")
        } catch {
            showStatus("建立資料夾失敗: \(error.localizedDescription)")
        }
    }
    
    public func createNewTextDocument() {
        guard let tab = activeTab else { return }
        do {
            let newURL = try FileSystemManager.shared.createFile(in: tab.currentURL, name: "新增文字文件.txt")
            tab.refresh(showHidden: showHiddenFiles)
            tab.selectedURLs = [newURL]
            showStatus("已建立文字文件")
        } catch {
            showStatus("建立文件失敗: \(error.localizedDescription)")
        }
    }
    
    public func startRename(item: FileItem) {
        renamingItem = item
        renameInput = item.name
        showingRenameDialog = true
    }
    
    public func confirmRename() {
        guard let item = renamingItem, let tab = activeTab, !renameInput.isEmpty else { return }
        do {
            let newURL = try FileSystemManager.shared.rename(itemURL: item.url, newName: renameInput)
            tab.refresh(showHidden: showHiddenFiles)
            tab.selectedURLs = [newURL]
            showStatus("已重新命名為 \(newURL.lastPathComponent)")
        } catch {
            showStatus("重新命名失敗: \(error.localizedDescription)")
        }
    }
    
    public func showProperties(for item: FileItem?) {
        if let item = item {
            self.propertiesItem = item
        } else if let tab = activeTab, let firstSelected = tab.selectedURLs.first {
            self.propertiesItem = FileItem(url: firstSelected)
        } else if let tab = activeTab {
            self.propertiesItem = FileItem(url: tab.currentURL)
        }
        self.showingPropertiesDialog = true
    }
    
    public func togglePin(folderURL: URL) {
        if let index = pinnedFolders.firstIndex(of: folderURL) {
            pinnedFolders.remove(at: index)
            showStatus("已從快速存取取消釘選")
        } else {
            pinnedFolders.append(folderURL)
            showStatus("已釘選至快速存取")
        }
    }
    
    public func showStatus(_ message: String, autoDismiss: Bool = true) {
        statusDismissTask?.cancel()
        self.statusMessage = message
        guard autoDismiss else { return }
        statusDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.statusMessage == message {
                self.statusMessage = nil
            }
        }
    }
}
