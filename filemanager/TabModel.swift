//
//  TabModel.swift
//  filemanager
//

import AppKit
import Combine
import Foundation
import SwiftUI

@MainActor
public final class TabModel: ObservableObject, Identifiable {
    public let id = UUID()
    
    @Published public var currentURL: URL
    @Published public var history: [URL] = []
    @Published public var historyIndex: Int = 0
    @Published public var items: [FileItem] = [] {
        didSet {
            itemsByURL = Dictionary(uniqueKeysWithValues: items.map { ($0.url, $0) })
            rebuildDisplayedItems()
        }
    }
    @Published public private(set) var displayedItems: [FileItem] = []
    @Published public var isLoading: Bool = false
    @Published public var selectedURLs: Set<URL> = []
    @Published public var anchorURL: URL? = nil
    @Published public var showItemCheckboxes: Bool = false
    
    @Published public var sortField: SortField = .name {
        didSet {
            if sortField != oldValue {
                rebuildDisplayedItems()
            }
        }
    }
    @Published public var sortAscending: Bool = true {
        didSet {
            if sortAscending != oldValue {
                rebuildDisplayedItems()
            }
        }
    }
    @Published public var viewMode: ViewMode = .details
    @Published public var searchQuery: String = "" {
        didSet {
            if searchQuery != oldValue {
                rebuildDisplayedItems()
            }
        }
    }
    @Published public var isEditingAddress: Bool = false
    @Published public var addressText: String = ""
    
    private var itemsByURL: [URL: FileItem] = [:]
    nonisolated(unsafe) private var loadTask: Task<Void, Never>?
    
    public init(initialURL: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.currentURL = initialURL
        self.history = [initialURL]
        self.historyIndex = 0
        self.addressText = initialURL.path
        loadContents()
    }
    
    deinit {
        loadTask?.cancel()
    }
    
    public func item(for url: URL) -> FileItem? {
        itemsByURL[url]
    }
    
    public var selectedFilesTotalBytes: Int64 {
        var total: Int64 = 0
        for url in selectedURLs {
            if let item = itemsByURL[url], !item.isDirectory {
                total += item.fileSize
            }
        }
        return total
    }
    
    public var title: String {
        if currentURL.path == FileManager.default.homeDirectoryForCurrentUser.path {
            return LocalizationManager.shared.tr("home")
        }
        if currentURL.path == "/" || currentURL.lastPathComponent.isEmpty {
            return LocalizationManager.shared.tr("this_pc")
        }
        return LocalizationManager.shared.folderDisplayName(folderName: currentURL.lastPathComponent)
    }
    
    public var icon: NSImage {
        NSWorkspace.shared.icon(forFile: currentURL.path)
    }
    
    public var canGoBack: Bool {
        historyIndex > 0
    }
    
    public var canGoForward: Bool {
        historyIndex < history.count - 1
    }
    
    public var canGoUp: Bool {
        currentURL.path != "/"
    }
    
    public func navigateTo(url: URL, addToHistory: Bool = true) {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
            // It's a file, open it instead
            FileSystemManager.shared.openFile(url: url)
            return
        }
        
