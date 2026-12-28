import SwiftUI

/// All products in a folder and everything below it, or in the whole project.
struct ProductGrid: View {
    /// What the products are limited to.
    private struct Limits: Hashable { let search: String; let taskTypes: Set<String> }

    private static let top = "top"

    let store: ProjectStore
    let folderID: String?
    let search: String
    let layout: ProductLayout
    let feedLink: FeedLink
    let open: (Product) -> Void
    /// Opens a version from the feed.
    let openVersion: (Product, ReviewStart) -> Bool

    @Environment(Connection.self) private var connection
    @State private var list: ProductList
    @State private var isNew = true

    init(
        store: ProjectStore, folderID: String?, search: String, layout: ProductLayout, feedLink: FeedLink,
        open: @escaping (Product) -> Void, openVersion: @escaping (Product, ReviewStart) -> Bool
    ) {
        self.store = store
        self.folderID = folderID
        self.search = search
        self.layout = layout
        self.feedLink = feedLink
        self.open = open
        self.openVersion = openVersion
        _list = State(initialValue: store.products(in: folderID))
    }

    private var showsList: Bool { layout == .list }
    private var columns: [GridItem] { showsList ? [GridItem()] : ProductCard.columns }

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                if layout == .feed { feed(scroller) } else { grid }
            }
            // A new grid, like for a search, would close the pop-up where the types are chosen.
            .onChange(of: list.taskTypes) { scroller.scrollTo(Self.top, anchor: .top) }
        }
        // Start at the top again when the products of another search arrive, or in another layout.
        .id([list.query, layout.rawValue])
        .refreshable {
            async let news: Void = store.news.load(connection)
            await list.load(store, folderID: folderID, search: search, refresh: true)
            await news
        }
        // The badges are about versions that may not be on screen yet.
        .onChange(of: store.news.arrivals) {
            Task { await list.load(store, folderID: folderID, search: search, refresh: true, keepsRest: true) }
        }
        .overlay {
            if !list.loadedOnce {
                ProgressView()
            } else if list.products.isEmpty {
                if let error = list.error {
                    LoadFailure(message: error) {
                        await list.load(store, folderID: folderID, search: search, refresh: true)
                    }
                } else if !store.shownTaskTypes.isEmpty {
                    ContentUnavailableView {
                        Label("No Products", systemImage: "line.3.horizontal.decrease")
                    } description: {
                        Text("Nothing here comes from a task of the chosen types.")
                    } actions: {
                        Button("Show All Task Types") { store.shownTaskTypes = [] }
                    }
                } else if search.isEmpty {
                    ContentUnavailableView("No Products", systemImage: "shippingbox")
                } else {
                    ContentUnavailableView.search(text: search)
                }
            }
        }
        .task(id: Limits(search: search, taskTypes: store.shownTaskTypes)) {
            if isNew, list.loadedOnce, search.isEmpty {
                // Seen before. There may be something new since.
                isNew = false
                await list.load(store, folderID: folderID, search: search, refresh: true)
                return
            }
            isNew = false
            if list.loadedOnce, search != list.query {
                // Wait for a pause in typing.
                try? await Task.sleep(for: .milliseconds(300))
                if Task.isCancelled { return }
            }
            await list.load(store, folderID: folderID, search: search)
        }
    }

    private var grid: some View {
        LazyVGrid(columns: columns, spacing: showsList ? 0 : 12) {
            ForEach(list.products) { product in
                Button { open(product) } label: {
                    if showsList {
                        ProductRow(store: store, product: product)
                    } else {
                        ProductCard(store: store, product: product)
                    }
                }
                .buttonStyle(.plain)
                .playlistMenu(PlaylistItem(project: store.project, product: product))
                .task { await list.loadMore(store, folderID: folderID, after: product) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .id(Self.top)
        .settlesScroll()
    }

    private func feed(_ scroller: ScrollViewProxy) -> some View {
        FeedView(store: store, products: list.products, scroller: scroller, link: feedLink, open: openVersion) { product in
            await list.loadMore(store, folderID: folderID, after: product)
        }
        .id(Self.top)
        .settlesScroll()
    }
}

/// The ways to show the products.
enum ProductLayout: String {
    case feed, grid, list

    /// The feed, unless someone chose between the grid and the list when there were only those.
    static func initial(_ defaults: UserDefaults = .standard) -> ProductLayout {
        guard defaults.object(forKey: "showsList") != nil else { return .feed }
        return defaults.bool(forKey: "showsList") ? .list : .grid
    }

    var title: String {
        switch self {
        case .grid: "Grid"
        case .list: "List"
        case .feed: "Feed"
        }
    }

    /// After the last one, it starts over.
    var next: ProductLayout {
        switch self {
        case .feed: .grid
        case .grid: .list
        case .list: .feed
        }
    }

    var symbol: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .list: "list.bullet"
        case .feed: "rectangle.grid.1x2"
        }
    }
}

