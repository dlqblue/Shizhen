import SwiftUI
import AVFoundation

struct Thumbnail: View {
    let source: Source
    let frame: Int
    @ViewState private var image: CGImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.35)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height).clipped()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .task(id: "\(source.url.path):\(frame)") {
            do {
                try await Task.sleep(for: .milliseconds(85))
                let gen = try await source.thumbnailGenerator()
                gen.requestedTimeToleranceAfter = .zero
                gen.requestedTimeToleranceBefore = .zero
                let result = try await gen.image(at: mediaTime(frame))
                if !Task.isCancelled { image = result.image }
            } catch {
                if !Task.isCancelled { image = nil }
            }
        }
    }
}

// A single decoder serves the entire filmstrip, including full-resolution 5K sources.
private struct Filmstrip: View {
    let source: Source
    let first: Int
    let span: Int
    let count: Int
    @ViewState private var frames: [Int: CGImage] = [:]

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { i in
                    ZStack {
                        Color.ink
                        if let frame = frames[i] {
                            Image(decorative: frame, scale: 1).resizable().scaledToFill()
                        }
                    }
                    .frame(width: geometry.size.width / CGFloat(count), height: geometry.size.height)
                    .clipped()
                }
            }
        }
        .task(id: "\(source.url.path):\(first):\(span):\(count)") {
            do {
                try await Task.sleep(for: .milliseconds(70))
                let generator = try await source.thumbnailGenerator()
                generator.requestedTimeToleranceAfter = mediaTime(2)
                generator.requestedTimeToleranceBefore = mediaTime(2)
                var next: [Int: CGImage] = [:]
                for index in 0..<count {
                    try Task.checkCancellation()
                    let frame = first + (2 * index + 1) * span / (2 * count)
                    next[index] = try await generator.image(at: mediaTime(frame)).image
                }
                try Task.checkCancellation()
                frames = next
            } catch {
                if !Task.isCancelled { frames = [:] }
            }
        }
    }
}

private enum DragPart { case left, right, cover, move, seek }

private struct TrackDrag {
    let part: DragPart
    let initial: Moment
    let anchor: Int
}

struct Timeline: View {
    @ObservedObject var studio: Studio
    @ViewState private var drag: TrackDrag?
    private let filmTop: CGFloat = 32
    private let filmHeight: CGFloat = 68
    private let inset: CGFloat = 10

