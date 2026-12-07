import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class StudioStore {
    var timeline: StudioTimeline?
    var timelineURL: URL?
    var projectURL: URL?
    var words: [WortEintrag] = []
    var notizen: [StudioNotiz] = []

    var player: AVPlayer = AVPlayer()
    var isPlaying: Bool = false
    var playbackRate: Float = 1.0
    var currentTime: Double = 0.0
    var duration: Double = 1.0

    var isLoading: Bool = false
    var statusMessage: String = "Projektordner oder timeline.json öffnen"
    var lastBuildMs: Double = 0.0
    var errorMessage: String?

    var isExporting: Bool = false
    var exportProgress: Double = 0.0
    var exportStatus: String = ""
    var lastExportURL: URL?

    var diffReviewOnlyUnlocked: Bool = false
    var showNoteSheet: Bool = false
    var draftNoteText: String = ""
    var liveReloadBadge: String? = nil

    private var timeObserver: Any?
    private var watchTimer: Timer?
    private var lastTimelineModDate: Date?

    init() {
        setupTimeObserver()
    }

    private func setupTimeObserver() {
        let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                let t = CMTimeGetSeconds(time)
                if t.isFinite && t >= 0 {
                    self.currentTime = t
                }
                let playingNow = self.player.rate > 0.01
                if self.isPlaying != playingNow {
                    self.isPlaying = playingNow
                }
            }
        }
    }

    // MARK: - Projekt oder timeline.json öffnen & live beobachten

    /// Akzeptiert sowohl einen Projektordner (`projekte/mein-video/`) als auch direkt eine `timeline.json`.
    func openProjectOrTimeline(at url: URL) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            errorMessage = "Pfad existiert nicht: \(url.path)"
            return
        }

        let resolvedProject: URL
        let resolvedTimeline: URL

        if isDir.boolValue {
            let studioTL = url.appendingPathComponent("studio/timeline.json")
            let directTL = url.appendingPathComponent("timeline.json")
            if fm.fileExists(atPath: studioTL.path) {
                resolvedProject = url
                resolvedTimeline = studioTL
            } else if fm.fileExists(atPath: directTL.path) {
                resolvedProject = url.lastPathComponent == "studio" ? url.deletingLastPathComponent() : url
                resolvedTimeline = directTL
            } else {
                errorMessage = "Keine studio/timeline.json in „\(url.lastPathComponent)“ gefunden. Lass Claude zuerst das Video vorbereiten."
                return
            }
        } else {
            resolvedTimeline = url
            let parent = url.deletingLastPathComponent()
            resolvedProject = parent.lastPathComponent == "studio" ? parent.deletingLastPathComponent() : parent
        }

        UserDefaults.standard.set(resolvedTimeline.path, forKey: "claudevideostudio_last_timeline")
        self.projectURL = resolvedProject
        self.timelineURL = resolvedTimeline

        Task {
            await loadTimeline(at: resolvedTimeline, preservePosition: false)
            startFileWatcher()
        }
    }

    func reloadTimeline() {
        guard let url = timelineURL else { return }
        Task {
            await loadTimeline(at: url, preservePosition: true)
        }
    }

    func loadTimeline(at url: URL, preservePosition: Bool) async {
        let keepTime = preservePosition ? currentTime : 0.0
        let wasPlaying = preservePosition ? isPlaying : false
        isLoading = true
        errorMessage = nil

        do {
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode(StudioTimeline.self, from: data)
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            self.lastTimelineModDate = attrs?[.modificationDate] as? Date

            let parent = url.deletingLastPathComponent()
            let basis = parent.lastPathComponent == "studio" ? parent.deletingLastPathComponent() : parent

            statusMessage = "Lade Live-Timeline …"
            let built = try await TimelineBuilder.build(from: decoded, projektBasis: basis, vorschau: true)

            self.timeline = decoded
            self.timelineURL = url
            self.projectURL = basis
            self.words = decoded.geparsteWoerter()
            self.duration = built.durationSeconds
            self.lastBuildMs = built.buildDurationMs
            loadNotizen()

            let item = AVPlayerItem(asset: built.composition)
            item.videoComposition = built.videoComposition
            item.audioMix = built.audioMix
            item.audioTimePitchAlgorithm = .timeDomain

            player.pause()
            player.replaceCurrentItem(with: item)

            let target = min(keepTime, max(0, built.durationSeconds - 0.05))
            await player.seek(to: TimelineBuilder.cmTime(target), toleranceBefore: .zero, toleranceAfter: .zero)
            self.currentTime = target
            if wasPlaying {
                player.rate = playbackRate
                isPlaying = true
            }

            let msInfo = String(format: "%.0f ms", built.buildDurationMs)
            statusMessage = "Live bereit · \(decoded.schnitt_stuecke.count) Stücke · \(decoded.segmente.count) Segmente (\(msInfo))"
            isLoading = false
        } catch {
            isLoading = false
            errorMessage = "Fehler beim Laden der Timeline: \(error.localizedDescription)"
        }
    }

    private func startFileWatcher() {
        watchTimer?.invalidate()
        watchTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let url = self.timelineURL, !self.isLoading else { return }
                let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
                if let mod = attrs?[.modificationDate] as? Date,
                   let prev = self.lastTimelineModDate,
                   mod.timeIntervalSince(prev) > 0.15 {
                    self.liveReloadBadge = "Live aktualisiert"
                    self.statusMessage = "timeline.json geändert → Live-Reload …"
                    await self.loadTimeline(at: url, preservePosition: true)
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    self.liveReloadBadge = nil
                }
            }
        }
    }

    // MARK: - Transport & Navigation

    func togglePlay() {
        guard timeline != nil else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if currentTime >= duration - 0.05 {
                seek(to: 0)
            }
            player.rate = playbackRate
            isPlaying = true
        }
    }

    func setRate(_ rate: Float) {
        playbackRate = rate
        if isPlaying {
            player.rate = rate
        }
    }

    func seek(to seconds: Double) {
        let clamped = max(0, min(duration - 0.01, seconds))
        currentTime = clamped
        player.seek(to: TimelineBuilder.cmTime(clamped), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stepFrame(_ delta: Int) {
        player.pause()
        isPlaying = false
        let fps = Double(timeline?.fps ?? 30)
        seek(to: currentTime + Double(delta) / fps)
    }

    func stepSentence(_ delta: Int) {
        guard let saetze = timeline?.saetze, !saetze.isEmpty else { return }
        let idx = saetze.lastIndex(where: { $0.t0 <= currentTime + 0.05 }) ?? 0
        let targetIdx: Int
        if delta < 0 {
            targetIdx = (currentTime - saetze[idx].t0 < 0.4) ? max(0, idx - 1) : idx
        } else {
            targetIdx = min(saetze.count - 1, idx + 1)
        }
        seek(to: saetze[targetIdx].t0)
    }

    func jumpToNextUnlockedSegment() {
        guard let segs = timeline?.segmente else { return }
        if let next = segs.first(where: { !$0.locked && $0.t0 > currentTime + 0.2 }) {
            seek(to: max(0, next.t0 - 1.5))
        } else if let first = segs.first(where: { !$0.locked }) {
            seek(to: max(0, first.t0 - 1.5))
        }
    }

    // MARK: - Aktueller Kontext

    var currentSegment: TimelineSegment? {
        timeline?.segmente.first(where: { currentTime >= $0.t0 && currentTime < $0.t1 })
            ?? timeline?.segmente.last
    }

    var currentSentence: SatzEintrag? {
        timeline?.saetze.last(where: { $0.t0 <= currentTime + 0.04 })
    }

    var currentWord: WortEintrag? {
        words.last(where: { $0.t0 <= currentTime + 0.02 })
    }

    // MARK: - Locks

    func toggleLock(segmentID: String) {
        guard var tl = timeline, let idx = tl.segmente.firstIndex(where: { $0.id == segmentID }) else { return }
        tl.segmente[idx].locked.toggle()
        saveTimelineMetadata(tl)
    }

    func lockUpToCurrentTime() {
        guard var tl = timeline else { return }
        for i in tl.segmente.indices where tl.segmente[i].t1 <= currentTime + 0.1 {
            tl.segmente[i].locked = true
        }
        saveTimelineMetadata(tl)
    }

    func unlockAll() {
        guard var tl = timeline else { return }
        for i in tl.segmente.indices { tl.segmente[i].locked = false }
        saveTimelineMetadata(tl)
    }

    private func saveTimelineMetadata(_ updated: StudioTimeline) {
        self.timeline = updated
        guard let url = timelineURL else { return }
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            let data = try enc.encode(updated)
            try data.write(to: url, options: .atomic)
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            self.lastTimelineModDate = attrs?[.modificationDate] as? Date
        } catch {
            errorMessage = "Speichern fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    // MARK: - Millisekundengenaue Notizen für Claude

    private var notizenURL: URL? {
        projectURL?.appendingPathComponent("studio/studio_notizen.json")
    }

    func loadNotizen() {
        guard let url = notizenURL, let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([StudioNotiz].self, from: data) else {
            notizen = []
            return
        }
        notizen = list
    }

    func openNoteComposer() {
        guard timeline != nil else { return }
        player.pause()
        isPlaying = false
        draftNoteText = ""
        showNoteSheet = true
    }

    func addNote(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = notizenURL else { return }
        let seg = currentSegment
        let satz = currentSentence
        let wort = currentWord
        let iso = ISO8601DateFormatter().string(from: Date())
        let note = StudioNotiz(
            id: UUID().uuidString,
            zeit: (currentTime * 1000).rounded() / 1000,
            satz_nr: satz?.nr,
            satz_text: satz?.text ?? "",
            wort: wort?.wort ?? "",
            zustand: seg?.zustand ?? "voll",
            segment_id: seg?.id ?? "",
            datei: seg?.datei,
            text: trimmed,
            erledigt: false,
            erstellt: iso
        )
        notizen.insert(note, at: 0)
        persistNotizen(to: url)
        showNoteSheet = false
    }

    func toggleNoteDone(_ id: String) {
        guard let idx = notizen.firstIndex(where: { $0.id == id }), let url = notizenURL else { return }
        notizen[idx].erledigt.toggle()
        persistNotizen(to: url)
    }

    func deleteNote(_ id: String) {
        guard let url = notizenURL else { return }
        notizen.removeAll(where: { $0.id == id })
        persistNotizen(to: url)
    }

    private func persistNotizen(to url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            let data = try enc.encode(notizen)
            try data.write(to: url, options: .atomic)
        } catch {
            errorMessage = "Notizen konnten nicht gespeichert werden: \(error.localizedDescription)"
        }
    }

    // MARK: - 1:1 Hardware-Export (VideoToolbox)

    func startExport(alsoCopyToDownloads: Bool = true) {
        guard let tl = timeline, let proj = projectURL, !isExporting else { return }
        isExporting = true
        exportProgress = 0.0
        exportStatus = "Starte VideoToolbox 1:1 Export …"

        let fertigDir = proj.appendingPathComponent("fertig")
        try? FileManager.default.createDirectory(at: fertigDir, withIntermediateDirectories: true)
        let safeTitle = tl.titel.replacingOccurrences(of: "/", with: "-")
        var version = 1
        var outURL = fertigDir.appendingPathComponent("\(safeTitle)_v\(version).mp4")
        while FileManager.default.fileExists(atPath: outURL.path) {
            version += 1
            outURL = fertigDir.appendingPathComponent("\(safeTitle)_v\(version).mp4")
        }

        Task {
            do {
                let res = try await VideoExporter.export(
                    timeline: tl,
                    projektBasis: proj,
                    outputURL: outURL,
                    alsoCopyToDownloads: alsoCopyToDownloads
                ) { frac, msg in
                    Task { @MainActor in
                        self.exportProgress = frac
                        self.exportStatus = msg
                    }
                }
                self.isExporting = false
                self.lastExportURL = res.outputURL
                let dlText = res.downloadsCopyURL != nil ? " (+ ~/Downloads)" : ""
                self.exportStatus = String(format: "Fertig in %.1f s (%.1fx Echtzeit) → %@%@", res.elapsedSeconds, res.speedMultiplier, res.outputURL.lastPathComponent, dlText)
                self.statusMessage = self.exportStatus
            } catch {
                self.isExporting = false
                self.errorMessage = "Export fehlgeschlagen: \(error.localizedDescription)"
            }
        }
    }
}
