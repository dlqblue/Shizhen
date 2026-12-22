import AVFoundation
import CoreImage
import ImageIO
import Photos
import UniformTypeIdentifiers

struct LivePair: Sendable {
    let still: URL
    let movie: URL
    let identifier: String
}

enum LiveExporter {
    static let markerKey = "mdta/com.apple.quicktime.still-image-time"
    static let context = CIContext(options: [.cacheIntermediates: false])

    private static func markerTrack() throws -> AVAssetWriterInputMetadataAdaptor {
        let specs: [[String: Any]] = [[
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: markerKey,
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8
        ]]
        var description: CMFormatDescription?
        let status = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: specs as CFArray, formatDescriptionOut: &description)
        guard status == noErr, let description else { throw StudioError("无法创建实况封面时间轨。") }
        let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
        return AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
    }

    private static func writeMarker(_ marker: AVAssetWriterInputMetadataAdaptor, frame: Int) throws {
        let item = AVMutableMetadataItem()
        item.identifier = AVMetadataIdentifier(rawValue: markerKey)
        item.dataType = kCMMetadataBaseDataType_SInt8 as String
        item.value = NSNumber(value: Int8(0))
        let span = CMTimeRange(start: mediaTime(frame), duration: mediaTime(1))
        guard marker.append(AVTimedMetadataGroup(items: [item], timeRange: span)) else {
            throw StudioError("无法写入实况封面时间。")
        }
        marker.assetWriterInput.markAsFinished()
    }

    private static func writeCover(_ buffer: CVPixelBuffer, range: DynamicRange, pair: LivePair) throws {
        let image = CIImage(cvPixelBuffer: buffer).settingProperties([
            kCGImagePropertyMakerAppleDictionary as String: ["17": pair.identifier]
        ])
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        if range.isHDR {
            let pq = CGColorSpace(name: CGColorSpace.itur_2100_PQ)!
            try context.writeHEIF10Representation(of: image, to: pair.still, colorSpace: pq, options: [quality: 0.96])
        } else {
            let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
            try context.writeHEIFRepresentation(of: image, to: pair.still, format: .RGBA8, colorSpace: srgb, options: [quality: 0.96])
        }
        guard let source = CGImageSourceCreateWithURL(pair.still as CFURL, nil),
              let data = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let apple = data[kCGImagePropertyMakerAppleDictionary] as? [String: Any],
              apple["17"] as? String == pair.identifier else {
            throw StudioError("写入 HEIC 实况配对标识失败。")
        }
    }

    private static func makeComposition(_ source: Source, moment: Moment, includeSound: Bool,
                                        range: DynamicRange) async throws -> (AVMutableComposition, AVMutableVideoComposition) {
        let asset = AVURLAsset(url: source.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let composition = AVMutableComposition()
        let span = CMTimeRange(start: mediaTime(moment.start), duration: mediaTime(moment.count))
        guard let original = try await asset.loadTracks(withMediaType: .video).first,
              let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw StudioError("无法读取原片。") }
        try video.insertTimeRange(span, of: original, at: .zero)
        let (size, transform) = try await original.load(.naturalSize, .preferredTransform)
        let bounds = CGRect(origin: .zero, size: size).applying(transform).standardized
        let upright = transform.concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
        layer.setTransform(upright, at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: span.duration)
        instruction.layerInstructions = [layer]
        let render = AVMutableVideoComposition()
        render.renderSize = source.size
        render.frameDuration = mediaTime(1)
        render.instructions = [instruction]
        render.colorPrimaries = range.primaries
        render.colorTransferFunction = range.transfer
        render.colorYCbCrMatrix = range.matrix
        if includeSound, source.audio, let sound = try await asset.loadTracks(withMediaType: .audio).first {
            let overlap = CMTimeRangeGetIntersection(span, otherRange: try await sound.load(.timeRange))
            if !overlap.isEmpty, overlap.isValid, let track = composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
            ) {
                try track.insertTimeRange(overlap, of: sound, at: overlap.start - span.start)
            }
        }
        return (composition, render)
    }

    static func export(source: Source, moment: Moment, range: DynamicRange, sound: Bool,
                       folder: URL, base: String) async throws -> LivePair {
        try moment.validate(total: source.frames)
        let pair = LivePair(still: folder.appendingPathComponent(base + ".HEIC"),
                            movie: folder.appendingPathComponent(base + ".MOV"), identifier: UUID().uuidString)
        // Keep the original PQ samples until screen white has been normalized.
        // Letting the compositor convert to Rec. 709 first would bake the dark white into SDR.
        let decodedRange = source.usesScreenWhite ? source.range : range
        let (composition, render) = try await makeComposition(source, moment: moment, includeSound: sound, range: decodedRange)
        let reader = try AVAssetReader(asset: composition)
        let tracks = try await composition.loadTracks(withMediaType: .video)
        let videoOutput = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: decodedRange.pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        videoOutput.videoComposition = render
        videoOutput.alwaysCopiesSampleData = false
        reader.add(videoOutput)

        let writer = try AVAssetWriter(url: pair.movie, fileType: .mov)
        let identifier = AVMutableMetadataItem()
        identifier.identifier = .quickTimeMetadataContentIdentifier
        identifier.value = pair.identifier as NSString
        identifier.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [identifier]
        let settings = range.encoding(width: Int(source.size.width), height: Int(source.size.height), realtime: false)
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw StudioError("当前分辨率无法编码为 HEVC，请检查原片。")
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let outputAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: range.pixelFormat,
            kCVPixelBufferWidthKey as String: Int(source.size.width),
            kCVPixelBufferHeightKey as String: Int(source.size.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput,
            sourcePixelBufferAttributes: source.usesScreenWhite ? outputAttributes : nil)
        writer.add(videoInput)
        let marker = try markerTrack()
        guard writer.canAdd(marker.assetWriterInput) else { throw StudioError("无法添加封面时间轨。") }
        writer.add(marker.assetWriterInput)

        var soundPipe: (AVAssetReaderTrackOutput, AVAssetWriterInput)?
        if let audio = try await composition.loadTracks(withMediaType: .audio).first {
            let output = AVAssetReaderTrackOutput(track: audio, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            reader.add(output)
            writer.add(input)
            soundPipe = (output, input)
        }
        guard reader.startReading() else { throw reader.error ?? StudioError("无法解码片段。") }
        guard writer.startWriting() else { throw writer.error ?? StudioError("无法开始写入实况视频。") }
        writer.startSession(atSourceTime: .zero)
        do {
            try writeMarker(marker, frame: moment.cover - moment.start)
            try pump(reader: reader, writer: writer, output: videoOutput, pixels: pixels, soundPipe: soundPipe,
                     pair: pair, moment: moment, range: range, normalizeWhite: source.usesScreenWhite)
            writer.endSession(atSourceTime: mediaTime(moment.count))
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? StudioError("实况视频写入失败。") }
            return pair
        } catch {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
    }

    static var audioSettings: [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
         AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192000]
    }

    private static func mappedFrame(_ input: CVPixelBuffer, pool: CVPixelBufferPool?, range: DynamicRange) throws -> CVPixelBuffer {
        var output: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess, let output else {
            throw StudioError("无法分配亮度映射所需的视频帧。")
        }
        let color = CGColorSpace(name: range.isHDR ? CGColorSpace.itur_2100_PQ : CGColorSpace.itur_709)!
        CVBufferSetAttachment(output, kCVImageBufferColorPrimariesKey, range.primaries as CFString, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferTransferFunctionKey, range.transfer as CFString, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferYCbCrMatrixKey, range.matrix as CFString, .shouldPropagate)
        let normalized = ScreenWhite.adjusted(CIImage(cvPixelBuffer: input))
        let image = range == .sdr ? ScreenWhite.downconvert(normalized) : normalized
        ScreenWhite.context.render(image, to: output, bounds: image.extent, colorSpace: color)
        return output
    }

    // Feed both tracks together. A writer may hold back one input until the other catches up.
    private static func pump(reader: AVAssetReader, writer: AVAssetWriter, output: AVAssetReaderVideoCompositionOutput,
                             pixels: AVAssetWriterInputPixelBufferAdaptor,
                             soundPipe: (AVAssetReaderTrackOutput, AVAssetWriterInput)?,
                             pair: LivePair, moment: Moment, range: DynamicRange, normalizeWhite: Bool) throws {
        let input = pixels.assetWriterInput
        var frame = 0
        var pending = output.copyNextSampleBuffer()
        var current: CVPixelBuffer?
        var videoDone = false
        var audioDone = soundPipe == nil
        var lastProgress = Date()
        while !videoDone || !audioDone {
            try Task.checkCancellation()
            if reader.status == .failed { throw reader.error ?? StudioError("无法解码原片。") }
            if writer.status != .writing { throw writer.error ?? StudioError("写入中断。") }
            var advanced = false
            if !videoDone && input.isReadyForMoreMediaData {
                try autoreleasepool {
                    guard frame < moment.count else {
                        videoDone = true
                        input.markAsFinished()
                        return
                    }
                    // A static screen can produce a single sample lasting several seconds.
                    // Hold its image until the next presentation timestamp, including at the end.
                    while let sample = pending, current == nil || sample.presentationTimeStamp <= mediaTime(frame) {
                        if let buffer = CMSampleBufferGetImageBuffer(sample) { current = buffer }
                        pending = output.copyNextSampleBuffer()
                    }
                    guard let buffer = current else {
                        throw reader.error ?? StudioError("没有读到可用的视频帧。")
                    }
                    let videoFrame = normalizeWhite ? try mappedFrame(buffer, pool: pixels.pixelBufferPool, range: range) : buffer
                    if frame == moment.cover - moment.start { try writeCover(videoFrame, range: range, pair: pair) }
                    guard pixels.append(videoFrame, withPresentationTime: mediaTime(frame)) else {
                        throw writer.error ?? StudioError("写入视频帧失败。")
                    }
                    frame += 1
                }
                advanced = true
            }
            if !audioDone, let (from, to) = soundPipe, to.isReadyForMoreMediaData {
                if let sample = from.copyNextSampleBuffer() {
                    guard to.append(sample) else { throw writer.error ?? StudioError("音轨写入失败。") }
                } else {
                    to.markAsFinished()
                    audioDone = true
                }
                advanced = true
            }
            if advanced {
                lastProgress = Date()
            } else if Date().timeIntervalSince(lastProgress) > 45 {
                throw StudioError("编码器没有响应，请重试。")
            } else {
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
        guard frame == moment.count, reader.status != .failed else {
            throw reader.error ?? StudioError("视频缺帧，无法生成完整的片段。")
        }
    }

    static func addToPhotos(_ pairs: [LivePair]) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw StudioError("请在「系统设置 → 隐私与安全性 → 照片」允许拾帧添加照片，或改为导出到文件夹。")
        }
        try await PHPhotoLibrary.shared().performChanges {
            for pair in pairs {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, fileURL: pair.still, options: nil)
                request.addResource(with: .pairedVideo, fileURL: pair.movie, options: nil)
            }
        }
    }
}
