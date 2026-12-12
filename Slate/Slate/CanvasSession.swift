import UIKit

enum WritingTool {
    case pencil, eraser
}

nonisolated enum InkColor: String, Codable, CaseIterable, Equatable, Sendable {
    case adaptive
    case red
    case blue

    var title: String {
        switch self {
        case .adaptive: "Black / White"
        case .red: "Red"
        case .blue: "Blue"
        }
    }

    func uiColor(dark: Bool) -> UIColor {
        switch self {
        case .adaptive:
            dark ? UIColor(white: 0.93, alpha: 1) : UIColor(red: 0.12, green: 0.15, blue: 0.21, alpha: 1)
        case .red:
            dark ? UIColor(red: 0.98, green: 0.34, blue: 0.34, alpha: 1) : UIColor(red: 0.84, green: 0.18, blue: 0.20, alpha: 1)
        case .blue:
            dark ? UIColor(red: 0.35, green: 0.58, blue: 1.00, alpha: 1) : UIColor(red: 0.14, green: 0.36, blue: 0.86, alpha: 1)
        }
    }
}

nonisolated struct CanvasViewport: Codable, Equatable, Sendable {
    var origin: CGPoint = .zero
    var zoom: CGFloat = 1
}

nonisolated struct EncodedStroke: Codable, Sendable {
    var points: [CGPoint]
    var color: InkColor
    var width: CGFloat

    private enum CodingKeys: String, CodingKey {
        case points, color, width
    }

    init(points: [CGPoint], color: InkColor = .adaptive, width: CGFloat = InkStroke.defaultWidth) {
        self.points = points
        self.color = color
        self.width = (width.isFinite && width > 0) ? width : InkStroke.defaultWidth
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        points = try container.decode([CGPoint].self, forKey: .points)
        color = try container.decodeIfPresent(InkColor.self, forKey: .color) ?? .adaptive
        let decodedWidth = try container.decodeIfPresent(CGFloat.self, forKey: .width) ?? InkStroke.defaultWidth
        width = (decodedWidth.isFinite && decodedWidth > 0) ? decodedWidth : InkStroke.defaultWidth
    }
}

nonisolated struct DrawingSnapshot: Codable, Sendable {
    var strokes: [EncodedStroke] = []
    var viewport = CanvasViewport()

    private enum CodingKeys: String, CodingKey {
        case strokes, viewport
    }

    init(strokes: [EncodedStroke] = [], viewport: CanvasViewport = CanvasViewport()) {
        self.strokes = strokes
        self.viewport = viewport
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        viewport = try container.decodeIfPresent(CanvasViewport.self, forKey: .viewport) ?? CanvasViewport()
        if let styled = try? container.decodeIfPresent([EncodedStroke].self, forKey: .strokes) {
            strokes = styled
        } else {
            let legacy = try container.decodeIfPresent([[CGPoint]].self, forKey: .strokes) ?? []
            strokes = legacy.map { EncodedStroke(points: $0) }
        }
    }

    var hasValidViewport: Bool {
        viewport.origin.x.isFinite && viewport.origin.y.isFinite
            && viewport.zoom.isFinite && viewport.zoom > 0
    }
}

final class StrokeDraft {
    private let path = CGMutablePath()
    private(set) var points: [CGPoint]
    let color: InkColor
    let width: CGFloat

    init(at point: CGPoint, color: InkColor = .adaptive, width: CGFloat = InkStroke.defaultWidth) {
        self.color = color
        self.width = width
        points = [point]
        path.move(to: point)
    }

    func append(_ point: CGPoint) {
        guard let last = points.last, point != last else { return }
        let midpoint = CGPoint(x: (last.x + point.x) / 2, y: (last.y + point.y) / 2)
        path.addQuadCurve(to: midpoint, control: last)
        points.append(point)
    }

    func addLivePath(to context: CGContext) {
        context.addPath(path)
        let last = points[points.count - 1]
        let end = points.count > 1 ? last : CGPoint(x: last.x + 0.01, y: last.y)
        context.addLine(to: end)
    }

    func completedPath() -> CGPath {
        let result = path.mutableCopy() ?? CGMutablePath()
        // A tiny segment gives taps the same round cap as the rest of the ink.
        let last = points[points.count - 1]
        let end = points.count > 1 ? last : CGPoint(x: last.x + 0.01, y: last.y)
        result.addLine(to: end)
        return result
    }
}

final class InkStroke {
    nonisolated static let defaultWidth: CGFloat = 3.2
    static let widthPresets: [CGFloat] = [1.8, 3.2, 5.5, 9.0]
    let id: UUID
    let points: [CGPoint]
    let color: InkColor
    let width: CGFloat
    let path: CGPath
    let bounds: CGRect
    private var eraserTarget: (radius: CGFloat, path: CGPath)?

    init(draft: StrokeDraft, id: UUID = UUID()) {
        self.id = id
        points = draft.points
        color = draft.color
        width = draft.width
        path = draft.completedPath()
        bounds = path.boundingBoxOfPath.insetBy(dx: -width / 2, dy: -width / 2)
    }

