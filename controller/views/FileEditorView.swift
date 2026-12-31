//
//  FileEditorView.swift
//  SnoopDecrypt
//
//  Text/plist editor and a read-only hex viewer.
//

import SwiftUI
import Foundation

struct FileEditorView: View {
    enum Mode { case text, hex }

    let path: String
    let mode: Mode

    @Environment(\.dismiss) private var dismiss
    @AppStorage("accentTheme") private var accentRaw = "purple"
    private var accent: Color { AccentTheme.color(for: accentRaw) }

    @State private var text = ""
    @State private var hexText = ""
    @State private var loaded = false
    @State private var dirty = false
    @State private var isPlist = false
    @State private var errorMsg: String?

    var body: some View {
        Group {
            if mode == .text {
                TextEditor(text: $text)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundColor(.white)
                    .scrollContentBackground(.hidden)
                    .background(Color.black)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onChange(of: text) { _, _ in if loaded { dirty = true } }
            } else {
                ScrollView {
                    Text(hexText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.white.opacity(0.85))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .background(Color.black)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle((path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if mode == .text {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Save") { save() }.disabled(!dirty)
                }
            }
        }
        .onAppear(perform: load)
        .alert("Couldn't save", isPresented: Binding(get: { errorMsg != nil },
                                                     set: { if !$0 { errorMsg = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorMsg ?? "") }
        .tint(accent)
    }

    private func load() {
        guard !loaded else { return }
        defer { loaded = true }
        guard let data = FileManager.default.contents(atPath: path) else { return }
        if mode == .hex {
            hexText = Self.hexDump(data.prefix(64 * 1024))
            return
        }
        // text / plist
        if (path as NSString).pathExtension.lowercased() == "plist",
           let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let xml = try? PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0),
           let s = String(data: xml, encoding: .utf8) {
            isPlist = true
            text = s
        } else {
            text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        }
    }

    private func save() {
        do {
            let data: Data
            if isPlist {
                guard let d = text.data(using: .utf8),
                      let obj = try? PropertyListSerialization.propertyList(from: d, options: [], format: nil) else {
                    errorMsg = "The plist text isn't valid — check the XML."
                    return
                }
                data = try PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0)
            } else {
                data = Data(text.utf8)
            }
            try data.write(to: URL(fileURLWithPath: path))
            dirty = false
            dismiss()
        } catch {
            errorMsg = error.localizedDescription
        }
    }

    static func hexDump(_ data: Data) -> String {
        var out = ""
        var i = 0
        let bytes = [UInt8](data)
        while i < bytes.count {
            let row = bytes[i..<min(i + 16, bytes.count)]
            let off = String(format: "%08X  ", i)
            var hex = ""
            var asc = ""
            for (j, b) in row.enumerated() {
                hex += String(format: "%02X ", b)
                if j == 7 { hex += " " }
                asc += (b >= 32 && b < 127) ? String(UnicodeScalar(b)) : "."
            }
            hex = hex.padding(toLength: 50, withPad: " ", startingAt: 0)
            out += off + hex + " " + asc + "\n"
            i += 16
        }
        if data.count >= 64 * 1024 { out += "\n… (truncated at 64 KB)" }
        return out
    }
}
