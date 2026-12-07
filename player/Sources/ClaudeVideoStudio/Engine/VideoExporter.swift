import AVFoundation
import CoreMedia
import Foundation

struct ExportResult: Sendable {
    let outputURL: URL
    let downloadsCopyURL: URL?
    let videoDurationSeconds: Double
    let elapsedSeconds: Double
    let speedMultiplier: Double
}

/// 1:1 Hardware-Exporter über AVAssetReader + AVAssetWriter (Apple VideoToolbox).
/// Verwendet exakt dieselbe AVMutableComposition + AVMutableVideoComposition wie die Live-Vorschau.
final class VideoExporter: @unchecked Sendable {
    static func export(
        timeline: StudioTimeline,
        projektBasis: URL? = nil,
        range: (Double, Double)? = nil,
        outputURL: URL,
        alsoCopyToDownloads: Bool = false,
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> ExportResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        onProgress?(0.01, "Baue 1:1 Composition …")
        let built = try await TimelineBuilder.build(from: timeline, projektBasis: projektBasis, range: range, vorschau: false)
        onProgress?(0.02, String(format: "Composition bereit (%.0f ms) – starte VideoToolbox …", built.buildDurationMs))
        let comp = built.composition
        let vComp = built.videoComposition
        let totalSec = max(0.05, built.durationSeconds)

        let fm = FileManager.default
        try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmpURL = outputURL.deletingLastPathComponent().appendingPathComponent(".\(outputURL.lastPathComponent).tmp.mp4")
        try? fm.removeItem(at: tmpURL)

        let reader = try AVAssetReader(asset: comp)
        let videoTracks = try await comp.loadTracks(withMediaType: .video)
        let audioTracks = try await comp.loadTracks(withMediaType: .audio)

        let videoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: videoTracks,
            videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
        )
        videoOutput.videoComposition = vComp
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else {
            throw NSError(domain: "ClaudeVideoStudio", code: 20, userInfo: [NSLocalizedDescriptionKey: "VideoOutput konnte nicht hinzugefügt werden"])
        }
        reader.add(videoOutput)

        var audioOutput: AVAssetReaderAudioMixOutput? = nil
        if !audioTracks.isEmpty {
            let ao = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ])
            ao.alwaysCopiesSampleData = false
            ao.audioMix = built.audioMix
            if reader.canAdd(ao) {
                reader.add(ao)
                audioOutput = ao
            }
        }

        let writer = try AVAssetWriter(outputURL: tmpURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: timeline.breite,
            AVVideoHeightKey: timeline.hoehe,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 20_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: timeline.fps * 2,
                AVVideoExpectedSourceFrameRateKey: timeline.fps
            ]
        ])
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else {
            throw NSError(domain: "ClaudeVideoStudio", code: 21, userInfo: [NSLocalizedDescriptionKey: "VideoInput konnte nicht hinzugefügt werden"])
        }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput? = nil
        if audioOutput != nil {
            let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192_000
            ])
            ai.expectsMediaDataInRealTime = false
            if writer.canAdd(ai) {
                writer.add(ai)
                audioInput = ai
            }
        }

        guard reader.startReading() else {
            throw reader.error ?? NSError(domain: "ClaudeVideoStudio", code: 22, userInfo: [NSLocalizedDescriptionKey: "AVAssetReader startReading fehlgeschlagen"])
        }
        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "ClaudeVideoStudio", code: 23, userInfo: [NSLocalizedDescriptionKey: "AVAssetWriter startWriting fehlgeschlagen"])
        }
        writer.startSession(atSourceTime: .zero)

        let vQueue = DispatchQueue(label: "com.claudevideostudio.export.video")
        let aQueue = DispatchQueue(label: "com.claudevideostudio.export.audio")

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let group = DispatchGroup()

            group.enter()
            var videoDone = false
            var lastReported = CFAbsoluteTimeGetCurrent()
            videoInput.requestMediaDataWhenReady(on: vQueue) {
                guard !videoDone else { return }
                while videoInput.isReadyForMoreMediaData {
                    if let sample = videoOutput.copyNextSampleBuffer() {
                        let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
                        if !videoInput.append(sample) {
                            videoDone = true
                            videoInput.markAsFinished()
                            group.leave()
                            return
                        }
                        let now = CFAbsoluteTimeGetCurrent()
                        if now - lastReported >= 0.4 {
                            lastReported = now
                            let frac = max(0.02, min(0.98, pts / totalSec))
                            let elapsed = max(0.1, now - t0)
                            let speed = pts / elapsed
                            onProgress?(frac, String(format: "Exportiere %.0f%% · %.1fx Echtzeit", frac * 100, speed))
                        }
                    } else {
                        videoDone = true
                        videoInput.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }

            if let ao = audioOutput, let ai = audioInput {
                group.enter()
                var audioDone = false
                ai.requestMediaDataWhenReady(on: aQueue) {
                    guard !audioDone else { return }
                    while ai.isReadyForMoreMediaData {
                        if let sample = ao.copyNextSampleBuffer() {
                            if !ai.append(sample) {
                                audioDone = true
                                ai.markAsFinished()
                                group.leave()
                                return
                            }
                        } else {
                            audioDone = true
                            ai.markAsFinished()
                            group.leave()
                            return
                        }
                    }
                }
            }

            group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                writer.finishWriting {
                    if let err = writer.error ?? reader.error {
                        cont.resume(throwing: err)
                    } else {
                        cont.resume()
                    }
                }
            }
        }

        try? fm.removeItem(at: outputURL)
        try fm.moveItem(at: tmpURL, to: outputURL)

        var dlCopy: URL? = nil
        if alsoCopyToDownloads {
            let dlDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
            let dst = dlDir.appendingPathComponent(outputURL.lastPathComponent)
            try? fm.removeItem(at: dst)
            try? fm.copyItem(at: outputURL, to: dst)
            dlCopy = dst
        }

        let elapsed = max(0.01, CFAbsoluteTimeGetCurrent() - t0)
        onProgress?(1.0, String(format: "Fertig in %.1f s (%.1fx Echtzeit)", elapsed, totalSec / elapsed))
        return ExportResult(
            outputURL: outputURL,
            downloadsCopyURL: dlCopy,
            videoDurationSeconds: totalSec,
            elapsedSeconds: elapsed,
            speedMultiplier: totalSec / elapsed
        )
    }
}
