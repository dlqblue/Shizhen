import AppKit
import AVFoundation
import CoreMedia
import CoreImage
import CoreImage.CIFilterBuiltins
import VideoToolbox

struct StudioError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// All positions in the editor are frames on the 30 fps export timeline.
// Ranges are half-open, so the last possible cover is end - 1.
let frameRate = 30
func seconds(_ frames: Int) -> Double { Double(frames) / Double(frameRate) }
func mediaTime(_ frames: Int) -> CMTime { CMTime(value: Int64(frames), timescale: Int32(frameRate)) }

func clockText(_ frame: Int, precise: Bool = true) -> String {
    let t = max(0, frame)
    let whole = t / frameRate
    let stamp = String(format: "%02d:%02d", whole / 60, whole % 60)
    return precise ? stamp + String(format: ".%02d", (t % frameRate * 100 + frameRate / 2) / frameRate) : stamp
}

struct Moment: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    let number: Int
    var start: Int
    var count: Int
    var cover: Int
    var end: Int { start + count }
    var name: String { String(format: "实况 %02d", number) }

    init(number: Int, start: Int, count: Int, cover: Int? = nil) {
        self.number = number
        self.start = start
        self.count = count
        self.cover = cover ?? start + count / 2
    }

    mutating func setLength(_ frames: Int, total: Int) {
        count = min(total, 6 * frameRate, max(frameRate, frames))
        start = min(start, total - count)
        clampCover()
    }

    mutating func trimLeft(_ frame: Int) {
        let oldEnd = end
        start = min(oldEnd - frameRate, max(0, oldEnd - 6 * frameRate, frame))
        count = oldEnd - start
        clampCover()
    }

    mutating func trimRight(_ frame: Int, total: Int) {
        count = min(total - start, 6 * frameRate, max(frameRate, frame - start))
        clampCover()
    }

    mutating func move(to frame: Int, total: Int) {
        let next = max(0, min(total - count, frame))
        cover += next - start
        start = next
    }

    mutating func clampCover() { cover = min(end - 1, max(start, cover)) }
    func contains(_ frame: Int) -> Bool { start <= frame && frame < end }

    func validate(total: Int) throws {
        guard (frameRate...6 * frameRate).contains(count), start >= 0, end <= total, contains(cover) else {
            throw StudioError("片段需要在素材范围内，长度为 1–6 秒，封面需位于片段内。")
        }
    }
}

enum DynamicRange: String, Sendable {
    case sdr, pq, hlg
    var isHDR: Bool { self != .sdr }
    var label: String { isHDR ? "HDR" : "SDR" }
    var transfer: String {
        switch self {
        case .sdr: return AVVideoTransferFunction_ITU_R_709_2
        case .pq: return AVVideoTransferFunction_SMPTE_ST_2084_PQ
        case .hlg: return AVVideoTransferFunction_ITU_R_2100_HLG
        }
    }
    var primaries: String { isHDR ? AVVideoColorPrimaries_ITU_R_2020 : AVVideoColorPrimaries_ITU_R_709_2 }
    var matrix: String { isHDR ? AVVideoYCbCrMatrix_ITU_R_2020 : AVVideoYCbCrMatrix_ITU_R_709_2 }
    var pixelFormat: OSType {
        isHDR ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }
    func encoding(width: Int, height: Int, realtime: Bool) -> [String: Any] {
        let profile = isHDR ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel
        let rate = min(100_000_000, max(5_000_000, width * height * (realtime ? 5 : 6)))
        var compression: [String: Any] = [
            AVVideoProfileLevelKey: profile as String,
            AVVideoAverageBitRateKey: rate,
            AVVideoExpectedSourceFrameRateKey: frameRate,
            AVVideoMaxKeyFrameIntervalKey: frameRate,
            AVVideoAllowFrameReorderingKey: false
        ]
        // SCRecordingOutput requests this for HDR screen recordings. Our custom writer
        // must do it explicitly. Exported frames have already been white-mapped.
        if #available(macOS 26, *), realtime, self == .pq {
            compression[kVTCompressionPropertyKey_HDRMetadataInsertionMode as String] =
                kVTHDRMetadataInsertionMode_RequestSDRRangePreservation
        }
        return [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: primaries,
                AVVideoTransferFunctionKey: transfer,
                AVVideoYCbCrMatrixKey: matrix
            ],
            AVVideoCompressionPropertiesKey: compression
        ]
    }
}

