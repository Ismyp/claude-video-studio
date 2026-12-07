import SwiftUI

/// Interaktive Timeline mit Kapitel-Marken, Segment-Farben, Locks, Prüfer- & Notiz-Markern und Scrubbing.
struct TimelineBarView: View {
    @Bindable var store: StudioStore
    @State private var isDragging = false

    var body: some View {
        VStack(spacing: 4) {
            if let kapitel = store.timeline?.kapitel, !kapitel.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(kapitel) { kap in
                            Button {
                                store.seek(to: kap.t0)
                            } label: {
                                Text("\(TimeFormatter.mmss(kap.t0))  \(kap.titel)")
                                    .font(.system(size: 11, weight: .medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.white.opacity(0.85))
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .frame(height: 24)
            }

            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let dur = max(0.1, store.duration)

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(red: 0.08, green: 0.09, blue: 0.11))

                    if let segs = store.timeline?.segmente {
                        ForEach(segs) { seg in
                            let x0 = CGFloat(seg.t0 / dur) * width
                            let w = max(2, CGFloat((seg.t1 - seg.t0) / dur) * width - 1)
                            Rectangle()
                                .fill(segmentColor(seg).opacity(seg.locked ? 0.35 : 0.78))
                                .frame(width: w, height: 32)
                                .overlay(alignment: .topTrailing) {
                                    if seg.locked && w > 12 {
                                        Image(systemName: "lock.fill")
                                            .font(.system(size: 8))
                                            .foregroundStyle(.green)
                                            .padding(2)
                                    }
                                }
                                .offset(x: x0)
                        }
                    }

                    if let events = store.timeline?.pruefung?.ereignisse {
                        ForEach(events) { ev in
                            let x = CGFloat(ev.t / dur) * width
                            Circle()
                                .fill(ev.schwere == "fail" ? Color.red : Color.yellow)
                                .frame(width: ev.schwere == "fail" ? 8 : 6, height: ev.schwere == "fail" ? 8 : 6)
                                .offset(x: max(0, min(width - 6, x - 3)), y: -22)
                        }
                    }

                    ForEach(store.notizen) { note in
                        let x = CGFloat(note.zeit / dur) * width
                        RoundedRectangle(cornerRadius: 2)
                            .fill(note.erledigt ? Color.gray : Color.orange)
                            .frame(width: 4, height: 12)
                            .offset(x: max(0, min(width - 4, x - 2)), y: 20)
                    }

                    let playX = CGFloat(min(1, max(0, store.currentTime / dur))) * width
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 2, height: 56)
                        .shadow(color: .black, radius: 2)
                        .offset(x: playX - 1)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isDragging {
                                isDragging = true
                                store.player.pause()
                                store.isPlaying = false
                            }
                            let frac = max(0, min(1, value.location.x / width))
                            store.seek(to: Double(frac) * dur)
                        }
                        .onEnded { _ in
                            isDragging = false
                        }
                )
            }
            .frame(height: 58)
            .padding(.horizontal, 12)

            HStack(spacing: 14) {
                legendDot(.cyan, "Kamera")
                legendDot(.purple, "Bild-in-Bild")
                legendDot(.green, "Bildschirm / B-Roll")
                legendDot(.red, "Fehler")
                legendDot(.yellow, "Hinweis")
                legendDot(.orange, "Notiz")
                Spacer()
                if let tl = store.timeline {
                    Text("\(tl.schnitt_stuecke.count) Schnitte · \(tl.woerter.count) Wörter")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
        }
        .padding(.top, 6)
        .background(Color(red: 0.10, green: 0.11, blue: 0.14))
    }

    private func segmentColor(_ seg: TimelineSegment) -> Color {
        switch seg.zustand {
        case "voll": return .cyan
        case "klein": return .purple
        case "fenster": return .blue
        default: return .green
        }
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}
