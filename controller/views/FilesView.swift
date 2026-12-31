//
//  FilesView.swift
//  SnoopDecrypt
//
//  The app's main screen: a modern filesystem browser. With the sandbox
//  escape / self-root (granted at launch) the standard file APIs reach the
//  whole device, so this behaves like a lightweight Filza.
//

import SwiftUI
import UIKit

// MARK: - Model

private enum FileKind {
    case folder, image, archive, binary, text, audio, video, plist, code, other

    static func of(path: String, isDir: Bool) -> FileKind {
        if isDir { return .folder }
        switch (path as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp", "icns": return .image
        case "zip", "ipa", "deb", "tar", "gz", "7z", "rar", "xz", "bz2": return .archive
        case "dylib", "framework", "a", "o", "so", "bin": return .binary
        case "txt", "log", "md", "csv", "cfg", "conf", "ini", "yml", "yaml", "json": return .text
        case "mp3", "wav", "aac", "m4a", "caf", "flac", "aiff": return .audio
        case "mp4", "mov", "m4v", "avi", "mkv", "ts": return .video
        case "plist", "strings", "entitlements": return .plist
        case "swift", "m", "mm", "h", "c", "cpp", "sh", "py", "js", "html", "css": return .code
        default: return .other
        }
    }

    var symbol: String {
        switch self {
        case .folder:  return "folder.fill"
        case .image:   return "photo.fill"
        case .archive: return "doc.zipper"
        case .binary:  return "gearshape.2.fill"
        case .text:    return "doc.text.fill"
        case .audio:   return "music.note"
        case .video:   return "film.fill"
        case .plist:   return "list.bullet.rectangle.fill"
        case .code:    return "chevron.left.forwardslash.chevron.right"
        case .other:   return "doc.fill"
        }
    }

    var tint: Color {
        switch self {
        case .folder:  return .purple
        case .image:   return .green
        case .archive: return .orange
        case .binary:  return .red
        case .text:    return .blue
        case .audio:   return .pink
        case .video:   return .indigo
        case .plist:   return .teal
        case .code:    return .cyan
        case .other:   return Color(white: 0.6)
        }
    }

    var isArchive: Bool { self == .archive }
}

private struct FSItem: Identifiable {
    let id: String
    let name: String
    let path: String
    let isDir: Bool
    let size: Int64
    let modified: Date?
    let kind: FileKind
    let symlink: Bool
    var display: String? = nil
}

// MARK: - Clipboard (copy / move)

final class FileClipboard: ObservableObject {
    static let shared = FileClipboard()
    @Published var paths: [String] = []
    @Published var isMove = false
    func set(_ p: [String], move: Bool) { paths = p; isMove = move }
    func clear() { paths = []; isMove = false }
}

// MARK: - Listing / file helpers

