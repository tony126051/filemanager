//
//  FileContentView.swift
//  filemanager
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct FileContentView: View {
    @ObservedObject var viewModel: ExplorerViewModel
    @ObservedObject var tab: TabModel
    
    public var body: some View {
        let items = tab.displayedItems
        
        Group {
            if items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "folder")
                        .font(.system(size: 44))
                        .foregroundColor(.secondary.opacity(0.4))
                    Text(LocalizationManager.shared.tr("menu_empty_folder"))
                        .font(.system(size: 14))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(NSColor.controlBackgroundColor).opacity(0.2))
                .contentShape(Rectangle())
                .contextMenu {
                    EmptyAreaContextMenu(viewModel: viewModel, tab: tab)
                }
            } else {
                switch tab.viewMode {
                case .details:
                    DetailsView(viewModel: viewModel, tab: tab, items: items)
                case .largeIcons, .mediumIcons, .smallIcons:
                    IconsGridView(viewModel: viewModel, tab: tab, items: items, mode: tab.viewMode)
                case .list:
                    ListView(viewModel: viewModel, tab: tab, items: items)
                case .tiles:
                    TilesView(viewModel: viewModel, tab: tab, items: items)
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers: providers)
        }
    }
    
    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let destination = tab.currentURL
        let targetTab = tab
        let vm = viewModel
        
        Task {
            var collectedURLs: [URL] = []
            for provider in providers {
                if let url = await Self.loadFileURL(from: provider) {
                    collectedURLs.append(url)
                }
            }
            if !collectedURLs.isEmpty {
                await MainActor.run {
                    vm.copyDroppedItems(urls: collectedURLs, to: destination, in: targetTab)
                }
            }
        }
        return true
    }
    
    private nonisolated static func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