    private func ruler(width: CGFloat) -> some View {
        let span = studio.visibleFrames
        let raw = Double(span) * 85 / Double(max(1, width))
        let step = [3, 6, 15, 30, 60, 90, 150, 300, 450, 900, 1800, 3600, 7200, 18000, 36000]
            .first(where: { Double($0) >= raw }) ?? max(1, Int(raw))
        let first = (studio.startFrame + step - 1) / step * step
        let end = studio.startFrame + span
        return Canvas { context, size in
            let scale = width / Double(max(1, span))
            for mark in stride(from: first - step, through: end, by: step) {
                for subdivision in 0..<5 {
                    let x = inset + (Double(mark - studio.startFrame) + Double(step * subdivision) / 5) * scale
                    if x < inset - 0.1 || x > size.width - inset + 0.1 { continue }
                    let h: CGFloat = subdivision == 0 ? 7 : 3
                    let line = Path(CGRect(x: x, y: 26 - h, width: 1, height: h))
                    context.fill(line, with: .color(.white.opacity(subdivision == 0 ? 0.46 : 0.21)))
                    if subdivision == 0 {
                        let label = Text(clockText(mark, precise: step < frameRate))
                            .font(.system(size: 10.5, design: .monospaced)).foregroundColor(.mist)
                        let labelWidth: CGFloat = step < frameRate ? 27 : 17
                        let center = min(size.width - labelWidth, max(labelWidth, x))
                        context.draw(label, at: CGPoint(x: center, y: 8))
                    }
                }
            }
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 13) {
                Text("时间线").font(.system(size: 14, weight: .semibold))
                if let clip = studio.current {
                    Text(clockText(clip.start) + "  –  " + clockText(clip.end))
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.mist)
                }
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "arrow.left.and.right").font(.system(size: 11))
                    Text("拖动底栏移动片段").padding(.trailing, 11)
                    Image(systemName: "diamond.fill").font(.system(size: 9)).foregroundStyle(Color.gold)
                    Text("拖动菱形选封面").foregroundStyle(Color.mist)
                }.font(.system(size: 12))
                Divider().frame(height: 15)
                IconButton(name: "minus.magnifyingglass", hint: "缩小时间线") { studio.zoom(2) }
                    .disabled(studio.visibleFrames >= studio.total)
                Button("适配") {
                    studio.visibleFrames = studio.total
                    studio.startFrame = 0
                }.buttonStyle(.plain).font(.system(size: 12))
                IconButton(name: "plus.magnifyingglass", hint: "放大时间线") { studio.zoom(0.5) }
                    .disabled(studio.visibleFrames <= frameRate * 2)
            }
            .frame(height: 28)
            if let clip = studio.current, let source = studio.source {
                GeometryReader { geometry in
                    let w = max(10, geometry.size.width - 2 * inset)
                    let scale = w / CGFloat(max(1, studio.visibleFrames))
                    let x: (Int) -> CGFloat = { inset + CGFloat($0 - studio.startFrame) * scale }
                    let left = x(clip.start)
                    let right = x(clip.end)
                    let cover = x(clip.cover)
                    let cursor = x(studio.cursor)
                    let n = max(5, Int((w / 92).rounded(.up)))
                    let a = max(inset, min(w + inset, left))
                    let b = max(inset, min(w + inset, right))
                    ZStack(alignment: .topLeading) {
                        ruler(width: w).frame(height: 30)
                        Filmstrip(source: source, first: studio.startFrame, span: studio.visibleFrames, count: n)
                        .frame(width: w, height: filmHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 6)).offset(x: inset, y: filmTop)
                        Rectangle().fill(.black.opacity(0.53)).frame(width: a - inset, height: filmHeight)
                            .offset(x: inset, y: filmTop)
                        Rectangle().fill(.black.opacity(0.53)).frame(width: w + inset - b, height: filmHeight)
                            .offset(x: b, y: filmTop)
                        if b > a {
                            Rectangle().fill(Color.gold).frame(width: b - a, height: 3).offset(x: a, y: filmTop)
                            Rectangle().fill(Color.gold).frame(width: b - a, height: 3).offset(x: a, y: filmTop + filmHeight - 3)
                            if left >= inset - 0.5 {
                                handle.offset(x: left - 8, y: filmTop)
                            }
                            if right <= w + inset + 0.5 {
                                handle.offset(x: right - 6, y: filmTop)
                            }
                        }
                        if cursor >= inset, cursor <= inset + w {
                            Rectangle().fill(.white).frame(width: 1.5, height: filmHeight + 19)
                                .shadow(radius: 1).offset(x: cursor - 0.75, y: 20)
                            Image(systemName: "arrowtriangle.down.fill").font(.system(size: 12))
                                .foregroundStyle(.white).position(x: cursor, y: 20)
                        }
                        if cover >= inset, cover <= inset + w {
                            Rectangle().fill(Color.gold).frame(width: 2, height: 18)
                                .offset(x: cover - 1, y: filmTop + filmHeight - 16)
                            RoundedRectangle(cornerRadius: 2).fill(Color.gold).frame(width: 13, height: 13)
                                .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.ink, lineWidth: 1.5))
                                .rotationEffect(.degrees(45)).position(x: cover, y: filmTop + filmHeight + 1)
                        }
                        Capsule().fill(.white.opacity(0.075)).frame(width: w, height: 8).offset(x: inset, y: 119)
                        ForEach(studio.edits.moments.sorted { $1.id == clip.id && $0.id != clip.id }) { item in
                            let lower = max(inset, x(item.start)), upper = min(inset + w, x(item.end))
                            if upper > lower {
                                Capsule().fill(item.id == clip.id ? Color.gold : Color.mist.opacity(0.63))
                                    .frame(width: max(3, upper - lower), height: 8)
                                    .offset(x: lower, y: 119)
                            }
                        }
                    }
                    .frame(width: geometry.size.width, height: 135, alignment: .topLeading)
                    .clipped()
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                        let anchor = Int(((gesture.startLocation.x - inset) / scale).rounded()) + studio.startFrame
                        let point = Int(((gesture.location.x - inset) / scale).rounded()) + studio.startFrame
                        if drag == nil {
                            let start = gesture.startLocation
                            let part: DragPart
                            if start.y > 111 {
                                if !clip.contains(anchor), let other = studio.edits.moments.last(where: { $0.contains(anchor) }) {
                                    studio.select(other)
                                    drag = TrackDrag(part: .move, initial: other, anchor: anchor)
                                    studio.beginEdit()
                                    return
                                }
                                part = clip.contains(anchor) ? .move : .seek
                            } else if abs(start.x - cover) <= 13 && start.y > 80 {
                                part = .cover
                            } else if start.y >= 30 && min(abs(start.x - left), abs(start.x - right)) <= 11 {
                                part = abs(start.x - left) < abs(start.x - right) ? .left : .right
                            } else { part = .seek }
                            drag = TrackDrag(part: part, initial: clip, anchor: anchor)
                            studio.beginEdit()
                        }
                        guard let drag else { return }
                        var changed = drag.initial
                        let delta = point - drag.anchor
                        switch drag.part {
                        case .left:
                            changed.trimLeft(changed.start + delta)
                            studio.update(changed, seekTo: changed.start)
                        case .right:
                            changed.trimRight(changed.end + delta, total: studio.total)
                            studio.update(changed, seekTo: changed.end - 1)
                        case .move:
                            changed.move(to: changed.start + delta, total: studio.total)
                            studio.update(changed, seekTo: changed.cover)
                        case .cover:
                            changed.cover += delta
                            changed.clampCover()
                            studio.update(changed, seekTo: changed.cover)
                        case .seek:
                            studio.seek(point, follow: false)
                        }
                    }.onEnded { _ in
                        studio.endEdit()
                        drag = nil
                    })
                }
                .frame(height: 135)
                if studio.visibleFrames < studio.total {
                    Slider(value: Binding(get: { Double(studio.startFrame) }, set: { studio.startFrame = Int($0) }),
                           in: 0...Double(studio.total - studio.visibleFrames))
                        .controlSize(.mini).tint(.mist).padding(.horizontal, 6)
                        .help("移动可见时间范围")
                }
            }
        }
        .padding(.horizontal, 22).padding(.top, 12).padding(.bottom, 14)
        .background(Color.panel)
    }

    private var handle: some View {
        RoundedRectangle(cornerRadius: 4).fill(Color.gold)
            .frame(width: 14, height: filmHeight)
            .overlay(Capsule().fill(Color.ink.opacity(0.88)).frame(width: 2.5, height: 19))
    }
}