private enum FS {
    static func list(_ dir: String, resolveNames: Bool = true) -> [FSItem] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        var items: [FSItem] = []
        for name in names {
            let full = (dir as NSString).appendingPathComponent(name)
            var isDirObjC: ObjCBool = false
            _ = fm.fileExists(atPath: full, isDirectory: &isDirObjC)
            let attrs = try? fm.attributesOfItem(atPath: full)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let mod = attrs?[.modificationDate] as? Date
            let isSym = (attrs?[.type] as? FileAttributeType) == .typeSymbolicLink
            let isDir = isDirObjC.boolValue
            let display = (resolveNames && isDir && isUUID(name)) ? resolveAppName(full) : nil
            items.append(FSItem(id: full, name: name, path: full,
                                isDir: isDir, size: size, modified: mod,
                                kind: FileKind.of(path: full, isDir: isDir),
                                symlink: isSym, display: display))
        }
        return items.sorted {
            if $0.isDir != $1.isDir { return $0.isDir && !$1.isDir }
            let a = $0.display ?? $0.name, b = $1.display ?? $1.name
            return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
        }
    }

    static func isUUID(_ s: String) -> Bool { s.count == 36 && UUID(uuidString: s) != nil }

    static func resolveAppName(_ dir: String) -> String? {
        let fm = FileManager.default
        if let kids = try? fm.contentsOfDirectory(atPath: dir),
           let app = kids.first(where: { ($0 as NSString).pathExtension == "app" }) {
            let info = dir + "/" + app + "/Info.plist"
            if let d = NSDictionary(contentsOfFile: info) {
                if let n = d["CFBundleDisplayName"] as? String, !n.isEmpty { return n }
                if let n = d["CFBundleName"] as? String, !n.isEmpty { return n }
            }
            return (app as NSString).deletingPathExtension
        }
        let meta = dir + "/.com.apple.mobile_container_manager.metadata.plist"
        if let d = NSDictionary(contentsOfFile: meta),
           let bid = d["MCMMetadataIdentifier"] as? String, !bid.isEmpty {
            return bundleDisplayName(forBundleID: bid) ?? bid
        }
        return nil
    }

    private static let cacheLock = NSLock()
    private static var bundleNames: [String: String]?

    static func bundleDisplayName(forBundleID bid: String) -> String? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if bundleNames == nil { bundleNames = scanBundleNames() }
        return bundleNames?[bid]
    }

    private static func scanBundleNames() -> [String: String] {
        var map: [String: String] = [:]
        let fm = FileManager.default
        let root = "/var/containers/Bundle/Application"
        guard let uuids = try? fm.contentsOfDirectory(atPath: root) else { return map }
        for u in uuids {
            let dir = root + "/" + u
            guard let kids = try? fm.contentsOfDirectory(atPath: dir),
                  let app = kids.first(where: { ($0 as NSString).pathExtension == "app" }),
                  let d = NSDictionary(contentsOfFile: dir + "/" + app + "/Info.plist"),
                  let bid = d["CFBundleIdentifier"] as? String else { continue }
            let name = (d["CFBundleDisplayName"] as? String)
                ?? (d["CFBundleName"] as? String)
                ?? (app as NSString).deletingPathExtension
            map[bid] = name
        }
        return map
    }

    static func sizeString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func dateString(_ date: Date?) -> String {
        guard let date else { return "" }
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short
        return f.string(from: date)
    }

    /// Cumulative absolute paths, e.g. "/var/mobile" -> ["/var", "/var/mobile"].
    static func pathStack(for p: String) -> [String] {
        let comps = p.split(separator: "/").map(String.init)
        var acc = ""; var res: [String] = []
        for c in comps { acc += "/" + c; res.append(acc) }
        return res
    }

    static func uniqueDest(dir: String, name: String) -> String {
        let fm = FileManager.default
        var candidate = (dir as NSString).appendingPathComponent(name)
        if !fm.fileExists(atPath: candidate) { return candidate }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        while true {
            let nn = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            candidate = (dir as NSString).appendingPathComponent(nn)
            if !fm.fileExists(atPath: candidate) { return candidate }
            n += 1
        }
    }

    static func addToZip(_ w: ZipWriter, path: String, base: String) {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        if isDir.boolValue {
            w.addDirectory(base)
            let kids = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
            for k in kids { addToZip(w, path: (path as NSString).appendingPathComponent(k), base: base + "/" + k) }
        } else if let d = try? Data(contentsOf: URL(fileURLWithPath: path)) {
            w.addFile(base, data: d)
        }
    }

    static func permInfo(_ path: String) -> (mode: String, owner: String) {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return ("—", "—") }
        let perm = (a[.posixPermissions] as? NSNumber)?.intValue ?? 0
        let owner = (a[.ownerAccountName] as? String)
            ?? (a[.ownerAccountID] as? NSNumber)?.stringValue ?? "?"
        let group = (a[.groupOwnerAccountName] as? String) ?? ""
        let oct = String(format: "%03o", perm & 0o777)
        return ("\(rwx(perm)) (\(oct))", group.isEmpty ? owner : "\(owner):\(group)")
    }

    private static func rwx(_ p: Int) -> String {
        var s = ""
        for shift in [6, 3, 0] {
            let g = (p >> shift) & 7
            s += (g & 4 != 0) ? "r" : "-"
            s += (g & 2 != 0) ? "w" : "-"
            s += (g & 1 != 0) ? "x" : "-"
        }
        return s
    }
}

// MARK: - Palette

private enum Pal {
    static let bg = Color.black
    static let card = Color(white: 0.11)
    static let cardHi = Color(white: 0.16)
    static let stroke = Color.white.opacity(0.07)
}

// MARK: - Tab root

struct FilesView: View {
    @EnvironmentObject private var mgr: controllermgr
    @AppStorage("accentTheme") private var accentRaw = "purple"