enum ScreenWhite {
    static let software = "Shizhen Screen Capture / PQ 100"
    static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!,
        .cacheIntermediates: false
    ])

    // ScreenCaptureKit's desktop white is 100 cd/m². Core Image's PQ conversion
    // maps 203 cd/m² to linear 1. Keep black fixed and compress the extra gain
    // above white, joining the unmodified signal again at 1,000 cd/m².
    static func adjusted(_ image: CIImage) -> CIImage {
        let lifted = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: log2(203.0 / 100.0)])
        let curve = CIFilter.toneMapHeadroom()
        curve.inputImage = lifted
        curve.sourceHeadroom = 1000 / 100
        curve.targetHeadroom = 1000 / 203
        guard let mapped = curve.outputImage else { return image }
        return mapped.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: image])
    }

    // Preserve desktop midtones and leave a small shoulder for specular highlights
    // when the user explicitly requests an SDR file. Values are linear, not PQ codes.
    private static let sdrCurve: Data = {
        var samples = [Float]()
        let knee: Float = 0.8
        for index in 0...4096 {
            let input = Float(index) / 256
            let above = max(0, input - knee)
            let output = min(input, knee) + (1 - knee) * above / (1 - knee + above)
            samples.append(contentsOf: [output, output, output])
        }
        return samples.withUnsafeBytes { Data($0) }
    }()

    static func downconvert(_ normalized: CIImage) -> CIImage {
        normalized.applyingFilter("CIColorCurves", parameters: [
            "inputCurvesData": sdrCurve, "inputCurvesDomain": CIVector(x: 0, y: 16),
            "inputColorSpace": CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
        ])
    }

    static func preview(_ asset: AVAsset) async throws -> AVMutableVideoComposition {
        let render = try await AVMutableVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
            request.finish(with: adjusted(request.sourceImage), context: context)
        })
        render.colorPrimaries = DynamicRange.pq.primaries
        render.colorTransferFunction = DynamicRange.pq.transfer
        render.colorYCbCrMatrix = DynamicRange.pq.matrix
        render.perFrameHDRDisplayMetadataPolicy = .generate
        return render
    }
}

struct Source: Sendable {
    let url: URL
    let frames: Int
    let size: CGSize
    let range: DynamicRange
    let audio: Bool
    let revision: Date?
    let usesScreenWhite: Bool
    var isExample: Bool { url == Bundle.main.url(forResource: "Sunset", withExtension: "mp4") }
    var title: String { isExample ? "湖畔日落 · 示例" : url.lastPathComponent }

    static func open(_ url: URL) async throws -> Source {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw StudioError("找不到视频轨道，请选择可播放的录屏或视频。")
        }
        let (size, transform, formats, time) = try await video.load(.naturalSize, .preferredTransform, .formatDescriptions, .timeRange)
        let rect = CGRect(origin: .zero, size: size).applying(transform).standardized
        guard time.end.seconds.isFinite, time.end.seconds >= 1, rect.width >= 2, rect.height >= 2 else {
            throw StudioError("素材至少要有 1 秒，请录制更长的片段。")
        }
        let transfer = formats.first.flatMap {
            CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        }
        let range: DynamicRange
        switch transfer {
        case AVVideoTransferFunction_SMPTE_ST_2084_PQ: range = .pq
        case AVVideoTransferFunction_ITU_R_2100_HLG: range = .hlg
        default: range = .sdr
        }
        let audio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        var screenWhite = false
        if range == .pq {
            let metadata = try await asset.load(.metadata)
            let software = metadata.first { $0.identifier == .quickTimeMetadataSoftware }
            let tagged = try await software?.load(.stringValue) == ScreenWhite.software
            // Version 1.0 had no capture tag. Match its path and naming convention only.
            let legacy = url.deletingLastPathComponent().standardizedFileURL == Self.recordings.standardizedFileURL
                && url.lastPathComponent.range(of: #"^录屏 \d{4}-\d{2}-\d{2} \d{2}\.\d{2}\.\d{2} [0-9A-F]{4}\.mov$"#,
                                               options: .regularExpression) != nil
            screenWhite = tagged || legacy
        }
        let evenSize = CGSize(width: Int(rect.width.rounded()) / 2 * 2, height: Int(rect.height.rounded()) / 2 * 2)
        let revision = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        return Source(url: url, frames: Int(floor(time.end.seconds * Double(frameRate) + 0.000001)),
                      size: evenSize, range: range, audio: audio, revision: revision, usesScreenWhite: screenWhite)
    }

    static var recordings: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("拾帧录屏", isDirectory: true)
    }

    @MainActor func playerItem() async throws -> AVPlayerItem {
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        if usesScreenWhite {
            item.videoComposition = try await ScreenWhite.preview(asset)
            item.appliesPerFrameHDRDisplayMetadata = false
        }
        return item
    }

    func thumbnailGenerator() async throws -> AVAssetImageGenerator {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        if usesScreenWhite { generator.videoComposition = try await ScreenWhite.preview(asset) }
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 240)
        return generator
    }
}
