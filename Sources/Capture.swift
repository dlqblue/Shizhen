import AppKit
import AVFoundation
import ScreenCaptureKit

struct Display: Identifiable, Equatable {
    let id: CGDirectDisplayID
    let name: String
    let width: Int
    let height: Int
    let hdr: Bool
    let scale: CGFloat

    @MainActor static var connected: [Display] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let pixels = screen.convertRectToBacking(screen.frame).size
            return Display(id: number.uint32Value, name: screen.localizedName,
                           width: Int(pixels.width) / 2 * 2, height: Int(pixels.height) / 2 * 2,
                           hdr: screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.0,
                           scale: screen.backingScaleFactor)
        }
    }

    @MainActor static func underPointer() -> CGDirectDisplayID? {
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(point) })?
            .deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}

// All sample callbacks and writer finalization run on one serial queue.
final class CaptureSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "studio.shizhen.capture", qos: .userInitiated)
    let url: URL
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let pixels: AVAssetWriterInputPixelBufferAdaptor
    private let audio: AVAssetWriterInput?
    private var first: CMTime?
    private var last: CMTime = .invalid
    private var latest: CVPixelBuffer?
    private var ended = false
    private var failed = false
    var onError: ((Error) -> Void)?

    init(url: URL, width: Int, height: Int, range: DynamicRange, sound: Bool) throws {
        self.url = url
        let file = try AVAssetWriter(url: url, fileType: .mov)
        if range == .pq {
            let software = AVMutableMetadataItem()
            software.identifier = .quickTimeMetadataSoftware
            software.value = ScreenWhite.software as NSString
            software.dataType = kCMMetadataBaseDataType_UTF8 as String
            file.metadata = [software]
        }
        let settings = range.encoding(width: width, height: height, realtime: true)
        guard file.canApply(outputSettings: settings, forMediaType: .video) else {
            throw StudioError("无法以当前屏幕分辨率录制，请降低显示分辨率后重试。")
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        file.add(input)
        if sound {
            let track = AVAssetWriterInput(mediaType: .audio, outputSettings: LiveExporter.audioSettings)
            track.expectsMediaDataInRealTime = true
            file.add(track)
            audio = track
        } else {
            audio = nil
        }
        writer = file
        video = input
        super.init()
        guard writer.startWriting() else { throw writer.error ?? StudioError("无法开始录制。") }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { self.report(error) }
    }

    private func report(_ error: Error) {
        guard !failed, !ended else { return }
        failed = true
        onError?(error)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid, !ended, !failed else { return }
        if writer.status == .failed {
            report(writer.error ?? StudioError("录制中断，请检查可用磁盘空间。"))
            return
        }
        let time = sampleBuffer.presentationTimeStamp
        switch type {
        case .screen:
            guard let info = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
                  let image = sampleBuffer.imageBuffer else { return }
            append(image, time: time)
        case .audio:
            guard let first, time >= first, let audio, audio.isReadyForMoreMediaData else { return }
            if !audio.append(sampleBuffer) { report(writer.error ?? StudioError("写入系统声音失败。")) }
        default: break
        }
    }

    func append(_ buffer: CVPixelBuffer, time: CMTime) {
        guard time.isValid, !last.isValid || time > last else { return }
        if first == nil {
            first = time
            writer.startSession(atSourceTime: time)
        }
        guard video.isReadyForMoreMediaData else { return }
        if pixels.append(buffer, withPresentationTime: time) {
            latest = buffer
            last = time
        } else {
            report(writer.error ?? StudioError("录制画面写入失败。"))
        }
    }

    func finish(at stop: CMTime) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.ended = true
                guard self.first != nil, let image = self.latest, self.writer.status == .writing else {
                    if self.writer.status == .writing { self.writer.cancelWriting() }
                    continuation.resume(throwing: self.writer.error ?? StudioError("没有录到画面，请检查屏幕录制权限。"))
                    return
                }
                // ScreenCaptureKit emits no new frames on a completely still desktop.
                let tail = stop - mediaTime(1)
                if tail > self.last, self.video.isReadyForMoreMediaData {
                    _ = self.pixels.append(image, withPresentationTime: tail)
                }
                self.writer.endSession(atSourceTime: max(stop, self.last + mediaTime(1)))
                self.video.markAsFinished()
                self.audio?.markAsFinished()
                self.latest = nil
                self.writer.finishWriting {
                    if self.writer.status == .completed {
                        continuation.resume(returning: self.url)
                    } else {
                        continuation.resume(throwing: self.writer.error ?? StudioError("录制未能保存。"))
                    }
                }
            }
        }
    }

    func discard() {
        queue.async {
            self.ended = true
            if self.writer.status == .writing { self.writer.cancelWriting() }
            try? FileManager.default.removeItem(at: self.url)
        }
    }
}

