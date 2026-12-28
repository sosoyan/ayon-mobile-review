import Observation
import UIKit

/// One line, arrow or oval drawn on a picture.
nonisolated struct Stroke: Identifiable, Hashable, Sendable {
    enum Shape: Sendable { case line, arrow, oval }

    let id: UUID
    let shape: Shape
    /// As 0xRRGGBB.
    let color: Int
    /// As a part of the shorter side of the picture.
    let width: CGFloat
    /// From 0 to 1 across the picture. Arrows and ovals only need the first and the last one.
    private(set) var points: [CGPoint]

    init(shape: Shape, color: Int, width: CGFloat, start: CGPoint) {
        id = UUID()
        (self.shape, self.color, self.width) = (shape, color, width)
        points = [start]
    }

    mutating func add(_ point: CGPoint) {
        if shape != .line, points.count > 1 { points.removeLast() }
        points.append(point)
    }

    /// Arrows and ovals need a size. A line can also be a dot.
    var isVisible: Bool {
        guard shape != .line, let first = points.first, let last = points.last else { return true }
        return max(abs(last.x - first.x), abs(last.y - first.y)) > 0.01
    }

    func lineWidth(in size: CGSize) -> CGFloat { max(width * min(size.width, size.height), 1) }

    func path(in size: CGSize) -> CGPath {
        let path = CGMutablePath()
        let points = points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        guard let first = points.first, let last = points.last else { return path }
        switch shape {
        case .line:
            path.move(to: first)
            // Through the middles between the points, which makes the corners round.
            for (point, next) in zip(points.dropFirst(), points.dropFirst(2)) {
                path.addQuadCurve(to: CGPoint(x: (point.x + next.x) / 2, y: (point.y + next.y) / 2), control: point)
            }
            path.addLine(to: last)
        case .arrow:
            let (dx, dy) = (last.x - first.x, last.y - first.y)
            let length = hypot(dx, dy)
            let head = min(max(lineWidth(in: size) * 5, length * 0.25), length * 0.6)
            let angle = atan2(dy, dx)
            path.move(to: first)
            path.addLine(to: last)
            for side in [angle + 0.85 * .pi, angle - 0.85 * .pi] {
                path.move(to: last)
                path.addLine(to: CGPoint(x: last.x + head * cos(side), y: last.y + head * sin(side)))
            }
        case .oval:
            path.addEllipse(in: CGRect(
                x: min(first.x, last.x), y: min(first.y, last.y), width: abs(last.x - first.x), height: abs(last.y - first.y)))
        }
        return path
    }

    /// Whether a finger of this size touches it. Ovals only at their line.
    func isHit(at point: CGPoint, in size: CGSize, reach: CGFloat) -> Bool {
        path(in: size)
            .copy(strokingWithWidth: lineWidth(in: size) + 2 * reach, lineCap: .round, lineJoin: .round, miterLimit: 1)
            .contains(point)
    }
}

/// The strokes of a drawing, with every step to undo.
nonisolated struct StrokeHistory: Sendable {
    private(set) var strokes: [Stroke]
    private var past: [[Stroke]] = []
    private var future: [[Stroke]] = []

    init(_ strokes: [Stroke] = []) { self.strokes = strokes }

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    mutating func add(_ stroke: Stroke) { change(to: strokes + [stroke]) }

    mutating func erase(_ id: Stroke.ID) {
        guard strokes.contains(where: { $0.id == id }) else { return }
        change(to: strokes.filter { $0.id != id })
    }

    mutating func undo() {
        guard let last = past.popLast() else { return }
        future.append(strokes)
        strokes = last
    }

    mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(strokes)
        strokes = next
    }

    private mutating func change(to new: [Stroke]) {
        past.append(strokes)
        future = []
        strokes = new
    }
}

/// A drawing for a comment that is not sent yet.
nonisolated struct DraftDrawing: Identifiable, Sendable {
    /// Counts from 0.
    let frame: Int
    let strokes: [Stroke]
    /// The picture with the strokes, for everyone who looks at the comment.
    let composite: PublishFile
    /// Only the strokes, which AYON shows on top of the video.
    let layer: PublishFile

    var id: URL { composite.url }

    func delete() {
        composite.delete()
        layer.delete()
    }

    /// Both pictures are as large as the video.
    @concurrent
    static func make(_ strokes: [Stroke], on picture: UIImage, frame: Int, name: String) async throws -> DraftDrawing {
        let size = CGSize(width: picture.size.width * picture.scale, height: picture.size.height * picture.scale)
        let composite = try await file("\(name).png", render(strokes, on: picture, size: size))
        let layer = try await file("annotation-\(name).png", render(strokes, on: nil, size: size))
        return DraftDrawing(frame: frame, strokes: strokes, composite: composite, layer: layer)
    }

    private static func file(_ name: String, _ data: Data) async throws -> PublishFile {
        let folder = URL.temporaryDirectory.appending(path: "Uploads/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: AyonClient.headerName(name.replacing("/", with: "-")))
        try data.write(to: url)
        return try await PublishFile.read(url)
    }

    static func render(_ strokes: [Stroke], on picture: UIImage?, size: CGSize) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = picture != nil
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            picture?.draw(in: CGRect(origin: .zero, size: size))
            let context = context.cgContext
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for stroke in strokes {
                context.setStrokeColor(UIColor(rgb: stroke.color).cgColor)
                context.setLineWidth(stroke.lineWidth(in: size))
                context.addPath(stroke.path(in: size))
                context.strokePath()
            }
        }
    }
}

nonisolated extension UIColor {
    convenience init(rgb: Int) {
        self.init(
            red: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

/// The drawings that belong on top of the picture that is on screen.
@Observable
final class FrameDrawings {
    struct Item: Identifiable, Equatable {
        /// Changes when the drawing does.
        let id: String
        /// Count from 1, like in AYON.
        let frames: ClosedRange<Int>
        /// Missing for one that is not sent yet.
        let author: Comment.Author?
        let url: URL

        static func == (a: Item, b: Item) -> Bool { a.id == b.id && a.frames == b.frames }
    }

    /// Those of the version on screen.
    var items: [Item] = []
    private(set) var visible: [Item] = []
    private(set) var images: [UIImage] = []

    /// A drawing on a single frame would only flash by while the video plays.
    func show(frame: Int, isPlaying: Bool, isStill: Bool) {
        let new = items.filter { isStill || $0.frames.contains(frame + 1) && (!isPlaying || $0.frames.count > 1) }
        guard new != visible else { return }
        visible = new
        images = []
    }

    func hide() {
        guard !visible.isEmpty else { return }
        visible = []
        images = []
    }

    /// Leaves out drawings made on a picture of another shape, because they belong to another file of the version.
    func load(for size: CGSize?, with loader: ImageLoader) async {
        let wanted = visible
        var result: [UIImage] = []
        for item in wanted {
            let image = item.url.isFileURL
                ? await ImageLoader.decode((try? Data(contentsOf: item.url)) ?? Data(), maxPixels: 2048)
                : try? await loader.image(item.url, maxPixels: 2048)
            guard let image, let size, Self.fits(image.size, size) else { continue }
            result.append(image)
        }
        if !Task.isCancelled, wanted == visible { images = result }
    }

    nonisolated static func fits(_ drawing: CGSize, _ picture: CGSize) -> Bool {
        guard drawing.height > 0, picture.height > 0 else { return false }
        let (a, b) = (drawing.width / drawing.height, picture.width / picture.height)
        return abs(a - b) < 0.02 * b
    }
}
