import AppKit
import Foundation
import SwiftUI

/// Entry-Point: unterstützt sowohl die native macOS-App als auch direkten CLI-Export:
///   ClaudeVideoStudio --projekt <pfad_oder_timeline.json>
///   ClaudeVideoStudio --export <timeline.json> --out <ziel.mp4> [--von 0 --bis 30]
@main
enum ClaudeVideoStudioEntry {
    static func main() {
        let args = CommandLine.arguments
        if let expIdx = args.firstIndex(of: "--export"), expIdx + 1 < args.count {
            let tlPath = args[expIdx + 1]
            let outPath = args.firstIndex(of: "--out").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
                ?? tlPath.replacingOccurrences(of: ".json", with: "_export.mp4")
            let von = args.firstIndex(of: "--von").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil }
            let bis = args.firstIndex(of: "--bis").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil }
            let range: (Double, Double)? = (von != nil || bis != nil) ? (von ?? 0.0, bis ?? 1e9) : nil

            Task.detached {
                var exitCode: Int32 = 0
                do {
                    let tlURL = URL(fileURLWithPath: tlPath)
                    let data = try Data(contentsOf: tlURL)
                    let tl = try JSONDecoder().decode(StudioTimeline.self, from: data)
                    let parent = tlURL.deletingLastPathComponent()
                    let basis = parent.lastPathComponent == "studio" ? parent.deletingLastPathComponent() : parent
                    let res = try await VideoExporter.export(
                        timeline: tl,
                        projektBasis: basis,
                        range: range,
                        outputURL: URL(fileURLWithPath: outPath),
                        alsoCopyToDownloads: false
                    ) { frac, msg in
                        print(String(format: "[export] %3.0f%%  %@", frac * 100, msg))
                        fflush(stdout)
                    }
                    print(String(format: "✓ EXPORT OK → %@ | Video %.2f s in %.2f s (%.2fx Echtzeit)",
                                 res.outputURL.path, res.videoDurationSeconds, res.elapsedSeconds, res.speedMultiplier))
                    fflush(stdout)
                } catch {
                    fputs("✗ EXPORT FEHLER: \(error)\n", stderr)
                    fflush(stderr)
                    exitCode = 1
                }
                exit(exitCode)
            }
            RunLoop.main.run()
        }

        ClaudeVideoStudioApp.main()
    }
}

struct ClaudeVideoStudioApp: App {
    @State private var store = StudioStore()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("Claude Video Studio – Live Preview") {
            ContentView(store: store)
                .frame(minWidth: 1120, minHeight: 680)
                .onAppear {
                    let args = CommandLine.arguments
                    if let idx = args.firstIndex(of: "--projekt"), idx + 1 < args.count {
                        store.openProjectOrTimeline(at: URL(fileURLWithPath: args[idx + 1]))
                    } else if let saved = UserDefaults.standard.string(forKey: "claudevideostudio_last_timeline"),
                              FileManager.default.fileExists(atPath: saved) {
                        store.openProjectOrTimeline(at: URL(fileURLWithPath: saved))
                    } else if let auto = Self.findLatestLocalProject() {
                        store.openProjectOrTimeline(at: auto)
                    }
                }
                .onOpenURL { url in
                    store.openProjectOrTimeline(at: url)
                }
        }
        .commands {
            CommandGroup(after: .toolbar) {
                Button("1 Bild zurück") { store.stepFrame(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: [])

                Button("1 Bild vor") { store.stepFrame(1) }
                    .keyboardShortcut(.rightArrow, modifiers: [])

                Button("Vorheriger Satz") { store.stepSentence(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: [.shift])

                Button("Nächster Satz") { store.stepSentence(1) }
                    .keyboardShortcut(.rightArrow, modifiers: [.shift])
            }
        }
    }

    /// Sucht relativ neben der App im Ordner `projekte/` nach der zuletzt aktualisierten `studio/timeline.json`.
    static func findLatestLocalProject() -> URL? {
        let fm = FileManager.default
        let projRoot = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("projekte")
        guard let entries = try? fm.contentsOfDirectory(at: projRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return nil
        }
        var best: URL? = nil
        var bestDate: Date = .distantPast
        for dir in entries {
            let tl = dir.appendingPathComponent("studio/timeline.json")
            guard fm.fileExists(atPath: tl.path),
                  let attrs = try? fm.attributesOfItem(atPath: tl.path),
                  let mdate = attrs[.modificationDate] as? Date,
                  mdate > bestDate else { continue }
            bestDate = mdate
            best = tl
        }
        return best
    }
}