/// Goes to the next layout, which is the one it shows.
struct ProductLayoutButton: View {
    @Binding var layout: ProductLayout

    var body: some View {
        Button("Show as \(layout.next.title)", systemImage: layout.next.symbol) { layout = layout.next }
    }
}

/// Switches between cards and rows.
struct LayoutButton: View {
    @Binding var showsList: Bool

    var body: some View {
        Button(
            showsList ? "Show as Grid" : "Show as List", systemImage: showsList ? "square.grid.2x2" : "list.bullet"
        ) { showsList.toggle() }
    }
}

/// Same content as the web app's product card: product, folder, version and status.
struct ProductCard: View {
    static let columns = [GridItem(.adaptive(minimum: 104), spacing: 8, alignment: .top)]

    let store: ProjectStore
    let product: Product

    private var version: Product.Version { product.latestVersion }
    private var status: String { store.changedStatuses[version.id] ?? version.status }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { ProductThumbnail(store: store, product: product) }
                .clipShape(.rect(cornerRadius: 7))
                .overlay(alignment: .topTrailing) {
                    NewBadge(count: store.news.productCounts[product.id] ?? 0).offset(x: 6, y: -6)
                }

            VStack(alignment: .leading, spacing: 1) {
                Text(product.name).font(.caption).truncationMode(.middle)
                HStack(spacing: 4) {
                    Text(product.parents.last ?? "")
                    Spacer(minLength: 0)
                    Circle().fill(Color(hex: store.color(ofStatus: status)) ?? .secondary).frame(width: 6, height: 6)
                    // A long folder name gives way to the version.
                    Text(version.name).monospacedDigit().fixedSize()
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(status)
    }
}

/// A line of the list: thumbnail, product, status and version.
struct ProductRow: View {
    let store: ProjectStore
    let product: Product

    private var version: Product.Version { product.latestVersion }

    var body: some View {
        let status = store.changedStatuses[version.id] ?? version.status
        HStack(spacing: 10) {
            ProductThumbnail(store: store, product: product, playIconPadding: 2)
                .frame(width: 64, height: 36)
                .clipShape(.rect(cornerRadius: 5))
                .overlay(alignment: .topTrailing) {
                    NewBadge(count: store.news.productCounts[product.id] ?? 0).offset(x: 6, y: -4)
                }
            Text(product.name)
                .font(.footnote)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            VersionLabel(name: version.name, color: store.color(ofStatus: status))
        }
        .lineLimit(1)
        .padding(.vertical, 5)
        .overlay(alignment: .bottom) { VStack { Divider() }.padding(.leading, 74) }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(status)
    }
}

private struct ProductThumbnail: View {
    let store: ProjectStore
    let product: Product
    var playIconPadding: CGFloat = 4

    var body: some View {
        let version = product.latestVersion
        RemoteImage(
            url: store.client.versionThumbnailURL(
                project: store.project.name, versionID: version.id, updatedAt: version.updatedAt),
            maxPixels: 480
        ) {
            Image(systemName: Symbols.product(product.productType)).font(.title3).foregroundStyle(.tertiary)
        }
        .overlay(alignment: .bottomLeading) {
            if version.hasReviewables {
                Image(systemName: "play.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.white, .black.opacity(0.65))
                    .padding(playIconPadding)
                    .accessibilityLabel("Playable")
            }
        }
    }
}