        updateNavigationState(to: url, addToHistory: addToHistory)
        loadContents()
    }
    
    public func navigateToAsync(url: URL, addToHistory: Bool = true, showHidden: Bool = false) {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
            FileSystemManager.shared.openFile(url: url)
            return
        }
        
        updateNavigationState(to: url, addToHistory: addToHistory)
        loadContentsAsync(showHidden: showHidden)
    }
    
    private func updateNavigationState(to url: URL, addToHistory: Bool) {
        currentURL = url
        addressText = url.path
        selectedURLs.removeAll()
        anchorURL = nil
        searchQuery = ""
        
        if addToHistory {
            // Truncate forward history if navigating to a new place
            if historyIndex + 1 < history.count {
                history = Array(history.prefix(historyIndex + 1))
            }
            history.append(url)
            historyIndex = history.count - 1
        }
    }
    
    public func goBack() {
        guard canGoBack else { return }
        historyIndex -= 1
        navigateTo(url: history[historyIndex], addToHistory: false)
    }
    
    public func goBackAsync(showHidden: Bool = false) {
        guard canGoBack else { return }
        historyIndex -= 1
        navigateToAsync(url: history[historyIndex], addToHistory: false, showHidden: showHidden)
    }
    
    public func goForward() {
        guard canGoForward else { return }
        historyIndex += 1
        navigateTo(url: history[historyIndex], addToHistory: false)
    }
    
    public func goForwardAsync(showHidden: Bool = false) {
        guard canGoForward else { return }
        historyIndex += 1
        navigateToAsync(url: history[historyIndex], addToHistory: false, showHidden: showHidden)
    }
    
    public func goUp() {
        guard canGoUp else { return }
        let parentURL = currentURL.deletingLastPathComponent()
        navigateTo(url: parentURL)
    }
    
    public func goUpAsync(showHidden: Bool = false) {
        guard canGoUp else { return }
        let parentURL = currentURL.deletingLastPathComponent()
        navigateToAsync(url: parentURL, showHidden: showHidden)
    }
    
    public func refresh(showHidden: Bool = false) {
        loadContents(showHidden: showHidden)
    }
    
    public func refreshAsync(showHidden: Bool = false) {
        loadContentsAsync(showHidden: showHidden)
    }
    
    public func loadContents(showHidden: Bool = false) {
        loadTask?.cancel()
        isLoading = false
        let rawItems = FileSystemManager.shared.contents(of: currentURL, showHidden: showHidden)
        self.items = rawItems
    }
    
    public func loadContentsAsync(showHidden: Bool = false) {
        loadTask?.cancel()
        let targetURL = currentURL
        isLoading = true
        loadTask = Task { @MainActor [weak self] in
            let rawItems = await FileSystemManager.shared.contentsAsync(of: targetURL, showHidden: showHidden)
            guard !Task.isCancelled, let self, self.currentURL == targetURL else { return }
            self.items = rawItems
            self.isLoading = false
        }
    }
    
    private func rebuildDisplayedItems() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered: [FileItem]
        if trimmed.isEmpty {
            filtered = items
        } else {
            let query = trimmed.lowercased()
            filtered = items.filter { $0.name.lowercased().contains(query) }
        }
        self.displayedItems = sortAndFilterItems(filtered)
    }
    
    private func sortAndFilterItems(_ rawItems: [FileItem]) -> [FileItem] {
        return rawItems.sorted { a, b in
            // Folders first (Windows 11 default behavior)
            if a.isDirectory != b.isDirectory {
                return a.isDirectory && !b.isDirectory
            }
            
            let result: Bool
            switch sortField {
            case .name:
                result = a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .dateModified:
                result = a.modificationDate < b.modificationDate
            case .type:
                result = a.kindDescription.localizedCompare(b.kindDescription) == .orderedAscending
            case .size:
                result = a.fileSize < b.fileSize
            }
            return sortAscending ? result : !result
        }
    }
    
    // MARK: - Selection Operations
    
    public func select(item: FileItem, isToggle: Bool = false, isRange: Bool = false) {
        let currentDisplayed = displayedItems
        if isRange, let anchor = anchorURL,
           let anchorIndex = currentDisplayed.firstIndex(where: { $0.url == anchor }),
           let targetIndex = currentDisplayed.firstIndex(where: { $0.url == item.url }) {
            let startIndex = min(anchorIndex, targetIndex)
            let endIndex = max(anchorIndex, targetIndex)
            let rangeSet = Set(currentDisplayed[startIndex...endIndex].map { $0.url })
            if isToggle {
                selectedURLs.formUnion(rangeSet)
            } else {
                selectedURLs = rangeSet
            }
        } else if isToggle {
            if selectedURLs.contains(item.url) {
                selectedURLs.remove(item.url)
            } else {
                selectedURLs.insert(item.url)
            }
            anchorURL = item.url
        } else {
            selectedURLs = [item.url]
            anchorURL = item.url
        }
    }
    
    public func selectAll() {
        selectedURLs = Set(displayedItems.map { $0.url })
        anchorURL = displayedItems.first?.url
    }
    
    public func deselectAll() {
        selectedURLs.removeAll()
        anchorURL = nil
    }
    
    public func invertSelection() {
        let all = Set(displayedItems.map { $0.url })
        selectedURLs = all.subtracting(selectedURLs)
        anchorURL = selectedURLs.first
    }
}
