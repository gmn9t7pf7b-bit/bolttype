import AppKit
import SwiftUI

/// Compact menu-bar panel: status, how to dictate, last text, quick actions.
struct MenuPopoverView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var controller: DictationController
    @ObservedObject var status: AppStatus
    var openSettings: (SettingsPane) -> Void
    var close: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                AppMark(size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(Brand.name).font(.system(size: 14, weight: .semibold))
                    Text(statusText).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { openSettings(.general) } label: {
                    Image(systemName: "gearshape").font(.system(size: 14, weight: .medium))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .help("Einstellungen")
            }

            card {
                HStack(spacing: 12) {
                    Button { controller.toggle(); close() } label: {
                        Image(systemName: controller.isBusy ? "stop.fill" : "mic.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(DS.accent))
                            .shadow(color: Color.blue.opacity(0.35), radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            if settings.holdKey != .none { KeyCap(settings.holdKey.short) }
                            Text("halten und sprechen").font(.system(size: 12.5, weight: .medium))
                        }
                        if let hk = settings.toggleHotkey {
                            HStack(spacing: 5) {
                                KeyCap(hk.display)
                                Text("Start / Stopp").font(.system(size: 12.5)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }

            if let last = controller.lastText {
                card {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Letzter Text").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(last, forType: .string)
                                copied = true
                            } label: {
                                Label(copied ? "Kopiert" : "Kopieren", systemImage: copied ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                        }
                        Text(last).font(.system(size: 12.5)).lineLimit(4).textSelection(.enabled)
                    }
                }
            }

            Button { openSettings(.recognition) } label: {
                card {
                    HStack(spacing: 10) {
                        SettingsIcon(symbol: "waveform", color: .blue, size: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(settings.model).font(.system(size: 12.5, weight: .medium))
                            Text("\(settings.provider == .custom ? "Eigener Endpunkt" : settings.provider.title)\(settings.useLive ? " · Live" : "") · \(languageName)\(settings.postEnabled ? " · \(settings.defaultMode.name)" : "")")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                    }
                }
            }
            .buttonStyle(.plain)

            HStack {
                Button("Verlauf") { openSettings(.history) }
                Button("Einstellungen") { openSettings(.general) }
                Button("Feedback") { close(); FeedbackWindow.shared.show() }
                    .help("Fehler, Wunsch oder Sicherheitsproblem melden")
                Spacer()
                Button("Beenden") { NSApp.terminate(nil) }
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
        }
        .padding(14)
        .frame(width: 320)
        .onAppear { copied = false; status.refresh() }
    }

    private var languageName: String {
        switch settings.language {
        case "de": return "Deutsch"
        case "en": return "Englisch"
        default: return "Sprache automatisch"
        }
    }

    private var statusText: String {
        if (Keychain.get(settings.provider.keychainAccount) ?? "").isEmpty { return "API-Key fehlt" }
        if !status.accessibility { return "Bedienungshilfen-Freigabe fehlt" }
        if status.mic != .authorized { return "Mikrofon-Freigabe fehlt" }
        switch controller.phase {
        case .recording: return "Hört zu …"
        case .transcribing: return "Erkennt …"
        default: return "Bereit"
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
    }
}
