import SwiftUI

/// A frame to draw on.
struct OpenDrawing: Identifiable {
    let id = UUID()
    let store: ProjectStore
    let versionID: String
    /// Counts from 0. Missing for images.
    let frame: Int?
    /// The name of the product and version.
    let title: String
    /// The drawing to go on with.
    let draft: DraftDrawing?
    let load: () async throws -> UIImage?

    var fileName: String {
        let name = title.split(separator: " ").joined(separator: "_")
        return frame.map { "\(name)_frame\($0 + 1)" } ?? name
    }
}

/// Draws on one frame, over the whole screen.
struct DrawingView: View {
    let open: OpenDrawing
    /// Gets nil when nothing is left of the drawing.
    let done: (DraftDrawing?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var picture: UIImage?
    @State private var history: StrokeHistory
    @State private var tool = Tool.pen
    @State private var isZoomed = false
    @State private var isSaving = false
    @State private var asksToDiscard = false
    @State private var error: String?
    @AppStorage("drawingColor") private var color = Self.colors[0].rgb
    @AppStorage("drawingWidth") private var width = 0.012

    enum Tool: CaseIterable {
        case pen, arrow, oval, eraser

        var title: String {
            switch self {
            case .pen: "Pen"
            case .arrow: "Arrow"
            case .oval: "Circle"
            case .eraser: "Eraser"
            }
        }

        var symbol: String {
            switch self {
            case .pen: "pencil.tip"
            case .arrow: "arrow.up.right"
            case .oval: "circle"
            case .eraser: "eraser"
            }
        }

        var shape: Stroke.Shape? {
            switch self {
            case .pen: .line
            case .arrow: .arrow
            case .oval: .oval
            case .eraser: nil
            }
        }
    }

    private static let colors: [(name: String, rgb: Int)] = [
        ("Red", 0xFF453A), ("Yellow", 0xFFD60A), ("Green", 0x30D158), ("Blue", 0x0A84FF), ("White", 0xFFFFFF),
    ]
    private static let widths = 0.004...0.03
    private static let headerHeight: CGFloat = 60

    init(open: OpenDrawing, done: @escaping (DraftDrawing?) -> Void) {
        self.open = open
        self.done = done
        _history = State(initialValue: StrokeHistory(open.draft?.strokes ?? []))
    }

    private var isLandscape: Bool { verticalSizeClass == .compact }

    var body: some View {
        GeometryReader { geometry in
            let height = isLandscape ? geometry.size.height + geometry.safeAreaInsets.bottom : geometry.size.width * 9 / 16
            ZStack(alignment: .top) {
                canvas(height: height)
                    .padding(.top, isLandscape ? 0 : Self.headerHeight)
                    .ignoresSafeArea(edges: isLandscape ? .all : .bottom)
                VStack(spacing: 10) {
                    header.frame(height: Self.headerHeight)
                    // The picture needs the space when it is zoomed in.
                    if isLandscape || isZoomed { Spacer(minLength: 0) } else { Color.clear.frame(height: height + 4).allowsHitTesting(false) }
                    tools
                    if !isLandscape, !isZoomed {
                        Text("Draw with one finger. Use two to zoom and move.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.bottom, 8)
            }
        }
        .background(.black)
        .statusBarHidden(isLandscape)
        .persistentSystemOverlays(isLandscape ? .hidden : .automatic)
        .defersSystemGestures(on: .all)
        .task {
            guard picture == nil else { return }
            do {
                picture = try await open.load()
                if picture == nil { error = "The iPhone cannot show this picture." }
            } catch {
                if !error.isCancellation { self.error = error.localizedDescription }
            }
        }
        .alert("Could Not Draw", isPresented: Binding { error != nil } set: { if !$0 { error = nil } }) {
            Button("OK") { if picture == nil { dismiss() } }
        } message: {
            Text(error ?? "")
        }
    }

    @ViewBuilder
    private func canvas(height: CGFloat) -> some View {
        if let picture {
            DrawingCanvas(
                picture: picture, strokes: history.strokes, shape: tool.shape, color: color, width: width, fittedHeight: height,
                isZoomed: $isZoomed, add: { history.add($0) }, erase: { history.erase($0) }
            )
            .accessibilityElement()
            .accessibilityLabel("Drawing")
            .accessibilityAddTraits(.allowsDirectInteraction)
        } else {
            ProgressView().frame(maxWidth: .infinity).frame(height: height).frame(maxHeight: .infinity, alignment: .top)
        }
    }

    // MARK: Header

    private var header: some View {
        ZStack {
            if !isLandscape {
                VStack(spacing: 0) {
                    Text(open.frame.map { "Frame \($0 + 1)" } ?? "Drawing").font(.subheadline.bold())
                    Text(open.title).font(.caption2).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .padding(.horizontal, 100)
            }
            HStack {
                Button("Cancel") {
                    if history.canUndo { asksToDiscard = true } else { dismiss() }
                }
                .modifier(HeaderButton(tint: nil))
                .confirmationDialog("Discard the changes to this drawing?", isPresented: $asksToDiscard, titleVisibility: .visible) {
                    Button("Discard", role: .destructive) { dismiss() }
                }
                Spacer()
                Button(action: save) {
                    if isSaving { ProgressView() } else { Text("Done").bold() }
                }
                .modifier(HeaderButton(tint: .accentColor.opacity(0.7)))
                .disabled(isSaving || picture == nil)
            }
        }
        .padding(.horizontal, 16)
    }

    private struct HeaderButton: ViewModifier {
        let tint: Color?

        func body(content: Content) -> some View {
            content
                .buttonStyle(.plain)
                .font(.subheadline)
                .padding(.horizontal, 16)
                .frame(minWidth: 70, minHeight: 40)
                .glass(.capsule, tint: tint, isInteractive: true)
                .contentShape(.capsule)
        }
    }

    private func save() {
        guard let picture else { return }
        guard !history.strokes.isEmpty else {
            done(nil)
            dismiss()
            return
        }
        // Nothing changed.
        guard history.canUndo || open.draft == nil else {
            dismiss()
            return
        }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                done(try await DraftDrawing.make(history.strokes, on: picture, frame: open.frame ?? 0, name: open.fileName))
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    // MARK: Tools

    @ViewBuilder
    private var tools: some View {
        if isLandscape {
            HStack(spacing: 6) {
                toolButtons
                separator
                colorButtons
                separator
                widthSlider.frame(width: 90)
                separator
                historyButtons
            }
            .padding(.horizontal, 8)
            .frame(height: 54)
            .clearGlass(.capsule)
        } else {
            VStack(spacing: 12) {
                HStack(spacing: 0) {
                    toolButtons.frame(maxWidth: .infinity)
                    separator
                    historyButtons.frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 8)
                .frame(height: 56)
                .clearGlass(.capsule)
                HStack(spacing: 6) {
                    colorButtons
                    separator.padding(.horizontal, 4)
                    widthSlider
                }
                .padding(.leading, 10)
                .padding(.trailing, 20)
                .frame(height: 56)
                .clearGlass(.capsule)
            }
            .padding(.horizontal, 16)
        }
    }

    private var separator: some View { Rectangle().fill(.white.opacity(0.2)).frame(width: 1, height: 26) }

    private var toolButtons: some View {
        ForEach(Tool.allCases, id: \.self) { item in
            Button { tool = item } label: {
                Image(systemName: item.symbol)
                    .font(.body.weight(.medium))
                    .foregroundStyle(tool == item ? .black : .white)
                    .frame(width: 42, height: 42)
                    .background(tool == item ? Color.accentColor : .clear, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.title)
            .accessibilityAddTraits(tool == item ? .isSelected : [])
        }
    }

    @ViewBuilder
    private var historyButtons: some View {
        historyButton("Undo", "arrow.uturn.backward", isEnabled: history.canUndo) { history.undo() }
        historyButton("Redo", "arrow.uturn.forward", isEnabled: history.canRedo) { history.redo() }
    }

    private func historyButton(_ title: String, _ symbol: String, isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.medium)).frame(width: 42, height: 42).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isEnabled ? .white : .white.opacity(0.3))
        .disabled(!isEnabled)
        .accessibilityLabel(title)
    }

    private var colorButtons: some View {
        ForEach(Self.colors, id: \.rgb) { item in
            Button {
                color = item.rgb
                if tool == .eraser { tool = .pen }
            } label: {
                Circle()
                    .fill(Color(uiColor: UIColor(rgb: item.rgb)))
                    .frame(width: 26, height: 26)
                    .overlay { if color == item.rgb { Circle().stroke(.white, lineWidth: 2).padding(-4) } }
                    .frame(width: 38, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.name)
            .accessibilityAddTraits(color == item.rgb ? .isSelected : [])
        }
    }

    private var widthSlider: some View {
        Slider(value: $width, in: Self.widths)
            .controlSize(.small)
            .accessibilityLabel("Line Width")
    }
}

/// The picture with the strokes on it. One finger draws, and two zoom and move.
private struct DrawingCanvas: UIViewRepresentable {
    let picture: UIImage
    let strokes: [Stroke]
    /// Nil erases.
    let shape: Stroke.Shape?
    let color: Int
    let width: CGFloat
    let fittedHeight: CGFloat
    @Binding var isZoomed: Bool
    let add: (Stroke) -> Void
    let erase: (Stroke.ID) -> Void

    func makeCoordinator() -> StrokesView { StrokesView() }

    func makeUIView(context: Context) -> ZoomView {
        let view = ZoomView()
        view.drawsWithOneFinger()
        let page = UIImageView(image: picture)
        page.isUserInteractionEnabled = true
        let strokes = context.coordinator
        strokes.frame = page.bounds
        strokes.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        page.addSubview(strokes)
        view.show(page, next: nil)
        view.mediaSize = picture.size
        view.onScale = { strokes.zoomScale = $0 }
        return view
    }

    func updateUIView(_ view: ZoomView, context: Context) {
        view.onZoom = { zoomed in if isZoomed != zoomed { withAnimation(.snappy) { isZoomed = zoomed } } }
        view.fittedHeight = fittedHeight
        let canvas = context.coordinator
        canvas.start = { point in shape.map { Stroke(shape: $0, color: color, width: width, start: point) } }
        (canvas.add, canvas.erase) = (add, erase)
        canvas.strokes = strokes
    }
}

/// Shows the strokes and turns the touches of one finger into new ones.
final class StrokesView: UIView {
    /// Returns a new stroke, or nil to erase.
    var start: (CGPoint) -> Stroke? = { _ in nil }
    var add: (Stroke) -> Void = { _ in }
    var erase: (Stroke.ID) -> Void = { _ in }

    var strokes: [Stroke] = [] { didSet { if strokes != oldValue { redraw() } } }
    /// Keeps the lines sharp when they are zoomed in.
    var zoomScale: CGFloat = 1 { didSet { if zoomScale != oldValue { redraw() } } }

    private var current: Stroke?
    private var layers: [Stroke.ID: CAShapeLayer] = [:]
    private var drawnSize = CGSize.zero

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != drawnSize { redraw() }
    }

    private func redraw() {
        drawnSize = bounds.size
        let all = strokes + (current.map { [$0] } ?? [])
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, layer) in layers where !all.contains(where: { $0.id == id }) {
            layer.removeFromSuperlayer()
            layers[id] = nil
        }
        for (index, stroke) in all.enumerated() {
            let layer = layers[stroke.id] ?? CAShapeLayer()
            layers[stroke.id] = layer
            draw(stroke, in: layer)
            layer.zPosition = CGFloat(index)
            if layer.superlayer == nil { self.layer.addSublayer(layer) }
        }
        CATransaction.commit()
    }

    private func draw(_ stroke: Stroke, in layer: CAShapeLayer) {
        layer.frame = bounds
        layer.contentsScale = max(traitCollection.displayScale, 1) * max(zoomScale, 1)
        layer.fillColor = nil
        layer.strokeColor = UIColor(rgb: stroke.color).cgColor
        layer.lineWidth = stroke.lineWidth(in: bounds.size)
        (layer.lineCap, layer.lineJoin) = (.round, .round)
        layer.path = stroke.path(in: bounds.size)
    }

    // MARK: Touches

    private func position(_ touch: UITouch) -> CGPoint {
        let point = touch.preciseLocation(in: self)
        return CGPoint(
            x: min(max(point.x / max(bounds.width, 1), 0), 1), y: min(max(point.y / max(bounds.height, 1), 0), 1))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard current == nil, let touch = touches.first else { return }
        current = start(position(touch))
        if current == nil { erase(at: touch) } else { redraw() }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        guard current != nil else {
            erase(at: touch)
            return
        }
        for touch in event?.coalescedTouches(for: touch) ?? [touch] { current?.add(position(touch)) }
        redraw()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let stroke = current else { return }
        current = nil
        if stroke.isVisible { add(stroke) } else { redraw() }
    }

    /// Also when a second finger comes, which zooms.
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        current = nil
        redraw()
    }

    private func erase(at touch: UITouch) {
        // The one on top first.
        let reach = 12 / max(zoomScale, 1)
        let point = touch.location(in: self)
        if let hit = strokes.last(where: { $0.isHit(at: point, in: bounds.size, reach: reach) }) { erase(hit.id) }
    }
}

/// Says whose drawings are on the picture, and hides all of them.
struct DrawingBadge: View {
    let drawings: FrameDrawings
    @Binding var isHidden: Bool

    var body: some View {
        if !drawings.visible.isEmpty {
            HStack {
                if let author { name(author) }
                Spacer()
                Button { isHidden.toggle() } label: {
                    Image(systemName: isHidden ? "eye.slash" : "eye")
                        .font(.footnote)
                        .frame(width: 36, height: 28)
                        .background(.black.opacity(0.6), in: .capsule)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isHidden ? "Show Drawings" : "Hide Drawings")
            }
            .foregroundStyle(.white)
            .padding(.leading, 10)
            .padding(.trailing, 6)
        }
    }

    private var authors: [Comment.Author] {
        var known: Set<String> = []
        return drawings.visible.compactMap(\.author).filter { known.insert($0.name).inserted }
    }

    private var author: Comment.Author? { authors.first }

    private func name(_ author: Comment.Author) -> some View {
        HStack(spacing: 6) {
            Avatar(user: author.name, fullName: author.attrib?.fullName, size: 20)
            Text((author.attrib?.fullName).nonEmpty ?? author.name).lineLimit(1)
            if authors.count > 1 { Text("+\(authors.count - 1)") }
        }
        .font(.caption.weight(.medium))
        .padding(.leading, 4)
        .padding(.trailing, 11)
        .frame(height: 28)
        .background(.black.opacity(0.6), in: .capsule)
        .allowsHitTesting(false)
    }
}
