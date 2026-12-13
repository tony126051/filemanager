//
//  SidebarView.swift
//  filemanager
//

import AppKit
import SwiftUI

public struct SidebarView: View {
    @ObservedObject var viewModel: ExplorerViewModel
    @ObservedObject var tab: TabModel
    @ObservedObject var lang = LocalizationManager.shared
    
    public var body: some View {
        List {
            // Section 1: Home / Quick Access (首頁 / 快速存取)
            Section(header: Text(lang.tr("home_quick_access")).font(.system(size: 11, weight: .bold)).foregroundColor(.secondary)) {
                SidebarRowItem(
                    title: lang.tr("home"),
                    icon: "house.fill",
                    color: .blue,
                    isSelected: tab.currentURL.path == FileManager.default.homeDirectoryForCurrentUser.path,
                    onTap: {
                        tab.navigateToAsync(url: FileManager.default.homeDirectoryForCurrentUser, showHidden: viewModel.showHiddenFiles)
                    }
                )
                
                ForEach(viewModel.pinnedFolders, id: \.self) { url in
                    SidebarRowItem(
                        title: folderDisplayName(url: url),
                        icon: folderIconName(url: url),
                        color: folderColor(url: url),
                        isSelected: tab.currentURL.path == url.path,
                        trailingIcon: "pin.fill",
                        onTap: {
                            tab.navigateToAsync(url: url, showHidden: viewModel.showHiddenFiles)
                        },
                        contextMenu: {
                            Button(lang.tr("menu_open_in_new_tab")) {
                                viewModel.addNewTab(url: url)
                            }
                            Button(lang.tr("menu_unpin_quick_access")) {
                                viewModel.togglePin(folderURL: url)
                            }
                            Divider()
                            Button(lang.tr("menu_reveal_in_finder")) {
                                FileSystemManager.shared.revealInFinder(url: url)
                            }
                        }
                    )
                }
            }
            
            // Section 2: This PC / 本機 (電腦磁碟)
            Section(header:
                HStack {
                    Text(lang.tr("this_pc"))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(action: {
                        viewModel.refreshVolumesAsync()
                    }) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(lang.tr("nav_refresh"))
                }
            ) {
                // System Applications folder
                let appsURL = URL(fileURLWithPath: "/Applications")
                SidebarRowItem(
                    title: lang.tr("applications"),
                    icon: "app.badge.fill",
                    color: .blue,
                    isSelected: tab.currentURL.path == appsURL.path,
                    onTap: {
                        tab.navigateToAsync(url: appsURL, showHidden: viewModel.showHiddenFiles)
                    }
                )
                
                // Disks & Mounted Volumes with storage bar
                ForEach(viewModel.mountedVolumes) { volume in
                    let canEject = volume.isRemovable || volume.isEjectable || !volume.isRoot
                    VStack(alignment: .leading, spacing: 4) {
                        SidebarRowItem(
                            title: volume.name,
                            icon: volumeIconName(volume),
                            color: volumeIconColor(volume),
                            isSelected: tab.currentURL.standardizedFileURL.path == volume.url.standardizedFileURL.path,
                            trailingIcon: canEject ? "eject.fill" : nil,
                            trailingHelp: canEject ? lang.tr("menu_eject") : nil,
                            trailingAction: canEject ? { viewModel.ejectVolume(volume) } : nil,
                            onTap: {
                                tab.navigateToAsync(url: volume.url, showHidden: viewModel.showHiddenFiles)
                            },
                            contextMenu: {
                                Button(lang.tr("menu_open_in_new_tab")) {
                                    viewModel.addNewTab(url: volume.url)
                                }
                                Button(lang.tr("cmd_properties")) {
                                    viewModel.showProperties(for: FileItem(url: volume.url))
                                }
                                if canEject {
                                    Divider()
                                    Button(lang.tr("menu_eject")) {
                                        viewModel.ejectVolume(volume)
                                    }
                                }
                            }
                        )
                        
                        // Storage capacity meter (Win11 disk bar style)
                        if volume.totalBytes > 0 {
                            VStack(alignment: .leading, spacing: 2) {
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        RoundedRectangle(cornerRadius: 2)
                                            .fill(Color.primary.opacity(0.1))
                                            .frame(height: 4)
                                        
                                        RoundedRectangle(cornerRadius: 2)
                                            .fill(volume.freePercentage < 0.1 ? Color.red : Windows11Theme.accentColor)
                                            .frame(width: geo.size.width * max(0.02, (1.0 - volume.freePercentage)), height: 4)
                                    }
                                }
                                .frame(height: 4)
                                
                                Text(volume.formattedDescription)
                                    .font(.system(size: 9))
                                    .foregroundColor(.secondary)
                            }
                            .padding(.leading, 26)
                            .padding(.bottom, 4)
                        }
                    }
                }
            }
            
