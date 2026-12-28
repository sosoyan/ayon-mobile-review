import SwiftUI
import UniformTypeIdentifiers

/// The versions of a product as a row of thumbnails, with the oldest on the left. The one in the middle is chosen.
/// Holding a thumbnail and dragging it changes the order.
struct VersionStrip: View {
    let versions: [ReviewVersion]
    let selection: String
    /// The size in the middle. The others are smaller.
    let size: CGSize
    /// The product a version belongs to, when they are not all from the same one.
    let product: ((ReviewVersion) -> Product)?
    let statusColor: (ReviewVersion) -> Color
    let thumbnailURL: (ReviewVersion) -> URL
    let playlistItem: (ReviewVersion) -> PlaylistItem
    /// Called when the menu of a thumbnail opens and closes.
    let held: (Bool) -> Void
    /// Called whenever someone moves another thumbnail to the middle.
    let moved: () -> Void
    /// Whether a version opens without a wait, and so can be shown while the row still moves.
    let isReady: (ReviewVersion) -> Bool
    /// Whether someone still has to look at a version.
    let isNew: (ReviewVersion) -> Bool
    let select: (String) -> Void
    /// Gets the IDs from left to right.
    let reorder: ([String]) -> Void

    static let thumbnailPixels = 480

    @Environment(Connection.self) private var connection
    @State private var centered: String?
    /// The thumbnail that is dragged, and the order while that lasts.
    @State private var dragged: String?
    @State private var lift = Lift()
    @State private var order: [String]?
    /// Which end of the row it is held at: -1 for the left one, 1 for the right one.
    @State private var edge = 0

    private nonisolated static let smallScale: CGFloat = 0.77
    private nonisolated static let spacing: CGFloat = 8
    private static let edgeWidth: CGFloat = 28
    private static let topMargin: CGFloat = 6

    private var cellWidth: CGFloat { size.width * Self.smallScale }
    /// With the text below the thumbnail.
    private var height: CGFloat { size.height + (product == nil ? 30 : 42) }