    @State private var stack: [String] = []
    @State private var showSettings = false
    @State private var showAppDecrypt = false

    var body: some View {
        NavigationStack(path: $stack) {
            DirectoryView(path: "/", isRoot: true, stack: $stack,
                          showSettings: $showSettings, showAppDecrypt: $showAppDecrypt)
                .environmentObject(mgr)
                .navigationDestination(for: String.self) { p in
                    DirectoryView(path: p, isRoot: false, stack: $stack,
                                  showSettings: .constant(false), showAppDecrypt: .constant(false))
                        .environmentObject(mgr)
                }
        }
        .tint(AccentTheme.color(for: accentRaw))
        .sheet(isPresented: $showSettings) { AppSettingsView().environmentObject(mgr) }
        .fullScreenCover(isPresented: $showAppDecrypt) {
            AppDecryptView(onOpenPath: { p in
                showAppDecrypt = false
                stack = FS.pathStack(for: p)
            }).environmentObject(mgr)
        }
    }
}

// MARK: - Directory

private struct DirectoryView: View {
    @EnvironmentObject private var mgr: controllermgr
    @ObservedObject private var clip = FileClipboard.shared

    let path: String
    let isRoot: Bool
    @Binding var stack: [String]
    @Binding var showSettings: Bool
    @Binding var showAppDecrypt: Bool

    @State private var items: [FSItem] = []
    @State private var search = ""
    @State private var loaded = false

    @State private var renaming: FSItem?
    @State private var renameText = ""
    @State private var newFolder = false
    @State private var newFolderName = ""
    @State private var gotoPath = false
    @State private var gotoText = ""
    @State private var pendingDelete: FSItem?
    @State private var pendingBulkDelete = false
    @State private var shareURL: URL?
    @State private var fileToOpen: FSItem?

    @State private var selectMode = false
    @State private var selected: Set<String> = []

    @AppStorage("accentTheme") private var accentRaw = "purple"
    @AppStorage("resolveAppNames") private var resolveAppNames = true
    @AppStorage("showHidden") private var showHidden = true
    @AppStorage("favPaths") private var favRaw = "[]"
    private var accent: Color { AccentTheme.color(for: accentRaw) }

    private let shortcuts: [(String, String, String, Color)] = [
        ("Root", "/", "externaldrive.fill", .purple),
        ("var", "/var", "shippingbox.fill", .blue),
        ("Apps", "/var/containers/Bundle/Application", "app.badge.fill", .green),
        ("Mobile", "/var/mobile", "person.crop.circle.fill", .orange),
        ("Docs", "/var/mobile/Documents", "doc.on.doc.fill", .teal),
        ("tmp", "/tmp", "clock.arrow.circlepath", .pink)
    ]

    var filtered: [FSItem] {
        var r = items
        if !showHidden { r = r.filter { !$0.name.hasPrefix(".") } }
        if !search.isEmpty {
            r = r.filter {
                $0.name.localizedCaseInsensitiveContains(search) ||
                ($0.display?.localizedCaseInsensitiveContains(search) ?? false)
            }
        }
        return r
    }

