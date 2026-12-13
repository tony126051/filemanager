//
//  ListView.swift
//  filemanager
//

import AppKit
import SwiftUI

public struct ListView: View {
    @ObservedObject var viewModel: ExplorerViewModel
    @ObservedObject var tab: TabModel
    let items: [FileItem]
    
    private let columns = [
        GridItem(.adaptive(minimum: 180, maximum: 240), spacing: 8)
    ]
    
    public var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(items) { item in
                        ListRowItem(
                            item: item,
                            isSelected: tab.selectedURLs.contains(item.url),
                            showCheckbox: tab.showItemCheckboxes,
                            onDoubleClick: {
                                if item.isDirectory && !item.isPackage {
                                    tab.navigateToAsync(url: item.url, showHidden: viewModel.showHiddenFiles)
                                } else {
                                    FileSystemManager.shared.openFile(url: item.url)
                                }
                            },
                            viewModel: viewModel,
                            tab: tab
                        )
                    }
                }
                .padding(10)
                
                // Clickable empty area below items
                Color.clear
                    .frame(maxWidth: .infinity, minHeight: 300)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        tab.deselectAll()
                    }
            }
        }
        .background(Color(NSColor.controlBackgroundColor).opacity(0.3))
        .contextMenu {
            EmptyAreaContextMenu(viewModel: viewModel, tab: tab)
        }
    }
}

private struct ListRowItem: View {
    let item: FileItem
    let isSelected: Bool
    let showCheckbox: Bool
    let onDoubleClick: () -> Void
    let viewModel: ExplorerViewModel
    let tab: TabModel
    
    @State private var isHovering = false
    
    var body: some View {
        HStack(spacing: 6) {
            // Checkbox
            Button(action: {
                tab.select(item: item, isToggle: true, isRange: false)
            }) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12))
                    .foregroundColor(isSelected ? Windows11Theme.accentColor : .secondary.opacity(0.7))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .opacity((showCheckbox || isHovering || isSelected) ? 1.0 : 0.0)
            
            Image(nsImage: item.systemIcon)
                .resizable()
                .frame(width: 18, height: 18)
            
            Text(item.name)
                .font(.system(size: 12))
                .lineLimit(1)
                .foregroundColor(item.isHidden ? .secondary : .primary)
            
            Spacer()
        }
        .padding(.horizontal, 6)
        .frame(height: 26)
        .background(
            Group {
                if isSelected {
                    Windows11Theme.selectedBackground
                } else if isHovering {
                    Windows11Theme.hoverBackground
                } else {
                    Color.clear
                }
            }
        )
        .cornerRadius(4)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
        }
        .onTapGesture(count: 2) {
            onDoubleClick()
        }
        .onTapGesture(count: 1) {
            let flags = NSEvent.modifierFlags
            let isCmdOrCtrl = flags.contains(.command) || flags.contains(.control)
            let isShift = flags.contains(.shift)
            tab.select(item: item, isToggle: isCmdOrCtrl, isRange: isShift)
        }
        .onRightClick {
            if !tab.selectedURLs.contains(item.url) {
                tab.select(item: item, isToggle: false, isRange: false)
            }
        }
        .contextMenu {
            FileContextMenu(item: item, viewModel: viewModel, tab: tab)
        }
    }
}