    init(
        versions: [ReviewVersion], selection: String, size: CGSize = CGSize(width: 88, height: 50),
        product: ((ReviewVersion) -> Product)?, statusColor: @escaping (ReviewVersion) -> Color,
        thumbnailURL: @escaping (ReviewVersion) -> URL, playlistItem: @escaping (ReviewVersion) -> PlaylistItem,
        held: @escaping (Bool) -> Void, moved: @escaping () -> Void,
        isReady: @escaping (ReviewVersion) -> Bool, isNew: @escaping (ReviewVersion) -> Bool, select: @escaping (String) -> Void,
        reorder: @escaping ([String]) -> Void
    ) {
        self.versions = versions
        self.selection = selection
        self.size = size
        self.product = product
        self.statusColor = statusColor
        self.thumbnailURL = thumbnailURL
        self.playlistItem = playlistItem
        self.held = held
        self.moved = moved
        self.isReady = isReady
        self.isNew = isNew
        self.select = select
        self.reorder = reorder
        _centered = State(initialValue: selection)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.horizontal) {
                LazyHStack(spacing: Self.spacing) {
                    ForEach(shown) { version in
                        draggable(version)
                    }
                }
                .scrollTargetLayout()
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("strip")).minX } action: { lift.rowStart = $0 }
            }
            .scrollIndicators(.hidden)
            // Otherwise the system scrolls as well when a thumbnail is held at an end, and much too fast.
            .scrollDisabled(dragged != nil)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $centered)
            // Thumbnails line up with the left margin, which puts them in the middle.
            .contentMargins(.horizontal, max((geometry.size.width - cellWidth) / 2, 0), for: .scrollContent)
            // Turning the phone changes the margins, and picked versions can change their order.
            // The row then starts over at the chosen version.
            .id([AnyHashable(geometry.size.width), AnyHashable(versions.map(\.id))])
        }
        .frame(height: height)
        .coordinateSpace(.named("strip"))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { lift.width = $0 }
        .onDrop(of: [.plainText], delegate: Drop(moved: drag, exited: leave, dropped: drop))
        .task(id: edge) {
            // Carries it along, one place at a time, once it has been there for a moment.
            guard edge != 0 else { return }
            var wait = 0.3
            while (try? await Task.sleep(for: .seconds(wait))) != nil {
                shift(by: edge)
                // Lets go of the row only after it has scrolled, or it can jump back to its start.
                try? await Task.sleep(for: .seconds(0.3))
                if dragged != nil { centered = nil }
                wait = 0.1
            }
        }
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 20)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 20)
            }
        }
        // Waits until the row rests, so versions on the way are not loaded.
        .task(id: centered) {
            guard dragged == nil, let centered, centered != selection, let version = versions.first(where: { $0.id == centered }),
                  (try? await Task.sleep(for: .seconds(isReady(version) ? 0.03 : 0.15))) != nil else { return }
            select(centered)
        }
        .onChange(of: selection) { if dragged == nil, centered != selection { withAnimation(.snappy) { centered = selection } } }
        .onChange(of: versions.map(\.id)) { if dragged == nil { recenter() } }
        .onChange(of: centered) { if dragged == nil, let centered, centered != selection { moved() } }
    }

    /// From left to right. They come newest first.
    private var shown: [ReviewVersion] {
        guard let order else { return versions.reversed() }
        let known = Dictionary(versions.map { ($0.id, $0) }) { $1 }
        return order.compactMap { known[$0] }
    }

    private func draggable(_ version: ReviewVersion) -> some View {
        thumbnail(version)
            .opacity(version.id == dragged ? 0.3 : 1)
            .onDrag {
                // Nothing changes on screen yet, because that would break the menu that opens when it isn't moved.
                lift.version = version.id
                let item = NSItemProvider()
                item.registerObject("" as NSString, visibility: .ownProcess)
                return item
            } preview: {
                RemoteImage(url: thumbnailURL(version), maxPixels: Self.thumbnailPixels) {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
                .frame(width: size.width, height: size.height)
                .clipShape(.rect(cornerRadius: 9))
                .contentShape(.dragPreview, .rect(cornerRadius: 9))
                // A preview does not get it from the view it belongs to.
                .environment(connection)
            }
            // Makes room for the larger one in the middle. Out here, so a picked up thumbnail is not cut off.
            .visualEffect { [size, cellWidth] content, geometry in
                content.offset(x: Self.distance(geometry, cellWidth) * (size.width - cellWidth) / 2)
            }
    }

    /// Puts the thumbnail where the finger is. One target for the whole row, because the thumbnails move meanwhile.
    private func drag(to x: CGFloat) {
        guard let version = lift.version else { return }
        lift.isInside = true
        lift.lastMove = .now
        if dragged == nil {
            order = shown.map(\.id)
            dragged = version
            // Otherwise the row would scroll along with the one in the middle.
            centered = nil
            held(true)
            finishWhenStill()
        }
        edge = x < Self.edgeWidth ? -1 : x > lift.width - Self.edgeWidth ? 1 : 0
        if edge == 0 { move(to: Int(((x - lift.rowStart) / (cellWidth + Self.spacing)).rounded(.down))) }
    }

    private func move(to index: Int) {
        guard let dragged, var order, let from = order.firstIndex(of: dragged) else { return }
        let to = min(max(index, 0), order.count - 1)
        guard from != to else { return }
        order.remove(at: from)
        order.insert(dragged, at: to)
        withAnimation(.snappy) { self.order = order }
    }

    /// Scrolls by one thumbnail and takes the dragged one along.
    private func shift(by step: Int) {
        guard let dragged, let index = order?.firstIndex(of: dragged) else { return }
        move(to: index + step)
        guard let order else { return }
        let middle = Int(((lift.width / 2 - lift.rowStart) / (cellWidth + Self.spacing)).rounded(.down)) + step
        guard order.indices.contains(middle) else { return }
        withAnimation(.easeInOut(duration: 0.25)) { centered = order[middle] }
    }

    /// Nothing tells when a drag ends outside the row, so the thumbnail stays where it was last.
    /// It is picked up again when the finger comes back.
    private func leave() {
        edge = 0
        lift.isInside = false
        Task {
            try? await Task.sleep(for: .seconds(0.5))
            if !lift.isInside { finishDrag() }
        }
    }

    /// A drag now and then ends without a drop or an exit. While it lasts, its place is reported all the time,
    /// also when the finger rests, so it is over when nothing has come for a while.
    private func finishWhenStill() {
        Task {
            while dragged != nil {
                try? await Task.sleep(for: .seconds(0.5))
                if lift.lastMove.duration(to: .now) > .seconds(1.5) { finishDrag() }
            }
        }
    }

    private func drop() {
        lift.version = nil
        lift.isInside = false
        finishDrag()
    }

    private func finishDrag() {
        guard let order else { return }
        edge = 0
        held(false)
        if order != versions.reversed().map(\.id) { reorder(order) }
        self.order = nil
        dragged = nil
        recenter()
    }

    /// Goes back to the chosen version, once the row has its new order.
    private func recenter() {
        centered = nil
        Task {
            try? await Task.sleep(for: .seconds(0.05))
            if dragged == nil, centered == nil { centered = selection }
        }
    }

    private func thumbnail(_ version: ReviewVersion) -> some View {
        let isCentered = version.id == (dragged == nil ? centered ?? selection : selection)
        let (size, cellWidth) = (size, cellWidth)
        return Button {
            withAnimation(.snappy) { centered = version.id }
            select(version.id)
        } label: {
            VStack(spacing: 5) {
                RemoteImage(url: thumbnailURL(version), maxPixels: Self.thumbnailPixels) {
                    Image(systemName: version.viewable.isEmpty ? "eye.slash" : "photo").foregroundStyle(.secondary)
                }
                .frame(width: size.width, height: size.height)
                .clipShape(.rect(cornerRadius: 9))
                .overlay {
                    if isCentered {
                        RoundedRectangle(cornerRadius: 12).strokeBorder(.tint, lineWidth: 2).padding(-4)
                    }
                }
                .overlay(alignment: .topTrailing) { if isNew(version) { NewDot().scaleEffect(1.3).offset(x: 2, y: -2) } }
                .visualEffect { content, geometry in
                    let closeness = 1 - abs(Self.distance(geometry, cellWidth))
                    return content.scaleEffect(Self.smallScale + (1 - Self.smallScale) * closeness, anchor: .bottom)
                }
                caption(version)
                    .fontWeight(isCentered ? .bold : .regular)
                    .foregroundStyle(isCentered ? AnyShapeStyle(.tint) : AnyShapeStyle(.white.opacity(0.7)))
                    .lineLimit(1)
            }
            .padding(.top, Self.topMargin)
            .frame(width: cellWidth, height: height, alignment: .top)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contentShape(
            [.contextMenuPreview, .dragPreview],
            PictureShape(size: size, scale: version.id == centered ? 1 : Self.smallScale, top: Self.topMargin))
        .playlistMenu(playlistItem(version), held: held)
        .accessibilityLabel(
            [product?(version).name, product?(version).parents.last, "Version \(version.name)"].compactMap(\.self)
                .joined(separator: ", "))
        .accessibilityValue(isNew(version) ? "\(version.status), new" : version.status)
        .accessibilityHint(version.viewable.isEmpty ? "No reviewables" : "")
        .accessibilityAddTraits(isCentered ? .isSelected : [])
    }

    /// The version, and for versions of different products also their product and folder, like on the Products page.
    @ViewBuilder
    private func caption(_ version: ReviewVersion) -> some View {
        let number = HStack(spacing: 4) {
            Circle().fill(statusColor(version)).frame(width: 6, height: 6)
            Text(version.name).monospacedDigit()
        }
        if let product = product?(version) {
            VStack(spacing: 1) {
                Text(product.name).font(.caption2).truncationMode(.middle)
                HStack(spacing: 5) {
                    Text(product.parents.last ?? "")
                    // A long folder name gives way to the version.
                    number.fixedSize()
                }
                .font(.system(size: 9))
            }
        } else {
            number.font(.caption2)
        }
    }

    /// How far a thumbnail is from the middle, from -1 to 1. Its neighbors and everything beyond them are at 1.
    private nonisolated static func distance(_ geometry: GeometryProxy, _ cellWidth: CGFloat) -> CGFloat {
        guard let visible = geometry.bounds(of: .scrollView(axis: .horizontal)) else { return 0 }
        return min(max((geometry.size.width / 2 - visible.midX) / (cellWidth + spacing), -1), 1)
    }
}

/// The outline of the picture in a thumbnail, which can be wider than its place in the row.
private struct PictureShape: Shape {
    let size: CGSize
    let scale: CGFloat
    let top: CGFloat

    nonisolated func path(in rect: CGRect) -> Path {
        let (width, height) = (size.width * scale, size.height * scale)
        return Path(
            roundedRect: CGRect(x: rect.midX - width / 2, y: top + size.height - height, width: width, height: height),
            cornerRadius: 9 * scale)
    }
}

/// The thumbnail that was picked up last. Not observed, so the row stays as it is.
private final class Lift {
    /// When the place of the drag was last reported.
    var lastMove = ContinuousClock.now
    var version: String?
    /// Whether the finger is over the row.
    var isInside = false
    /// Where the first thumbnail starts, and how wide the row is on screen.
    var rowStart: CGFloat = 0
    var width: CGFloat = 0
}

private struct Drop: DropDelegate {
    let moved: (CGFloat) -> Void
    let exited: () -> Void
    let dropped: () -> Void

    func dropEntered(info: DropInfo) { moved(info.location.x) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        moved(info.location.x)
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) { exited() }
    func performDrop(info: DropInfo) -> Bool {
        dropped()
        return true
    }
}