            // Section 3: Trash (資源回收筒)
            Section(header: Text(lang.tr("other")).font(.system(size: 11, weight: .bold)).foregroundColor(.secondary)) {
                let trashURL = URL(fileURLWithPath: (NSHomeDirectory() as NSString).appendingPathComponent(".Trash"))
                SidebarRowItem(
                    title: lang.tr("trash"),
                    icon: "trash.fill",
                    color: .gray,
                    isSelected: tab.currentURL.path == trashURL.path,
                    onTap: {
                        tab.navigateToAsync(url: trashURL, showHidden: viewModel.showHiddenFiles)
                    }
                )
            }
        }
        .listStyle(.sidebar)
        .frame(minWidth: 190, idealWidth: 230, maxWidth: 300)
    }
    
    private func volumeIconName(_ volume: VolumeInfo) -> String {
        if volume.isSDCard {
            return "sdcard.fill"
        }
        return volume.isRoot ? "internaldrive.fill" : "externaldrive.fill"
    }
    
    private func volumeIconColor(_ volume: VolumeInfo) -> Color {
        if volume.isSDCard {
            return .orange
        }
        return volume.isRoot ? .indigo : .teal
    }
    
    private func folderDisplayName(url: URL) -> String {
        lang.folderDisplayName(folderName: url.lastPathComponent)
    }
    
    private func folderIconName(url: URL) -> String {
        switch url.lastPathComponent.lowercased() {
        case "desktop": return "display"
        case "documents": return "doc.fill"
        case "downloads": return "arrow.down.circle.fill"
        case "pictures": return "photo.fill"
        case "music": return "music.note"
        case "movies": return "film.fill"
        default: return "folder.fill"
        }
    }
    
    private func folderColor(url: URL) -> Color {
        switch url.lastPathComponent.lowercased() {
        case "desktop": return .blue
        case "documents": return .orange
        case "downloads": return .green
        case "pictures": return .purple
        case "music": return .pink
        case "movies": return .red
        default: return .yellow
        }
    }
}

private struct SidebarRowItem<MenuContent: View>: View {
    let title: String
    let icon: String
    let color: Color
    let isSelected: Bool
    var trailingIcon: String?
    var trailingHelp: String?
    var trailingAction: (() -> Void)?
    let onTap: () -> Void
    let contextMenu: () -> MenuContent
    
    init(
        title: String,
        icon: String,
        color: Color,
        isSelected: Bool,
        trailingIcon: String? = nil,
        trailingHelp: String? = nil,
        trailingAction: (() -> Void)? = nil,
        onTap: @escaping () -> Void,
        @ViewBuilder contextMenu: @escaping () -> MenuContent
    ) {
        self.title = title
        self.icon = icon
        self.color = color
        self.isSelected = isSelected
        self.trailingIcon = trailingIcon
        self.trailingHelp = trailingHelp
        self.trailingAction = trailingAction
        self.onTap = onTap
        self.contextMenu = contextMenu
    }
    
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundColor(color)
                .frame(width: 18)
            
            Text(title)
                .font(.system(size: 12))
                .lineLimit(1)
            
            Spacer()
            
            if let trailingIcon = trailingIcon {
                if let trailingAction = trailingAction {
                    Button(action: trailingAction) {
                        Image(systemName: trailingIcon)
                            .font(.system(size: 10))
                            .foregroundColor(.secondary.opacity(0.75))
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(trailingHelp ?? "")
                } else {
                    Image(systemName: trailingIcon)
                        .font(.system(size: 9))
                        .foregroundColor(.secondary.opacity(0.5))
                }
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(isSelected ? Windows11Theme.selectedBackground : Color.clear)
        .cornerRadius(Windows11Theme.buttonCornerRadius)
        .contentShape(Rectangle())
        .onTapGesture {
            onTap()
        }
        .contextMenu {
            contextMenu()
        }
    }
}

extension SidebarRowItem where MenuContent == EmptyView {
    init(
        title: String,
        icon: String,
        color: Color,
        isSelected: Bool,
        trailingIcon: String? = nil,
        trailingHelp: String? = nil,
        trailingAction: (() -> Void)? = nil,
        onTap: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.color = color
        self.isSelected = isSelected
        self.trailingIcon = trailingIcon
        self.trailingHelp = trailingHelp
        self.trailingAction = trailingAction
        self.onTap = onTap
        self.contextMenu = { EmptyView() }
    }
}
