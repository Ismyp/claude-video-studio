import AVFoundation
import CoreMedia
import Foundation

struct BuiltComposition: @unchecked Sendable {
    let composition: AVMutableComposition
    let videoComposition: AVMutableVideoComposition
    let durationSeconds: Double
    let buildDurationMs: Double
    let audioMix: AVMutableAudioMix?
}

/// Baut aus einer StudioTimeline eine sample- und framegenaue AVMutableComposition + AVMutableVideoComposition.
/// - Track 1: Kamera-Schnittstücke aus der Rohaufnahme (Hardware-VideoToolbox-Decoding)
/// - Track 2 & 3: A/B Ping-Pong für Bildschirmaufnahmen, B-Roll & Clips (ohne Black-Frames an Schnitten)
/// - Audio-Tracks: Live aus stimme_datei (Stück für Stück mit 6-ms-Rampen) oder Fallback auf audio_datei / Kamera-Ton
final class TimelineBuilder {
    static let timescale: CMTimeScale = 600 // exakt teilbar durch 30 fps (20 Ticks/Frame) und 60 fps

    static func cmTime(_ seconds: Double) -> CMTime {
        CMTime(seconds: max(0, seconds), preferredTimescale: timescale)
    }

    static func build(
        from timeline: StudioTimeline,
        projektBasis: URL? = nil,
        range: (Double, Double)? = nil,
        vorschau: Bool = false
    ) async throws -> BuiltComposition {
        let tStart = CFAbsoluteTimeGetCurrent()
        let comp = AVMutableComposition()
        let fps = max(1, timeline.fps)
        let renderSize = CGSize(width: timeline.breite, height: timeline.hoehe)

        let totalStart = range?.0 ?? 0.0
        let totalEnd = min(timeline.dauer, range?.1 ?? timeline.dauer)
        let totalDur = max(0.034, totalEnd - totalStart)
        let isExport = !vorschau

        // 1. Kamera-Track (Track 1)
        let camURL: URL = {
            if vorschau, let v = timeline.kamera_vorschau {
                let u = timeline.url(fuerRelativ: v, projektBasis: projektBasis)
                if FileManager.default.fileExists(atPath: u.path) { return u }
            }
            return timeline.url(fuerRelativ: timeline.kamera_datei, projektBasis: projektBasis)
        }()
        let camAsset = AVURLAsset(url: camURL)
        guard let camSrcTrack = try await camAsset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "ClaudeVideoStudio", code: 10, userInfo: [NSLocalizedDescriptionKey: "Keine Videospur in \(camURL.lastPathComponent)"])
        }
        let camAssetDur = CMTimeGetSeconds(try await camAsset.load(.duration))

        guard let camTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: 1) else {
            throw NSError(domain: "ClaudeVideoStudio", code: 11, userInfo: [NSLocalizedDescriptionKey: "Kamera-Track konnte nicht angelegt werden"])
        }

        let lippenOffset = timeline.lippensync_offset_s
        var camCursor = CMTime.zero
        for st in timeline.schnitt_stuecke {
            let a = max(st.dst_a, totalStart)
            let b = min(st.dst_b, totalEnd)
            guard b > a + 0.005 else { continue }
            let rawAt = cmTime(a - totalStart)
            let dstEnd = cmTime(b - totalStart)
            let dstAt = abs(CMTimeGetSeconds(CMTimeSubtract(rawAt, camCursor))) < 0.025 ? camCursor : rawAt
            let wantDstCM = CMTimeSubtract(dstEnd, dstAt)
            guard CMTimeCompare(wantDstCM, CMTime(value: 1, timescale: timescale)) > 0 else { continue }
            let deltaInSt = (a - st.dst_a) * timeline.tempo
            let durDst = CMTimeGetSeconds(wantDstCM)
            let srcStart = max(0.0, min(camAssetDur - 0.05, st.src_a + deltaInSt + lippenOffset))
            let maxAvail = max(0.01, camAssetDur - srcStart)
            let srcDurCM: CMTime = (abs(timeline.tempo - 1.0) <= 0.001 && maxAvail >= durDst)
                ? wantDstCM
                : cmTime(min(maxAvail, durDst * timeline.tempo))
            guard CMTimeGetSeconds(srcDurCM) > 0.005 else { continue }

            let srcRange = CMTimeRange(start: cmTime(srcStart), duration: srcDurCM)
            try? camTrack.insertTimeRange(srcRange, of: camSrcTrack, at: dstAt)
            if CMTimeCompare(srcDurCM, wantDstCM) != 0 {
                camTrack.scaleTimeRange(CMTimeRange(start: dstAt, duration: srcDurCM), toDuration: wantDstCM)
            }
            camCursor = dstEnd
        }

        // 2. Ton (Live aus stimme_datei mit 6-ms-Rampen, Fallback auf audio_datei oder Original-Kamera-Ton)
        var audioMix: AVMutableAudioMix? = nil
        let stimmeURL: URL? = timeline.stimme_datei
            .map { timeline.url(fuerRelativ: $0, projektBasis: projektBasis) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }

        let audioURL: URL? = timeline.audio_datei
            .map { timeline.url(fuerRelativ: $0, projektBasis: projektBasis) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }

        let liveAudioSourceURL: URL? = stimmeURL ?? (audioURL == nil ? timeline.url(fuerRelativ: timeline.kamera_datei, projektBasis: projektBasis) : nil)

        if let liveURL = liveAudioSourceURL, FileManager.default.fileExists(atPath: liveURL.path) {
            var params: [AVMutableAudioMixInputParameters] = []
            let rampe = 0.006

            func fuegeSpurHinzu(_ url: URL, _ ids: (CMPersistentTrackID, CMPersistentTrackID), _ quelle: (SchnittStueck) -> Double?) async throws {
                let asset = AVURLAsset(url: url)
                guard let src = try await asset.loadTracks(withMediaType: .audio).first else { return }
                let assetDur = CMTimeGetSeconds(try await asset.load(.duration))
                guard let ta = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: ids.0),
                      let tb = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: ids.1) else { return }
                let pa = AVMutableAudioMixInputParameters(track: ta)
                let pb = AVMutableAudioMixInputParameters(track: tb)
                pa.setVolume(0, at: .zero)
                pb.setVolume(0, at: .zero)
                for (n, st) in timeline.schnitt_stuecke.enumerated() {
                    guard let q0 = quelle(st) else { continue }
                    let a = max(st.dst_a, totalStart), b = min(st.dst_b, totalEnd)
                    guard b > a + 0.005 else { continue }
                    let qs = q0 + (a - st.dst_a) * timeline.tempo
                    let qd = min(assetDur - qs, (b - a) * timeline.tempo)
                    guard qs >= 0, qd > 0.005 else { continue }
                    let (tr, pr) = n % 2 == 0 ? (ta, pa) : (tb, pb)
                    let at = cmTime(a - totalStart)
                    let dstLen = b - a
                    let srcRange = CMTimeRange(start: cmTime(qs), duration: cmTime(qd))
                    try? tr.insertTimeRange(srcRange, of: src, at: at)
                    if abs(timeline.tempo - 1.0) > 0.001 {
                        tr.scaleTimeRange(CMTimeRange(start: at, duration: cmTime(qd)), toDuration: cmTime(dstLen))
                    }
                    let r = min(rampe, dstLen / 3)
                    let anfang = a <= st.dst_a + 0.0005, ende = b >= st.dst_b - 0.0005
                    if anfang {
                        pr.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1, timeRange: CMTimeRange(start: at, duration: cmTime(r)))
                    } else {
                        pr.setVolume(1, at: at)
                    }
                    if ende {
                        pr.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: CMTimeRange(start: cmTime(a - totalStart + dstLen - r), duration: cmTime(r)))
                    } else {
                        pr.setVolume(0, at: cmTime(a - totalStart + dstLen))
                    }
                }
                params += [pa, pb]
            }

            try await fuegeSpurHinzu(liveURL, (10, 11)) { $0.ton_a ?? $0.src_a }
            if let bettRel = timeline.bett_datei {
                let bettURL = timeline.url(fuerRelativ: bettRel, projektBasis: projektBasis)
                if FileManager.default.fileExists(atPath: bettURL.path) {
                    try await fuegeSpurHinzu(bettURL, (12, 13)) { $0.bett_a }
                }
            }
            let mix = AVMutableAudioMix()
            mix.inputParameters = params
            audioMix = mix
        } else if let aURL = audioURL {
            let audioAsset = AVURLAsset(url: aURL)
            if let audioSrc = try await audioAsset.loadTracks(withMediaType: .audio).first,
               let audioTrack = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: 10) {
                let audioDur = CMTimeGetSeconds(try await audioAsset.load(.duration))
                let aStart = min(totalStart, max(0, audioDur - 0.05))
                let aDur = min(totalDur, max(0, audioDur - aStart))
                if aDur > 0.01 {
                    try? audioTrack.insertTimeRange(
                        CMTimeRange(start: cmTime(aStart), duration: cmTime(aDur)),
                        of: audioSrc,
                        at: .zero
                    )
                }
            }
        }

        // 3. Inhalts-Tracks (A/B Ping-Pong: Track 2 & Track 3)
        guard let contentTrackA = comp.addMutableTrack(withMediaType: .video, preferredTrackID: 2),
              let contentTrackB = comp.addMutableTrack(withMediaType: .video, preferredTrackID: 3) else {
            throw NSError(domain: "ClaudeVideoStudio", code: 12, userInfo: [NSLocalizedDescriptionKey: "Inhalts-Tracks konnten nicht angelegt werden"])
        }

        var assetCache: [String: (AVURLAsset, AVAssetTrack, Double)] = [:]
        let bgURL = timeline.buehne.hg_bild.map { timeline.url(fuerRelativ: $0, projektBasis: projektBasis) }

        var instructions: [StageInstruction] = []
        let activeSegs = timeline.segmente.filter { $0.t1 > totalStart + 0.005 && $0.t0 < totalEnd - 0.005 }
        var contentTrackToggle = 0

        for (segIdx, seg) in activeSegs.enumerated() {
            let segA = max(seg.t0, totalStart)
            let segB = min(seg.t1, totalEnd)
            let segDur = segB - segA
            guard segDur > 0.005 else { continue }

            let dstStart = segA - totalStart
            let dstRange = CMTimeRange(start: cmTime(dstStart), duration: cmTime(segDur))

            var trackIDForSeg: CMPersistentTrackID? = nil
            var staticImgURL: URL? = nil

            if let rel = seg.datei, seg.zustand != "voll" {
                let fileURL = timeline.url(fuerRelativ: rel, projektBasis: projektBasis)
                let ext = fileURL.pathExtension.lowercased()
                if ["png", "jpg", "jpeg", "webp", "heic"].contains(ext) {
                    if FileManager.default.fileExists(atPath: fileURL.path) {
                        staticImgURL = fileURL
                    }
                } else if FileManager.default.fileExists(atPath: fileURL.path) {
                    let targetTrack = (contentTrackToggle % 2 == 0) ? contentTrackA : contentTrackB
                    contentTrackToggle += 1
                    let loaded: (AVURLAsset, AVAssetTrack, Double)?
                    if let cached = assetCache[rel] {
                        loaded = cached
                    } else {
                        let asset = AVURLAsset(url: fileURL)
                        if let vTrack = try? await asset.loadTracks(withMediaType: .video).first {
                            let d = CMTimeGetSeconds((try? await asset.load(.duration)) ?? .zero)
                            let entry = (asset, vTrack, d)
                            assetCache[rel] = entry
                            loaded = entry
                        } else {
                            loaded = nil
                        }
                    }

                    if let (_, vTrack, clipDur) = loaded, clipDur > 0.05 {
                        trackIDForSeg = targetTrack.trackID
                        let relOffset = segA - seg.t0
                        insertContentSegment(
                            seg: seg,
                            srcTrack: vTrack,
                            clipDuration: clipDur,
                            targetTrack: targetTrack,
                            dstStart: dstStart,
                            relOffset: relOffset,
                            segDur: segDur,
                            totalDur: totalDur
                        )
                    }
                }
            }

            let glideSec = timeline.buehne.gleiten_s
            let prevZustand = segIdx > 0 ? activeSegs[segIdx - 1].zustand : nil
            let glideDir: GlideDirection = {
                guard glideSec >= 0.08, segDur > glideSec * 1.4 else { return .none }
                if prevZustand == "voll" && seg.zustand == "klein" { return .vollToKlein }
                if prevZustand == "klein" && seg.zustand == "voll" { return .kleinToVoll }
                return .none
            }()

            let segUebergang: String? = (segA - seg.t0) < 0.02 ? seg.uebergang : nil
            let segUebergangDauer: Double = seg.uebergang_s ?? 0.38

            if glideDir != .none {
                let gDur = cmTime(glideSec)
                let gRange = CMTimeRange(start: dstRange.start, duration: gDur)
                let restRange = CMTimeRange(start: CMTimeAdd(dstRange.start, gDur), duration: CMTimeSubtract(dstRange.duration, gDur))
                instructions.append(StageInstruction(
                    timeRange: gRange,
                    cameraTrackID: camTrack.trackID,
                    contentTrackID: trackIDForSeg,
                    staticImageURL: staticImgURL,
                    zustand: seg.zustand,
                    glide: glideDir,
                    cameraBox: timeline.kamera_box,
                    buehne: timeline.buehne,
                    backgroundURL: bgURL,
                    renderSize: renderSize,
                    zoom: seg.kamera_zoom ?? 1.0,
                    isExport: isExport,
                    uebergang: segUebergang,
                    uebergangDauer: segUebergangDauer,
                    kameraPosition: seg.kamera_position
                ))
                if CMTimeGetSeconds(restRange.duration) > 0.005 {
                    instructions.append(StageInstruction(
                        timeRange: restRange,
                        cameraTrackID: camTrack.trackID,
                        contentTrackID: trackIDForSeg,
                        staticImageURL: staticImgURL,
                        zustand: seg.zustand,
                        glide: .none,
                        cameraBox: timeline.kamera_box,
                        buehne: timeline.buehne,
                        backgroundURL: bgURL,
                        renderSize: renderSize,
                        zoom: seg.kamera_zoom ?? 1.0,
                        isExport: isExport,
                        uebergang: nil,
                        uebergangDauer: segUebergangDauer,
                        kameraPosition: seg.kamera_position
                    ))
                }
            } else {
                instructions.append(StageInstruction(
                    timeRange: dstRange,
                    cameraTrackID: camTrack.trackID,
                    contentTrackID: trackIDForSeg,
                    staticImageURL: staticImgURL,
                    zustand: seg.zustand,
                    glide: .none,
                    cameraBox: timeline.kamera_box,
                    buehne: timeline.buehne,
                    backgroundURL: bgURL,
                    renderSize: renderSize,
                    zoom: seg.kamera_zoom ?? 1.0,
                    isExport: isExport,
                    uebergang: segUebergang,
                    uebergangDauer: segUebergangDauer,
                    kameraPosition: seg.kamera_position
                ))
            }
        }

        for tr in [contentTrackA, contentTrackB] where tr.segments.isEmpty {
            comp.removeTrack(tr)
        }

        let finalDur = CMTimeMaximum(cmTime(totalDur), comp.duration)
        let normalized = normalizeInstructions(
            instructions,
            totalDuration: finalDur,
            camTrackID: camTrack.trackID,
            timeline: timeline,
            bgURL: bgURL,
            renderSize: renderSize,
            isExport: isExport
        )

        let vComp = AVMutableVideoComposition()
        vComp.customVideoCompositorClass = StageCompositor.self
        vComp.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        vComp.renderSize = renderSize
        vComp.instructions = normalized

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - tStart) * 1000.0
        return BuiltComposition(
            composition: comp,
            videoComposition: vComp,
            durationSeconds: totalDur,
            buildDurationMs: elapsedMs,
            audioMix: audioMix
        )
    }

    private static func insertContentSegment(
        seg: TimelineSegment,
        srcTrack: AVAssetTrack,
        clipDuration: Double,
        targetTrack: AVMutableCompositionTrack,
        dstStart: Double,
        relOffset: Double,
        segDur: Double,
        totalDur: Double
    ) {
        let trackDur = CMTimeGetSeconds(srcTrack.timeRange.duration)
        let effectiveDur = trackDur > 0.05 ? min(clipDuration, trackDur) : clipDuration
        let maxSrc = max(0.05, effectiveDur - 0.04)

        // Fall 1: Clip/Animation mit Stützpunkten (zeit_punkte)
        if seg.art == "animation", seg.zeit_punkte.count >= 2 {
            var pts: [(Double, Double)] = []
            for p in seg.zeit_punkte where p.count >= 2 {
                let d = p[0], c = min(maxSrc, max(0, p[1]))
                if let last = pts.last {
                    if d - last.0 >= 0.25 && c >= last.1 {
                        pts.append((d, c))
                    }
                } else {
                    pts.append((d, c))
                }
            }
            if let lastRaw = seg.zeit_punkte.last, lastRaw.count >= 2 {
                let d = lastRaw[0], c = min(maxSrc, max(0, lastRaw[1]))
                if let last = pts.last, d > last.0 + 0.05 {
                    pts.append((d, max(last.1, c)))
                }
            }

            if pts.count >= 2 {
                let segStartCM = cmTime(dstStart)
                let segEndCM = cmTime(dstStart + segDur)
                let segEndWithPadCM = CMTimeMinimum(cmTime(totalDur), cmTime(dstStart + segDur + 0.034))
                let oneFrameCM = cmTime(0.034)
                var curCM = segStartCM

                if pts[0].0 > relOffset + 0.005 {
                    let firstTargetCM = CMTimeMinimum(segEndCM, cmTime(dstStart + (pts[0].0 - relOffset)))
                    let leadDurCM = CMTimeSubtract(firstTargetCM, curCM)
                    if CMTimeCompare(leadDurCM, CMTime(value: 1, timescale: timescale)) > 0 {
                        let firstSrc = min(maxSrc - 0.034, max(0.0, pts[0].1))
                        try? targetTrack.insertTimeRange(CMTimeRange(start: cmTime(firstSrc), duration: oneFrameCM), of: srcTrack, at: curCM)
                        if CMTimeCompare(oneFrameCM, leadDurCM) != 0 {
                            targetTrack.scaleTimeRange(CMTimeRange(start: curCM, duration: oneFrameCM), toDuration: leadDurCM)
                        }
                        curCM = firstTargetCM
                    }
                }

                for i in 0..<(pts.count - 1) {
                    let aDst = pts[i].0, bDst = pts[i + 1].0
                    let aSrc = pts[i].1, bSrc = pts[i + 1].1
                    let ca = max(aDst, relOffset)
                    let cb = min(bDst, relOffset + segDur)
                    guard cb > ca + 0.005 else { continue }
                    let targetEndCM = CMTimeMinimum(segEndCM, cmTime(dstStart + (cb - relOffset)))
                    let wantDurCM = CMTimeSubtract(targetEndCM, curCM)
                    guard CMTimeCompare(wantDurCM, CMTime(value: 1, timescale: timescale)) > 0 else { continue }

                    let fracA = (ca - aDst) / max(0.001, bDst - aDst)
                    let fracB = (cb - aDst) / max(0.001, bDst - aDst)
                    let sa = min(maxSrc - 0.034, max(0.0, aSrc + (bSrc - aSrc) * fracA))
                    let sb = min(maxSrc, max(sa, aSrc + (bSrc - aSrc) * fracB))
                    let rawSrc = max(0.034, sb - sa)
                    let srcDurCM = cmTime(min(rawSrc, max(0.034, effectiveDur - sa - 0.002)))
                    guard CMTimeCompare(srcDurCM, CMTime(value: 1, timescale: timescale)) > 0 else { continue }

                    let sRange = CMTimeRange(start: cmTime(sa), duration: srcDurCM)
                    try? targetTrack.insertTimeRange(sRange, of: srcTrack, at: curCM)
                    if CMTimeCompare(srcDurCM, wantDurCM) != 0 {
                        targetTrack.scaleTimeRange(CMTimeRange(start: curCM, duration: srcDurCM), toDuration: wantDurCM)
                    }
                    curCM = targetEndCM
                }

                if CMTimeCompare(curCM, segEndWithPadCM) < 0 {
                    let holdDurCM = CMTimeSubtract(segEndWithPadCM, curCM)
                    let lastSrc = min(maxSrc - 0.034, max(0.0, pts.last?.1 ?? (maxSrc - 0.034)))
                    try? targetTrack.insertTimeRange(CMTimeRange(start: cmTime(lastSrc), duration: oneFrameCM), of: srcTrack, at: curCM)
                    if CMTimeCompare(oneFrameCM, holdDurCM) != 0 {
                        targetTrack.scaleTimeRange(CMTimeRange(start: curCM, duration: oneFrameCM), toDuration: holdDurCM)
                    }
                }
                return
            }
        }

        // Fall 2: B-Roll / Bildschirmaufnahme in Echtzeit 1.0x ab src_t0 + relOffset
        let s0 = min(maxSrc - 0.034, max(0.0, seg.src_t0 + relOffset))
        let avail = max(0.034, maxSrc - s0)
        let segStartCM = cmTime(dstStart)
        let segEndWithPadCM = CMTimeMinimum(cmTime(totalDur), cmTime(dstStart + segDur + 0.034))
        let wantTotal = CMTimeGetSeconds(CMTimeSubtract(segEndWithPadCM, segStartCM))
        if avail >= wantTotal {
            let sRange = CMTimeRange(start: cmTime(s0), duration: CMTimeSubtract(segEndWithPadCM, segStartCM))
            try? targetTrack.insertTimeRange(sRange, of: srcTrack, at: segStartCM)
        } else {
            let playDurCM = cmTime(avail)
            let playRange = CMTimeRange(start: cmTime(s0), duration: playDurCM)
            try? targetTrack.insertTimeRange(playRange, of: srcTrack, at: segStartCM)
            let holdAtCM = CMTimeAdd(segStartCM, playDurCM)
            if CMTimeCompare(holdAtCM, segEndWithPadCM) < 0 {
                let holdDurCM = CMTimeSubtract(segEndWithPadCM, holdAtCM)
                let lastFrameStart = max(0.0, maxSrc - 0.034)
                let oneFrameCM = cmTime(0.034)
                try? targetTrack.insertTimeRange(CMTimeRange(start: cmTime(lastFrameStart), duration: oneFrameCM), of: srcTrack, at: holdAtCM)
                if CMTimeCompare(oneFrameCM, holdDurCM) != 0 {
                    targetTrack.scaleTimeRange(CMTimeRange(start: holdAtCM, duration: oneFrameCM), toDuration: holdDurCM)
                }
            }
        }
    }

    private static func normalizeInstructions(
        _ list: [StageInstruction],
        totalDuration: CMTime,
        camTrackID: CMPersistentTrackID,
        timeline: StudioTimeline,
        bgURL: URL?,
        renderSize: CGSize,
        isExport: Bool
    ) -> [StageInstruction] {
        var result: [StageInstruction] = []
        var cursor = CMTime.zero

        for inst in list.sorted(by: { CMTimeCompare($0.timeRange.start, $1.timeRange.start) < 0 }) {
            let gapSec = CMTimeGetSeconds(CMTimeSubtract(inst.timeRange.start, cursor))
            let start: CMTime
            if gapSec > 0 && gapSec < 0.20 {
                start = cursor
            } else {
                start = CMTimeMaximum(inst.timeRange.start, cursor)
                if CMTimeCompare(start, cursor) > 0 {
                    let prev = result.last
                    result.append(StageInstruction(
                        timeRange: CMTimeRange(start: cursor, end: start),
                        cameraTrackID: camTrackID,
                        contentTrackID: prev?.contentTrackID,
                        staticImageURL: prev?.staticImageURL,
                        zustand: prev?.zustand ?? "voll",
                        glide: .none,
                        cameraBox: timeline.kamera_box,
                        buehne: timeline.buehne,
                        backgroundURL: bgURL,
                        renderSize: renderSize,
                        isExport: isExport
                    ))
                }
            }
            let end = CMTimeMinimum(CMTimeRangeGetEnd(inst.timeRange), totalDuration)
            if CMTimeCompare(end, start) > 0 {
                result.append(StageInstruction(
                    timeRange: CMTimeRange(start: start, end: end),
                    cameraTrackID: inst.cameraTrackID,
                    contentTrackID: inst.contentTrackID,
                    staticImageURL: inst.staticImageURL,
                    zustand: inst.zustand,
                    glide: inst.glide,
                    cameraBox: inst.cameraBox,
                    buehne: inst.buehne,
                    backgroundURL: inst.backgroundURL,
                    renderSize: inst.renderSize,
                    zoom: inst.zoom,
                    isExport: inst.isExport,
                    uebergang: inst.uebergang,
                    uebergangDauer: inst.uebergangDauer,
                    kameraPosition: inst.kameraPosition
                ))
                cursor = end
            }
        }

        if CMTimeCompare(cursor, totalDuration) < 0 {
            result.append(StageInstruction(
                timeRange: CMTimeRange(start: cursor, end: totalDuration),
                cameraTrackID: camTrackID,
                contentTrackID: nil,
                staticImageURL: nil,
                zustand: "voll",
                glide: .none,
                cameraBox: timeline.kamera_box,
                buehne: timeline.buehne,
                backgroundURL: bgURL,
                renderSize: renderSize,
                isExport: isExport
            ))
        }
        return result
    }
}
