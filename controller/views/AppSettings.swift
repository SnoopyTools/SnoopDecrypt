//
//  AppSettings.swift
//  SnoopDecrypt
//
//  App-wide settings surfaced from the Files toolbar: self-root, app-name
//  resolution, launch exploit, and accent colour.
//

import SwiftUI

// MARK: - Accent theme

enum AccentTheme: String, CaseIterable, Identifiable {
    case purple, blue, teal, green, orange, pink, red, graphite

    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    var color: Color {
        switch self {
        case .purple:   return .purple
        case .blue:     return .blue
        case .teal:     return .teal
        case .green:    return .green
        case .orange:   return .orange
        case .pink:     return .pink
        case .red:      return .red
        case .graphite: return Color(white: 0.62)
        }
    }

    static func color(for raw: String) -> Color {
        (AccentTheme(rawValue: raw) ?? .purple).color
    }
}

// MARK: - Settings sheet

struct AppSettingsView: View {
    @EnvironmentObject private var mgr: controllermgr
    @Environment(\.dismiss) private var dismiss

    @AppStorage("accentTheme") private var accentRaw = "purple"
    @AppStorage("resolveAppNames") private var resolveAppNames = true
    @AppStorage("autoExploit") private var autoExploit = true
    @AppStorage("showHidden") private var showHidden = true

    private var accent: Color { AccentTheme.color(for: accentRaw) }

    private var kernelFooter: String {
        if mgr.sbxready { return "Kernel exploit active and sandbox escaped." }
        if mgr.dsrunning || mgr.vfsrunning || mgr.sbxrunning { return "Running the exploit chain…" }
        if mgr.dsfailed || mgr.sbxfailed { return "The exploit didn't complete. Tap Run exploit now to retry." }
        return "The exploit hasn't run yet."
    }

    var body: some View {
        NavigationStack {
            Form {
                // Kernel & root
                Section {
                    Toggle(isOn: Binding(
                        get: { mgr.selfRooted },
                        set: { on in on ? mgr.grantSelfRoot { _ in } : mgr.revokeSelfRoot { _ in } }
                    )) {
                        Label("Self Root", systemImage: "person.badge.key.fill")
                    }
                    .disabled(!mgr.dsready)

                    Toggle(isOn: $autoExploit) {
                        Label("Run exploit at launch", systemImage: "bolt.shield.fill")
                    }

                    if !mgr.dsready {
                        Button {
                            mgr.runExploit()
                        } label: {
                            Label(mgr.dsrunning ? "Running exploit…" : "Run exploit now",
                                  systemImage: "play.fill")
                        }
                        .disabled(mgr.dsrunning)
                    }
                } header: {
                    Text("Kernel & Root")
                } footer: {
                    Text(kernelFooter + (autoExploit ? "" : "\nLaunch run is off — applies next launch."))
                }

                // Files
                Section {
                    Toggle(isOn: $resolveAppNames) {
                        Label("Resolve app names", systemImage: "app.badge.fill")
                    }
                    Toggle(isOn: $showHidden) {
                        Label("Show hidden files", systemImage: "eye.fill")
                    }
                } header: {
                    Text("Files")
                } footer: {
                    Text("Resolve shows the real app name for UUID folders. Hidden shows dotfiles.")
                }

                // Appearance
                Section("Accent Colour") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 46), spacing: 14)], spacing: 14) {
                        ForEach(AccentTheme.allCases) { theme in
                            Button {
                                accentRaw = theme.rawValue
                            } label: {
                                Circle()
                                    .fill(theme.color)
                                    .frame(width: 38, height: 38)
                                    .overlay(
                                        Circle().strokeBorder(.white,
                                            lineWidth: accentRaw == theme.rawValue ? 3 : 0)
                                    )
                                    .overlay(
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 14, weight: .bold))
                                            .foregroundColor(.white)
                                            .opacity(accentRaw == theme.rawValue ? 1 : 0)
                                    )
                                    .shadow(color: theme.color.opacity(accentRaw == theme.rawValue ? 0.6 : 0),
                                            radius: 6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section {
                    HStack {
                        Text("SnoopDecrypt"); Spacer()
                        Text("v1.0").foregroundColor(.secondary)
                    }
                    .font(.footnote)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .tint(accent)
        }
        .preferredColorScheme(.dark)
    }
}