    private var navTitle: String {
        if isRoot { return "SnoopDecrypt" }
        let last = (path as NSString).lastPathComponent
        if FS.isUUID(last) { return FS.resolveAppName(path) ?? last }
        return last
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                breadcrumbBar
                if isRoot {
                    if !favList().isEmpty { favouritesStrip }
                    shortcutsStrip
                }
                if filtered.isEmpty { emptyState }
                else { ForEach(filtered) { rowCard($0) } }
            }
            .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 40)
        }
        .background(Pal.bg.ignoresSafeArea())
        .scrollDismissesKeyboard(.immediately)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search this folder")
        .refreshable { reload() }
        .navigationTitle(navTitle)
        .navigationBarTitleDisplayMode(isRoot ? .large : .inline)
        .toolbar { toolbarContent }
        .safeAreaInset(edge: .bottom) { if selectMode { selectionBar } }
        .sheet(item: $fileToOpen) { FileDetailView(item: $0).environmentObject(mgr) }
        .onChange(of: resolveAppNames) { _, _ in reload() }
        .onAppear { if !loaded { reload() } }
        .alert("New Folder", isPresented: $newFolder) {
            TextField("Name", text: $newFolderName)
            Button("Create") { createFolder() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Go to Path", isPresented: $gotoPath) {
            TextField("/var/mobile", text: $gotoText)
            Button("Go") { stack = FS.pathStack(for: gotoText.trimmingCharacters(in: .whitespaces)) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") { commitRename() }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert("Delete \(pendingDelete?.name ?? "")?",
               isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete", role: .destructive) { commitDelete() }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { Text("This can't be undone.") }
        .alert("Delete \(selected.count) items?", isPresented: $pendingBulkDelete) {
            Button("Delete", role: .destructive) { commitBulkDelete() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This can't be undone.") }
        .sheet(isPresented: Binding(get: { shareURL != nil }, set: { if !$0 { shareURL = nil } })) {
            if let u = shareURL { ShareSheet(url: u) }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if selectMode {
            ToolbarItem(placement: .navigationBarLeading) { Button("Done") { exitSelect() } }
            ToolbarItem(placement: .principal) {
                Text("\(selected.count) selected").font(.headline).foregroundColor(.white)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(selected.count == filtered.count ? "None" : "All") { toggleAll() }
            }
        } else {
            if isRoot {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape.fill") }
                }
                ToolbarItem(placement: .navigationBarLeading) { rootStatusChip }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showAppDecrypt = true } label: { Image(systemName: "lock.open.fill") }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) { folderMenu }
        }
    }

    private var folderMenu: some View {
        Menu {
            Button { newFolderName = ""; newFolder = true } label: {
                Label("New Folder", systemImage: "folder.badge.plus")
            }
            Button { gotoText = path; gotoPath = true } label: {
                Label("Go to Path", systemImage: "arrow.right.circle")
            }
            Button { enterSelect() } label: { Label("Select", systemImage: "checkmark.circle") }
            if !clip.paths.isEmpty {
                Button { paste() } label: {
                    Label("Paste (\(clip.paths.count))", systemImage: "doc.on.clipboard")
                }
            }
        } label: { Image(systemName: "ellipsis.circle") }
    }

    private var selectionBar: some View {
        HStack(spacing: 0) {
            barButton("Copy", "doc.on.doc") { clip.set(Array(selected), move: false); exitSelect() }
            barButton("Move", "scissors") { clip.set(Array(selected), move: true); exitSelect() }
            barButton("Zip", "doc.zipper") { compress(Array(selected)); exitSelect() }
            barButton("Delete", "trash", destructive: true) { pendingBulkDelete = true }
        }
        .padding(.vertical, 6)
        .background(.ultraThinMaterial)
    }

    private func barButton(_ title: String, _ icon: String,
                           destructive: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 18))
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .foregroundColor(destructive ? .red : accent)
        }
        .disabled(selected.isEmpty)
        .opacity(selected.isEmpty ? 0.4 : 1)
    }

    // MARK: Breadcrumb / shortcuts / favourites

    private var breadcrumbBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("/", target: [])
                ForEach(FS.pathStack(for: path), id: \.self) { full in
                    Image(systemName: "chevron.right").font(.system(size: 9)).foregroundColor(.gray.opacity(0.5))
                    chip((full as NSString).lastPathComponent, target: FS.pathStack(for: full))
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func chip(_ label: String, target: [String]) -> some View {
        let isCurrent = target == FS.pathStack(for: path)
        return Button { stack = target } label: {
            Text(label).font(.caption).lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(isCurrent ? accent.opacity(0.3) : Pal.cardHi))
                .foregroundColor(.white)
        }
        .buttonStyle(.plain)
    }

    private var shortcutsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(shortcuts, id: \.1) { sc in
                    Button { stack = FS.pathStack(for: sc.1) } label: {
                        VStack(spacing: 7) {
                            Image(systemName: sc.2).font(.system(size: 19)).foregroundColor(sc.3)
                                .frame(width: 52, height: 52)
                                .background(sc.3.opacity(0.16))
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            Text(sc.0).font(.caption2).foregroundColor(.gray)
                        }
                    }.buttonStyle(.plain)
                }
            }.padding(.vertical, 4)
        }
    }

    private var favouritesStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("FAVOURITES").font(.caption2).foregroundColor(.gray).padding(.leading, 4)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(favList(), id: \.self) { p in
                        Button { stack = FS.pathStack(for: p) } label: {
                            VStack(spacing: 7) {
                                Image(systemName: "star.fill").font(.system(size: 17)).foregroundColor(.yellow)
                                    .frame(width: 52, height: 52)
                                    .background(Color.yellow.opacity(0.14))
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                Text((p as NSString).lastPathComponent).font(.caption2)
                                    .foregroundColor(.gray).lineLimit(1).frame(width: 60)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) { toggleFav(p) } label: {
                                Label("Remove", systemImage: "star.slash")
                            }
                        }
                    }
                }.padding(.vertical, 2)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: loaded ? (search.isEmpty ? "folder" : "magnifyingglass") : "hourglass")
                .font(.system(size: 30)).foregroundColor(.gray.opacity(0.5))
            Text(loaded ? (search.isEmpty ? "Empty folder" : "No matches") : "Loading…")
                .font(.footnote).foregroundColor(.gray)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 50)
    }

    // MARK: Rows

    @ViewBuilder
    private func rowCard(_ item: FSItem) -> some View {
        if selectMode {
            Button { toggleSelect(item) } label: { rowContent(item, selected: selected.contains(item.path)) }
                .buttonStyle(.plain)
        } else if item.isDir {
            NavigationLink(value: item.path) { rowContent(item, selected: false) }
                .buttonStyle(.plain)
                .contextMenu { ctxMenu(item) }
        } else {
            Button { fileToOpen = item } label: { rowContent(item, selected: false) }
                .buttonStyle(.plain)
                .contextMenu { ctxMenu(item) }
        }
    }

    private func rowContent(_ item: FSItem, selected isSel: Bool) -> some View {
        let isApp = item.display != nil
        let sym = isApp ? "app.badge.fill" : item.kind.symbol
        let tint = isApp ? accent : item.kind.tint
        return HStack(spacing: 13) {
            if selectMode {
                Image(systemName: isSel ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20)).foregroundColor(isSel ? accent : .gray)
            }
            Image(systemName: sym)
                .font(.system(size: 18)).foregroundColor(tint)
                .frame(width: 44, height: 44)
                .background(tint.opacity(0.16))
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    if item.symlink {
                        Image(systemName: "arrowshape.turn.up.right.fill")
                            .font(.system(size: 8)).foregroundColor(.white)
                            .padding(3).background(Circle().fill(Color.black.opacity(0.7)))
                            .offset(x: 3, y: 3)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.display ?? item.name).font(.body).foregroundColor(.white)
                    .lineLimit(1).truncationMode(.middle)
                Text(subtitle(item)).font(.caption2).foregroundColor(.gray)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if !selectMode {
                Image(systemName: item.isDir ? "chevron.right" : "ellipsis")
                    .font(.caption).foregroundColor(.gray.opacity(0.5))
            }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Pal.card)
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Pal.stroke, lineWidth: 1)))
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func ctxMenu(_ item: FSItem) -> some View {
        Button { clip.set([item.path], move: false) } label: { Label("Copy", systemImage: "doc.on.doc") }
        Button { clip.set([item.path], move: true) } label: { Label("Move", systemImage: "scissors") }
        if !item.isDir {
            Button { shareURL = URL(fileURLWithPath: item.path) } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
        if item.kind.isArchive {
            Button { extract(item) } label: { Label("Extract Here", systemImage: "arrow.down.doc") }
        }
        Button { compress([item.path]) } label: { Label("Compress", systemImage: "doc.zipper") }
        Button { renameText = item.name; renaming = item } label: { Label("Rename", systemImage: "pencil") }
        Button { UIPasteboard.general.string = item.path } label: { Label("Copy Path", systemImage: "doc.on.clipboard") }
        if item.isDir {
            Button { toggleFav(item.path) } label: {
                Label(isFav(item.path) ? "Remove Favourite" : "Add Favourite",
                      systemImage: isFav(item.path) ? "star.slash" : "star")
            }
        }
        Button(role: .destructive) { pendingDelete = item } label: { Label("Delete", systemImage: "trash") }
    }

    private var rootStatusChip: some View {
        let (text, color, icon): (String, Color, String) = {
            if mgr.sbxready { return ("root", .green, "checkmark.shield.fill") }
            if mgr.dsrunning || mgr.vfsrunning || mgr.sbxrunning { return ("rooting…", .orange, "hourglass") }
            if mgr.dsfailed || mgr.sbxfailed { return ("no root", .red, "xmark.shield.fill") }
            return ("idle", .gray, "shield")
        }()
        return HStack(spacing: 5) {
            Image(systemName: icon).font(.caption2)
            Text(text).font(.caption2.weight(.semibold))
        }
        .foregroundColor(color)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(Capsule().fill(color.opacity(0.15)))
    }

    private func subtitle(_ item: FSItem) -> String {
        if item.display != nil { return item.name }
        let d = FS.dateString(item.modified)
        if item.isDir { return d.isEmpty ? "Folder" : "Folder · \(d)" }
        let s = FS.sizeString(item.size)
        return d.isEmpty ? s : "\(s) · \(d)"
    }

    // MARK: Favourites store

    private func favList() -> [String] {
        (try? JSONDecoder().decode([String].self, from: Data(favRaw.utf8))) ?? []
    }
    private func isFav(_ p: String) -> Bool { favList().contains(p) }
    private func toggleFav(_ p: String) {
        var a = favList()
        if let i = a.firstIndex(of: p) { a.remove(at: i) } else { a.append(p) }
        favRaw = String(data: (try? JSONEncoder().encode(a)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
    }

    // MARK: Selection

    private func enterSelect() { selectMode = true; selected = [] }
    private func exitSelect() { selectMode = false; selected = [] }
    private func toggleSelect(_ item: FSItem) {
        if selected.contains(item.path) { selected.remove(item.path) } else { selected.insert(item.path) }
    }
    private func toggleAll() {
        if selected.count == filtered.count { selected = [] }
        else { selected = Set(filtered.map { $0.path }) }
    }

    // MARK: Actions

    private func reload() {
        let p = path, resolve = resolveAppNames
        DispatchQueue.global(qos: .userInitiated).async {
            let result = FS.list(p, resolveNames: resolve)
            DispatchQueue.main.async { items = result; loaded = true }
        }
    }

    private func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        try? FileManager.default.createDirectory(
            atPath: (path as NSString).appendingPathComponent(name), withIntermediateDirectories: false)
        reload()
    }

    private func commitRename() {
        guard let item = renaming else { return }
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renaming = nil
        guard !name.isEmpty, name != item.name else { return }
        try? FileManager.default.moveItem(atPath: item.path,
                                          toPath: (path as NSString).appendingPathComponent(name))
        reload()
    }

    private func commitDelete() {
        guard let item = pendingDelete else { return }
        pendingDelete = nil
        try? FileManager.default.removeItem(atPath: item.path)
        reload()
    }

    private func commitBulkDelete() {
        let targets = Array(selected)
        exitSelect()
        DispatchQueue.global(qos: .userInitiated).async {
            for p in targets { try? FileManager.default.removeItem(atPath: p) }
            DispatchQueue.main.async { reload() }
        }
    }

    private func paste() {
        let dest = path, targets = clip.paths, move = clip.isMove
        DispatchQueue.global(qos: .userInitiated).async {
            for src in targets {
                let d = FS.uniqueDest(dir: dest, name: (src as NSString).lastPathComponent)
                if move { try? FileManager.default.moveItem(atPath: src, toPath: d) }
                else { try? FileManager.default.copyItem(atPath: src, toPath: d) }
            }
            DispatchQueue.main.async { if move { clip.clear() }; reload() }
        }
    }

    private func extract(_ item: FSItem) {
        let src = item.path, dir = path
        let baseName = (item.name as NSString).deletingPathExtension
        DispatchQueue.global(qos: .userInitiated).async {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: src)),
                  let zip = try? ZipArchive(data: data) else {
                DispatchQueue.main.async { reload() }; return
            }
            let outRoot = FS.uniqueDest(dir: dir, name: baseName)
            try? FileManager.default.createDirectory(atPath: outRoot, withIntermediateDirectories: true)
            for e in zip.entries {
                let target = (outRoot as NSString).appendingPathComponent(e.path)
                if e.isDirectory {
                    try? FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true)
                } else {
                    try? FileManager.default.createDirectory(
                        atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    if let d = try? zip.extract(e) { try? d.write(to: URL(fileURLWithPath: target)) }
                }
            }
            DispatchQueue.main.async { reload() }
        }
    }

    private func compress(_ targets: [String]) {
        guard !targets.isEmpty else { return }
        let dir = path
        let outName = targets.count == 1
            ? (targets[0] as NSString).lastPathComponent + ".zip" : "Archive.zip"
        DispatchQueue.global(qos: .userInitiated).async {
            let w = ZipWriter()
            for p in targets { FS.addToZip(w, path: p, base: (p as NSString).lastPathComponent) }
            let dest = FS.uniqueDest(dir: dir, name: outName)
            try? w.finalize().write(to: URL(fileURLWithPath: dest))
            DispatchQueue.main.async { reload() }
        }
    }
}

