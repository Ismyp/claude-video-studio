import SwiftUI

struct InspectorSidebarView: View {
    @Bindable var store: StudioStore
    @State private var selectedTab: Int = 0
    @State private var searchText: String = ""

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $selectedTab) {
                Text("Transkript").tag(0)
                Text("Segmente").tag(1)
                Text("Notizen").tag(2)
                Text("Prüfer").tag(3)
            }
            .pickerStyle(.segmented)
            .padding(10)

            Divider()

            switch selectedTab {
            case 0: transkriptList
            case 1: segmenteList
            case 2: notizenList
            default: prueferList
            }
        }
        .frame(width: 356)
        .background(Color(red: 0.11, green: 0.12, blue: 0.15))
    }

    // MARK: - Tab 1: Transkript (Sätze & Wörter anklicken zum Springen)

    private var transkriptList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 12))
                TextField("Satz oder Wort suchen …", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.22))

            Divider()

            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            if let saetze = store.timeline?.saetze, !saetze.isEmpty {
                let filtered = q.isEmpty ? saetze : saetze.filter { $0.text.lowercased().contains(q) }
                if filtered.isEmpty {
                    ContentUnavailableView("Kein Treffer", systemImage: "text.magnifyingglass", description: Text("Für „\(searchText)“ wurde kein Satz gefunden."))
                } else {
                    ScrollViewReader { proxy in
                        List(filtered) { satz in
                            let isActive = store.currentTime >= satz.t0 - 0.02 && store.currentTime < satz.t1 + 0.02
                            Button {
                                store.seek(to: satz.t0)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(TimeFormatter.mmss(satz.t0))
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(isActive ? .yellow : .cyan)
                                        Text("#\(satz.nr)")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                        if !satz.kapitel.isEmpty {
                                            Text(satz.kapitel)
                                                .font(.system(size: 10))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Text(String(format: "%.1fs", max(0, satz.t1 - satz.t0)))
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(satz.text)
                                        .font(.system(size: 12.5, weight: isActive ? .semibold : .regular))
                                        .foregroundStyle(isActive ? .white : .white.opacity(0.84))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(.vertical, 4)
                                .padding(.horizontal, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(isActive ? Color.cyan.opacity(0.16) : Color.clear)
                                )
                            }
                            .buttonStyle(.plain)
                            .id(satz.id)
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .onChange(of: store.currentSentence?.id) { _, newID in
                            if let id = newID, searchText.isEmpty, store.isPlaying {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    proxy.scrollTo(id, anchor: .center)
                                }
                            }
                        }
                    }
                }
            } else if !store.words.isEmpty {
                let filteredWords = q.isEmpty ? store.words : store.words.filter { $0.wort.lowercased().contains(q) }
                List(filteredWords) { w in
                    let isActive = store.currentTime >= w.t0 - 0.02 && store.currentTime <= w.t1 + 0.02
                    Button {
                        store.seek(to: w.t0)
                    } label: {
                        HStack {
                            Text(TimeFormatter.mmss(w.t0))
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(isActive ? .yellow : .cyan)
                            Text(w.wort)
                                .font(.system(size: 12.5, weight: isActive ? .bold : .regular))
                                .foregroundStyle(.white)
                            Spacer()
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            } else {
                ContentUnavailableView(
                    "Noch kein Transkript",
                    systemImage: "text.alignleft",
                    description: Text("Öffne ein Projekt, um Sätze direkt anzuklicken.")
                )
            }
        }
    }

    // MARK: - Tab 2: Segmente & Locks

    private var segmenteList: some View {
        VStack(spacing: 0) {
            HStack {
                Toggle("Nur offene", isOn: $store.diffReviewOnlyUnlocked)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                Spacer()
                Button("Alle öffnen") { store.unlockAll() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            if let segs = store.timeline?.segmente, !segs.isEmpty {
                let filtered = store.diffReviewOnlyUnlocked ? segs.filter { !$0.locked } : segs
                List(filtered) { seg in
                    HStack(spacing: 8) {
                        Button {
                            store.toggleLock(segmentID: seg.id)
                        } label: {
                            Image(systemName: seg.locked ? "lock.fill" : "lock.open")
                                .foregroundStyle(seg.locked ? .green : .secondary)
                        }
                        .buttonStyle(.plain)

                        Button {
                            store.seek(to: seg.t0)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(TimeFormatter.mmss(seg.t0))
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    Text(seg.zustand.uppercased())
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundStyle(.cyan)
                                    if let z = seg.kamera_zoom, abs(z - 1.0) > 0.01 {
                                        Text(String(format: "%.2fx", z))
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundStyle(.yellow)
                                    }
                                    Spacer()
                                    Text(String(format: "%.1fs", seg.dauer))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Text(seg.datei.map { URL(fileURLWithPath: $0).lastPathComponent } ?? (seg.hinweis.isEmpty ? "Kamera (Vollbild)" : seg.hinweis))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white.opacity(0.8))
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            } else {
                ContentUnavailableView("Keine Segmente", systemImage: "rectangle.split.3x1")
            }
        }
    }

    // MARK: - Tab 3: Notizen

    private var notizenList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("studio_notizen.json")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    store.openNoteComposer()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.timeline == nil)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            if store.notizen.isEmpty {
                ContentUnavailableView(
                    "Keine Notizen",
                    systemImage: "note.text",
                    description: Text("Drücke Taste N, um eine Stelle für Claude genau zu markieren.")
                )
            } else {
                List {
                    ForEach(store.notizen) { (note: StudioNotiz) in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Button {
                                    store.seek(to: max(0, note.zeit - 0.8))
                                } label: {
                                    Text(TimeFormatter.mmss(note.zeit))
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundStyle(.orange)
                                }
                                .buttonStyle(.plain)

                                if let nr = note.satz_nr {
                                    Text("Satz \(nr)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    store.toggleNoteDone(note.id)
                                } label: {
                                    Image(systemName: note.erledigt ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(note.erledigt ? .green : .secondary)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    store.deleteNote(note.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            Text(note.text)
                                .font(.system(size: 12))
                                .strikethrough(note.erledigt)
                                .foregroundStyle(note.erledigt ? Color.secondary : Color.white)
                            if !note.wort.isEmpty {
                                Text("Wort: „\(note.wort)“ · \(note.zustand)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }

    // MARK: - Tab 4: Millisekunden-Prüfer

    private var prueferList: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let pr = store.timeline?.pruefung {
                HStack {
                    Label(
                        pr.ok ? "PASS · 0 Fehler" : "\(pr.fehler_anzahl) Fehler",
                        systemImage: pr.ok ? "checkmark.seal.fill" : "xmark.octagon.fill"
                    )
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(pr.ok ? .green : .red)

                    Spacer()
                    Text("\(pr.warnungen_anzahl) Hinweise")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.yellow)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.2))

                if pr.ereignisse.isEmpty {
                    ContentUnavailableView(
                        "Alles sauber!",
                        systemImage: "checkmark.circle",
                        description: Text("Keine Fehler oder auffällige Pausen gefunden.")
                    )
                } else {
                    List(pr.ereignisse) { ev in
                        Button {
                            store.seek(to: max(0, ev.t - 0.8))
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(ev.schwere == "fail" ? "FEHLER" : "HINWEIS")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background((ev.schwere == "fail" ? Color.red : Color.yellow).opacity(0.22), in: RoundedRectangle(cornerRadius: 3))
                                        .foregroundStyle(ev.schwere == "fail" ? .red : .yellow)
                                    Text(TimeFormatter.mmss(ev.t))
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    Spacer()
                                    Text(ev.typ)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Text(ev.text)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.88))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            } else {
                ContentUnavailableView(
                    "Noch kein Prüfbericht",
                    systemImage: "waveform.badge.magnifyingglass",
                    description: Text("Lass Claude den Prüfer ausführen, um Pausen & Schnitte automatisch zu checken.")
                )
            }
        }
    }
}
