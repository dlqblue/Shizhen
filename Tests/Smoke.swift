import AppKit
import AVFoundation
import ImageIO
import Photos

@main
struct Smoke {
    // Check geometry without capturing a screen or enumerating any open windows.
    static func checkSelection() {
        let display = Display(id: 1, name: "Test", width: 2560, height: 1600, hdr: true, scale: 2)
        let rect = CaptureArea.drag(from: CGPoint(x: 850, y: 500), to: CGPoint(x: 90, y: 100), on: display)
        precondition(rect == CGRect(x: 90, y: 100, width: 760, height: 400))
        precondition(CaptureTarget(display: display, kind: .region(rect)).pixels == (1520, 800))
        for grip in CaptureArea.Grip.handles + [.move] {
            let origin = grip.location(rect)
            precondition(CaptureArea.Grip.hit(origin, in: rect) == grip)
            let changed = CaptureArea.drag(from: origin, to: CGPoint(x: -100, y: 900),
                                           on: display, original: rect, grip: grip)
            precondition(display.captureBounds.contains(changed) && CaptureArea.isUsable(changed))
        }
        let screen = CGRect(x: -1280, y: 1440, width: 1280, height: 800)
        let window = CaptureWindow(id: 2, pid: 123, appName: "Sample",
                                   frame: CGRect(x: -1190, y: 1540, width: 760, height: 400))
        precondition(window.localRect(on: screen) == rect)
        print("PASS  selection bounds and Retina pixels")
    }

    static func verify(_ pair: LivePair, clip: Moment) async throws {
        let video = try await Source.open(pair.movie)
        precondition(video.frames == clip.count && video.range == .sdr)
        guard let still = CGImageSourceCreateWithURL(pair.still as CFURL, nil),
              let data = CGImageSourceCopyPropertiesAtIndex(still, 0, nil) as? [CFString: Any],
              let maker = data[kCGImagePropertyMakerAppleDictionary] as? [String: Any],
              maker["17"] as? String == pair.identifier else { throw StudioError("HEIC identifier mismatch") }

        let asset = AVURLAsset(url: pair.movie)
        let metadata = try await asset.load(.metadata)
        let id = try await metadata.first { $0.identifier == .quickTimeMetadataContentIdentifier }?.load(.stringValue)
        precondition(id == pair.identifier)
        let reader = try AVAssetReader(asset: asset)
        guard let track = try await asset.loadTracks(withMediaType: .metadata).first else {
            throw StudioError("Missing still-image-time track")
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        let markers = AVAssetReaderOutputMetadataAdaptor(assetReaderTrackOutput: output)
        guard reader.startReading(), let marker = markers.nextTimedMetadataGroup(),
              marker.items.first?.identifier?.rawValue == LiveExporter.markerKey,
              marker.timeRange.start == mediaTime(clip.cover - clip.start) else {
            throw StudioError("Unexpected cover timestamp")
        }
        // Read the pair locally without importing it into the user's Photos library.
        let recognized: Bool = await withCheckedContinuation { continuation in
            PHLivePhoto.request(withResourceFileURLs: [pair.still, pair.movie], placeholderImage: nil,
                                targetSize: video.size, contentMode: .aspectFit) { photo, info in
                if info[PHLivePhotoInfoIsDegradedKey] as? Bool == true { return }
                let types = photo.map { PHAssetResource.assetResources(for: $0).map(\.type) } ?? []
                continuation.resume(returning: types.contains(.photo) && types.contains(.pairedVideo))
            }
        }
        precondition(recognized)
        print("PASS  \(clip.count) frames, cover \(clip.cover - clip.start), HEIC + MOV recognized by Photos")
    }

    @MainActor static func main() async throws {
        checkSelection()
        let source = try await Source.open(URL(fileURLWithPath: CommandLine.arguments[1]))
        let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let clips = [Moment(number: 1, start: 12, count: 30, cover: 12),
                     Moment(number: 2, start: 60, count: 180, cover: 239)]
        var ids = Set<String>()
        for clip in clips {
            let pair = try await LiveExporter.export(source: source, moment: clip, range: .sdr, sound: false,
                                                     folder: folder, base: "Test-\(clip.number)")
            precondition(ids.insert(pair.identifier).inserted)
            try await verify(pair, clip: clip)
        }
    }
}