// MARK: - File detail / preview (sheet)

private struct FileDetailView: View {
    @EnvironmentObject private var mgr: controllermgr
    @Environment(\.dismiss) private var dismiss
    let item: FSItem

    @AppStorage("accentTheme") private var accentRaw = "purple"
    private var accent: Color { AccentTheme.color(for: accentRaw) }

    @State private var showShare = false
    @State private var textBody: String?
    @State private var image: UIImage?
    @State private var tooBig = false

    private var canEdit: Bool {
        [.text, .code, .plist].contains(item.kind)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    infoCard
                    actionButtons
                    previewSection
                }
                .padding()
            }
            .background(Pal.bg.ignoresSafeArea())
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { Button("Done") { dismiss() } }
            }
            .tint(accent)
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: loadPreview)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: item.kind.symbol)
                .font(.system(size: 26)).foregroundColor(item.kind.tint)
                .frame(width: 58, height: 58)
                .background(item.kind.tint.opacity(0.16))
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.headline).foregroundColor(.white).lineLimit(2)
                Text(FS.sizeString(item.size)).font(.caption).foregroundColor(.gray)
            }
            Spacer()
        }
    }

    private var infoCard: some View {
        let perm = FS.permInfo(item.path)
        return VStack(spacing: 0) {
            infoRow("Path", item.path, mono: true)
            Divider().overlay(Pal.stroke)
            infoRow("Modified", FS.dateString(item.modified).isEmpty ? "—" : FS.dateString(item.modified))
            Divider().overlay(Pal.stroke)
            infoRow("Perms", perm.mode, mono: true)
            Divider().overlay(Pal.stroke)
            infoRow("Owner", perm.owner)
        }
        .padding(13)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Pal.card))
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            if canEdit {
                NavigationLink {
                    FileEditorView(path: item.path, mode: .text)
                } label: {
                    Label("Edit", systemImage: "pencil")
                        .frame(maxWidth: .infinity).padding()
                        .background(accent).foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            HStack(spacing: 10) {
                NavigationLink {
                    FileEditorView(path: item.path, mode: .hex)
                } label: {
                    Label("Hex", systemImage: "number")
                        .frame(maxWidth: .infinity).padding()
                        .background(Pal.cardHi).foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                Button { showShare = true } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity).padding()
                        .background(Pal.cardHi).foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .sheet(isPresented: $showShare) { ShareSheet(url: URL(fileURLWithPath: item.path)) }
            }
        }
    }

    @ViewBuilder
    private var previewSection: some View {
        if let image {
            Text("PREVIEW").font(.caption2).foregroundColor(.gray)
            Image(uiImage: image).resizable().scaledToFit()
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else if let textBody {
            Text("PREVIEW").font(.caption2).foregroundColor(.gray)
            Text(textBody)
                .font(.system(.caption2, design: .monospaced)).foregroundColor(.white.opacity(0.85))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Pal.card))
        } else if tooBig {
            Text("No inline preview — use Hex or Share.").font(.caption).foregroundColor(.gray)
        }
    }

    private func infoRow(_ label: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .top) {
            Text(label).font(.caption).foregroundColor(.gray).frame(width: 72, alignment: .leading)
            Text(value)
                .font(mono ? .system(.caption2, design: .monospaced) : .caption)
                .foregroundColor(.white.opacity(0.9))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(.vertical, 6)
    }

    private func loadPreview() {
        let limit: Int64 = 2_000_000
        if item.kind == .image, item.size < 20_000_000, let img = UIImage(contentsOfFile: item.path) {
            image = img; return
        }
        if canEdit, item.size < limit,
           let data = FileManager.default.contents(atPath: item.path),
           let str = String(data: data, encoding: .utf8) {
            textBody = str; return
        }
        tooBig = true
    }
}
