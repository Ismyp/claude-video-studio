import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var store: StudioStore
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            // Top-Toolbar
            HStack(spacing: 12) {
                Button {
                    chooseProjectOrTimeline()
                } label: {
                    Label(store.timeline?.projekt ?? "Projekt öffnen …", systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .keyboardShortcut("o", modifiers: [.command])
                .help("Projektordner oder studio/timeline.json öffnen (⌘O)")

                if store.timelineURL != nil {
                    Button {
                        store.reloadTimeline()
                    } label: {
                        Label("Neu laden", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut("r", modifiers: [.command])
                    .help("timeline.json sofort neu laden (⌘R) – passiert sonst auch automatisch")
                }

                Spacer()

                if store.isExporting {
                    HStack(spacing: 8) {
                        ProgressView(value: store.exportProgress)
                            .frame(width: 120)
                        Text(store.exportStatus)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.cyan)
                    }
                } else {
                    Text(store.statusMessage)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if let exported = store.lastExportURL {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([exported])
                        } label: {
                            Label("Im Finder", systemImage: "magnifyingglass.circle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Button {
                    store.startExport(alsoCopyToDownloads: true)
                } label: {
                    Label("1:1 Export", systemImage: "square.and.arrow.up.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(store.timeline == nil || store.isExporting)
                .help("Exportiert exakt diese Vorschau per Apple VideoToolbox nach fertig/ + ~/Downloads")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(red: 0.14, green: 0.15, blue: 0.18))

            if let err = store.errorMessage {
                HStack {
                    Image(systemName: "exclamationmark.octagon.fill")
                    Text(err).font(.system(size: 12)).lineLimit(2)
                    Spacer()
                    Button("Schließen") { store.errorMessage = nil }.buttonStyle(.bordered)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.85))
                .foregroundStyle(.white)
            }

            Divider()

            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    PlayerStageView(store: store, onOpenProject: chooseProjectOrTimeline)
                    Divider()
                    TimelineBarView(store: store)
                }
                Divider()
                InspectorSidebarView(store: store)
            }
        }
        .preferredColorScheme(.dark)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.cyan, lineWidth: 3)
                    .background(Color.cyan.opacity(0.10))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    store.openProjectOrTimeline(at: url)
                }
            }
            return true
        }
        .sheet(isPresented: $store.showNoteSheet) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Notiz bei \(TimeFormatter.mmss(store.currentTime))")
                    .font(.headline)
                if let s = store.currentSentence {
                    Text("Satz #\(s.nr): \(s.text)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                TextField("Was soll Claude hier ändern? (z. B. Satz raus / Pause kürzer / Bildschirm zeigen)", text: $store.draftNoteText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(3...6)
                HStack {
                    Spacer()
                    Button("Abbrechen") { store.showNoteSheet = false }
                        .keyboardShortcut(.escape, modifiers: [])
                    Button("Speichern") { store.addNote(text: store.draftNoteText) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: [.command])
                }
            }
            .padding(20)
            .frame(width: 440)
        }
    }

    func chooseProjectOrTimeline() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "Wähle einen Projektordner (z. B. projekte/mein-video) oder direkt eine timeline.json"
        panel.prompt = "Öffnen"

        // Standard-Ordner: projekte/ neben der App, falls vorhanden
        let nebenApp = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("projekte")
        if FileManager.default.fileExists(atPath: nebenApp.path) {
            panel.directoryURL = nebenApp
        }

        if panel.runModal() == .OK, let url = panel.url {
            store.openProjectOrTimeline(at: url)
        }
    }
}