@MainActor
final class Recorder {
    private var stream: SCStream?
    private var sink: CaptureSink?

    static var library: URL { Source.recordings }

    static func configuration(target: CaptureTarget, hdr: Bool, sound: Bool) throws -> SCStreamConfiguration {
        let config: SCStreamConfiguration
        if hdr {
            if #available(macOS 26.0, *) {
                config = SCStreamConfiguration(preset: .captureHDRRecordingPreservedSDRHDR10)
            } else {
                config = SCStreamConfiguration(preset: .captureHDRStreamCanonicalDisplay)
                config.pixelFormat = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                config.colorSpaceName = CGColorSpace.itur_2100_PQ
                config.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_2020
            }
        } else {
            config = SCStreamConfiguration()
            config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            config.colorSpaceName = CGColorSpace.itur_709
            config.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        }
        (config.width, config.height) = target.pixels
        if case .region(let rect) = target.kind {
            guard target.display.captureBounds.contains(rect), CaptureArea.isUsable(rect) else {
                throw StudioError("录屏区域已超出屏幕或太小，请重新框选。")
            }
            config.sourceRect = rect
        }
        config.minimumFrameInterval = mediaTime(1)
        config.queueDepth = 6
        config.showsCursor = true
        config.capturesAudio = sound
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        return config
    }

    static func streamSettings(target: CaptureTarget, content: SCShareableContent,
                               hdr: Bool, sound: Bool) throws -> (SCContentFilter, SCStreamConfiguration) {
        let display = target.display
        guard Display.connected.contains(display) else {
            throw StudioError("屏幕已断开或显示设置有变，请重新选择。")
        }
        let filter: SCContentFilter
        let config = try Self.configuration(target: target, hdr: hdr, sound: sound)
        switch target.kind {
        case .screen, .region:
            guard let screen = content.displays.first(where: { $0.displayID == display.id }) else {
                throw StudioError("所选屏幕当前不可用，请唤醒屏幕后重新选择。")
            }
            let ownApp = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            filter = SCContentFilter(display: screen, excludingApplications: ownApp, exceptingWindows: [])
        case .window(let chosen):
            guard let window = content.windows.first(where: {
                $0.windowID == chosen.id && $0.owningApplication?.processID == chosen.pid && $0.isOnScreen
            }) else { throw StudioError("所选窗口已关闭、最小化或无法录制，请重新选择。") }
            filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            let size = filter.contentRect.size
            guard scale > 0, size.width > 0, size.height > 0 else {
                throw StudioError("无法获取所选窗口的大小，请重新选择。")
            }
            (config.width, config.height) = CaptureTarget.pixels(size, scale: scale)
            config.ignoreShadowsSingleWindow = true
            config.ignoreGlobalClipSingleWindow = true
            config.preservesAspectRatio = true
            config.scalesToFit = true
        }
        return (filter, config)
    }

    func start(target: CaptureTarget, hdr: Bool, sound: Bool, onError: @escaping (Error) -> Void) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let (filter, config) = try Self.streamSettings(target: target, content: content, hdr: hdr, sound: sound)
        try FileManager.default.createDirectory(at: Self.library, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "录屏 " + stamp.string(from: Date()) + " " + UUID().uuidString.prefix(4) + ".mov"
        let output = try CaptureSink(url: Self.library.appendingPathComponent(String(name)),
                                     width: config.width, height: config.height,
                                     range: hdr ? .pq : .sdr, sound: sound)
        output.onError = onError
        let capture = SCStream(filter: filter, configuration: config, delegate: output)
        do {
            try capture.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            if sound { try capture.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.queue) }
            try await capture.startCapture()
            sink = output
            stream = capture
        } catch {
            output.discard()
            throw error
        }
    }

    func stop() async throws -> URL {
        guard let capture = stream, let output = sink else { throw StudioError("没有正在录制的屏幕。") }
        let stop = CMClockGetTime(CMClockGetHostTimeClock())
        stream = nil
        sink = nil
        try? await capture.stopCapture()
        return try await output.finish(at: stop)
    }
}
