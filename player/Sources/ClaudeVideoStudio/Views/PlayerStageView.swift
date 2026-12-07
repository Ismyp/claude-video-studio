import AVFoundation
import AppKit
import SwiftUI

/// Direkter GPU-AVPlayerLayer ohne SwiftUI-VideoPlayer-Overhead (echte 30/60fps).
struct NativeAVPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerHostView {
        let v = PlayerLayerHostView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.backgroundColor = NSColor.black.cgColor
        return v
    }

    func updateNSView(_ nsView: PlayerLayerHostView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
    }

    final class PlayerLayerHostView: NSView {
        let playerLayer = AVPlayerLayer()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer = CALayer()
            layer?.backgroundColor = NSColor.black.cgColor
            let scale = NSScreen.main?.backingScaleFactor ?? 2.0
            layer?.contentsScale = scale
            playerLayer.contentsScale = scale
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
    }
}

struct PlayerStageView: View {
    @Bindable var store: StudioStore
    var onOpenProject: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // 16:9 Live Metal Stage
            ZStack {
                Color(red: 0.06, green: 0.07, blue: 0.09)

                if store.timeline != nil {
                    NativeAVPlayerView(player: store.player)
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.white.opacity(0.10), lineWidth: 1)
                        )
                        .padding(12)
                } else {
                    VStack(spacing: 16) {
                        Image(systemName: "film.stack")
                            .font(.system(size: 46))
                            .foregroundStyle(.cyan.opacity(0.85))
                        Text("Claude Video Studio")
                            .font(.title2.weight(.semibold))
                        Text("Öffne einen Projektordner oder eine studio/timeline.json – oder ziehe sie einfach hier ins Fenster.\nAlle Änderungen von Claude erscheinen sofort live ohne Neurendern.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 460)
                        Button {
                            onOpenProject()
                        } label: {
                            Label("Projekt oder timeline.json öffnen …", systemImage: "folder.badge.plus")
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                    .padding(32)
                }

                if store.isLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.large)
                        Text(store.statusMessage)
                            .font(.headline)
                            .foregroundStyle(.white)
                    }
                    .padding(24)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Aktuelles Wort, Satz & Zustand (Live-HUD)
            HStack(spacing: 12) {
                if let seg = store.currentSegment {
                    Label(labelForZustand(seg.zustand), systemImage: iconForZustand(seg.zustand))
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(colorForZustand(seg.zustand).opacity(0.22), in: Capsule())
                        .foregroundStyle(colorForZustand(seg.zustand))

                    if seg.locked {
                        Label("GESPERRT", systemImage: "lock.fill")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.2), in: Capsule())
                            .foregroundStyle(.green)
                    }

                    if let d = seg.datei {
                        Text(URL(fileURLWithPath: d).lastPathComponent)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }

                Divider().frame(height: 16)

                if let w = store.currentWord {
                    Text("„\(w.wort)“")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.yellow)
                }

                if let satz = store.currentSentence {
                    Text("#\(satz.nr) \(satz.text)")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer()

                if let badge = store.liveReloadBadge {
                    Label(badge, systemImage: "bolt.fill")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.25), in: Capsule())
                        .foregroundStyle(.green)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color(red: 0.10, green: 0.11, blue: 0.14))

            // Transport-Leiste
            HStack(spacing: 10) {
                Text("\(TimeFormatter.mmss(store.currentTime)) / \(TimeFormatter.mmss(store.duration))")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(width: 148, alignment: .leading)

                Button { store.stepSentence(-1) } label: {
                    Image(systemName: "backward.end.fill")
                }
                .help("Vorheriger Satz (⇧←)")

                Button { store.stepFrame(-1) } label: {
                    Image(systemName: "backward.frame.fill")
                }
                .help("1 Bild zurück (←)")

                Button { store.togglePlay() } label: {
                    Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 24)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.space, modifiers: [])
                .help("Abspielen / Pause (Leertaste)")

                Button { store.stepFrame(1) } label: {
                    Image(systemName: "forward.frame.fill")
                }
                .help("1 Bild vor (→)")

                Button { store.stepSentence(1) } label: {
                    Image(systemName: "forward.end.fill")
                }
                .help("Nächster Satz (⇧→)")

                Divider().frame(height: 18)

                ForEach([Float(1.0), 1.25, 1.5, 2.0], id: \.self) { r in
                    Button(String(format: "%.2gx", r)) {
                        store.setRate(r)
                    }
                    .buttonStyle(.bordered)
                    .tint(abs(store.playbackRate - r) < 0.05 ? .accentColor : .secondary)
                    .controlSize(.small)
                }

                Spacer()

                Button {
                    store.lockUpToCurrentTime()
                } label: {
                    Label("Bis hier ok", systemImage: "lock.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.timeline == nil)
                .help("Alle Segmente bis hier sperren")

                Button {
                    store.openNoteComposer()
                } label: {
                    Label("Notiz", systemImage: "note.text.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
                .disabled(store.timeline == nil)
                .keyboardShortcut("n", modifiers: [])
                .help("Korrektur-Notiz an exakt dieser Stelle für Claude speichern (N)")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(red: 0.13, green: 0.14, blue: 0.17))
        }
    }

    private func labelForZustand(_ z: String) -> String {
        switch z {
        case "voll": return "VOLLBILD"
        case "klein": return "BILD-IN-BILD"
        case "fenster": return "FENSTER"
        case "voll_karte": return "KARTE"
        default: return "BILDSCHIRM"
        }
    }

    private func iconForZustand(_ z: String) -> String {
        switch z {
        case "voll": return "person.crop.rectangle.fill"
        case "klein": return "pip.fill"
        case "fenster": return "macwindow"
        default: return "rectangle.fill"
        }
    }

    private func colorForZustand(_ z: String) -> Color {
        switch z {
        case "voll": return .cyan
        case "klein": return .purple
        case "fenster": return .blue
        default: return .green
        }
    }
}