    func transformed(translation: CGPoint = .zero, scale: CGFloat = 1, anchor: CGPoint = .zero) -> InkStroke {
        let newWidth = scale == 1 ? width : min(max(width * scale, 0.8), 40)
        let transformedPoints = points.map { point in
            CGPoint(
                x: anchor.x + (point.x - anchor.x) * scale + translation.x,
                y: anchor.y + (point.y - anchor.y) * scale + translation.y
            )
        }
        guard let first = transformedPoints.first else { return self }
        let draft = StrokeDraft(at: first, color: color, width: newWidth)
        for point in transformedPoints.dropFirst() {
            draft.append(point)
        }
        return InkStroke(draft: draft, id: id)
    }

    func intersectsEraser(from start: CGPoint, to end: CGPoint, radius: CGFloat) -> Bool {
        let sweep = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        ).insetBy(dx: -radius, dy: -radius)
        guard bounds.intersects(sweep) else { return false }

        let target: CGPath
        if let eraserTarget, eraserTarget.radius == radius {
            target = eraserTarget.path
        } else {
            target = path.copy(strokingWithWidth: width + 2 * radius, lineCap: .round, lineJoin: .round, miterLimit: 1)
            eraserTarget = (radius, target)
        }
        let steps = max(1, Int(ceil(hypot(end.x - start.x, end.y - start.y) / (radius / 4))))
        return (0...steps).contains { step in
            let t = CGFloat(step) / CGFloat(steps)
            return target.contains(CGPoint(
                x: start.x + t * (end.x - start.x),
                y: start.y + t * (end.y - start.y)
            ))
        }
    }
}

@Observable
final class CanvasSession {
    private enum Edit {
        case draw(InkStroke)
        case erase([(index: Int, stroke: InkStroke)])
        case transform([(index: Int, before: InkStroke, after: InkStroke)])
    }

    private(set) var strokes: [InkStroke]
    private(set) var revision = 0
    private var past: [Edit] = []
    private var future: [Edit] = []
    @ObservationIgnored var viewport: CanvasViewport
    @ObservationIgnored private var committedViewport: CanvasViewport
    @ObservationIgnored var didEdit: (() -> Void)?

    init(snapshot: DrawingSnapshot = DrawingSnapshot()) {
        viewport = snapshot.viewport
        committedViewport = snapshot.viewport
        strokes = Self.makeStrokes(from: snapshot)
    }

    private static func makeStrokes(from snapshot: DrawingSnapshot) -> [InkStroke] {
        snapshot.strokes.compactMap { encoded in
            guard let first = encoded.points.first else { return nil }
            let draft = StrokeDraft(at: first, color: encoded.color, width: encoded.width)
            for point in encoded.points.dropFirst() {
                draft.append(point)
            }
            return InkStroke(draft: draft)
        }
    }

    var snapshot: DrawingSnapshot {
        DrawingSnapshot(
            strokes: strokes.map { EncodedStroke(points: $0.points, color: $0.color, width: $0.width) },
            viewport: viewport
        )
    }

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    func updateViewport(_ newViewport: CanvasViewport) {
        viewport = newViewport
    }

    func commitViewport() {
        guard viewport != committedViewport else { return }
        committedViewport = viewport
        didEdit?()
    }

    func reload(from snapshot: DrawingSnapshot) {
        viewport = snapshot.viewport
        committedViewport = snapshot.viewport
        strokes = Self.makeStrokes(from: snapshot)
        past.removeAll()
        future.removeAll()
        revision += 1
    }

    func draw(_ stroke: InkStroke) {
        apply(.draw(stroke))
    }

    func erase(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let removed = strokes.enumerated().compactMap { index, stroke in
            ids.contains(stroke.id) ? (index, stroke) : nil
        }
        guard !removed.isEmpty else { return }
        apply(.erase(removed))
    }

    func transform(_ ids: Set<UUID>, translation: CGPoint = .zero, scale: CGFloat = 1, anchor: CGPoint = .zero) {
        guard !ids.isEmpty else { return }
        let changed = strokes.enumerated().compactMap { index, stroke -> (index: Int, before: InkStroke, after: InkStroke)? in
            guard ids.contains(stroke.id) else { return nil }
            let updated = stroke.transformed(translation: translation, scale: scale, anchor: anchor)
            return (index, stroke, updated)
        }
        guard !changed.isEmpty else { return }
        apply(.transform(changed))
    }

    func undo() {
        guard let edit = past.popLast() else { return }
        switch edit {
        case .draw:
            strokes.removeLast()
        case .erase(let removed):
            for (index, stroke) in removed {
                strokes.insert(stroke, at: index)
            }
        case .transform(let changed):
            for (index, before, _) in changed {
                strokes[index] = before
            }
        }
        future.append(edit)
        committedViewport = viewport
        revision += 1
        didEdit?()
    }

    func redo() {
        guard let edit = future.popLast() else { return }
        perform(edit)
    }

    private func apply(_ edit: Edit) {
        future.removeAll()
        perform(edit)
    }

    private func perform(_ edit: Edit) {
        switch edit {
        case .draw(let stroke):
            strokes.append(stroke)
        case .erase(let removed):
            let ids = Set(removed.map { $0.stroke.id })
            strokes.removeAll { ids.contains($0.id) }
        case .transform(let changed):
            for (index, _, after) in changed {
                strokes[index] = after
            }
        }
        past.append(edit)
        committedViewport = viewport
        revision += 1
        didEdit?()
    }
}
