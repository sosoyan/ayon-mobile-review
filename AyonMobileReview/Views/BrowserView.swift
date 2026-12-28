import SwiftUI

struct ProductRoute: Hashable {
    let project: Project
    let product: Product
    /// The version to open, when a notification is about one.
    var version: String?
    /// Different for every notification, so one about the version on screen loads it again.
    var visit = 0
    var start = ReviewStart.page
}

/// The lists, tasks and products of a project, with a side menu to go to any other, the playlist, and a page to publish.
struct BrowserView: View {
    let connection: Connection

    private enum Page { case tasks, lists, products, playlist, publish }

    @Environment(\.scenePhase) private var scenePhase
    // The app opens where it was left.
    @AppStorage("lastProject") private var projectName = ""
    @AppStorage("lastFolder") private var folderID = ""
    @AppStorage("productLayout") private var layout = ProductLayout.initial()
    /// The same for the versions in the lists.
    @AppStorage("showsListInLists") private var showsListInLists = false
    @State private var projects: [Project]?
    @State private var error: String?
    @State private var page = Page.products
    @State private var showsSettings = false
    @State private var showsNews = false
    @State private var search = ""
    /// Whether the field to type a search in is open.
    @State private var isSearching = false
    @State private var path: [ProductRoute] = []
    @State private var listSearch = ""
    @State private var listPath: [ProductRoute] = []
    @State private var publisher = Publisher()
    @State private var publishPath: [ProductRoute] = []
    /// Changes when the products have to be loaded again.
    @State private var visit = 0
    @State private var isMenuOpen = false
    @State private var feedLink = FeedLink()
    @State private var isSwiping = false
    /// The width the open folders need in the menu.
    @State private var foldersWidth: CGFloat = 0
    /// How far a finger has moved the menu.
    @GestureState(resetTransaction: Transaction(animation: .snappy)) private var drag: CGFloat?

    private var notifications: Notifications { .shared }
    private var store: ProjectStore? {
        projects?.first { $0.name == projectName }.map(connection.store)
    }
    /// The folder whose products are on screen. A search covers the whole project.
    private var folder: Folder? { search.isEmpty ? store?.tree?.folder(folderID) : nil }

    var body: some View {
        GeometryReader { geometry in
            let widest = min(geometry.size.width * 0.82, 320)
            // Narrow, unless deep folders or long names need more.
            let width = min(max(widest * 0.7, foldersWidth), widest)
            let shown = min(max((isMenuOpen ? width : 0) + (drag ?? 0), 0), width)
            let margin: CGFloat = 8
            ZStack(alignment: .leading) {
                pages(menuWidth: width)
                    .accessibilityHidden(isMenuOpen)
                Color.black.opacity(0.2 * shown / width)
                    .ignoresSafeArea()
                    .allowsHitTesting(isMenuOpen)
                    .onTapGesture { setMenu(open: false) }
                    .gesture(swipe(menuWidth: width))
                    .accessibilityHidden(true)
                SideMenu(
                    connection: connection, projects: projects ?? [], store: store, folderID: folderID,
                    isOpen: isMenuOpen, isSwiping: isSwiping, select: select, searchProducts: searchProducts,
                    openNews: { showsNews = true }, openSettings: { showsSettings = true }
                )
                .frame(width: width)
                .clipShape(.rect(cornerRadius: 34))
                .glass(.rect(cornerRadius: 34))
                .contentShape(.rect(cornerRadius: 34))
                .simultaneousGesture(swipe(menuWidth: width))
                .padding(.leading, margin)
                .padding(.top, geometry.safeAreaInsets.top == 0 ? margin : 0)
                // Reaches down to the home indicator.
                .padding(.bottom, geometry.safeAreaInsets.bottom > 20 ? -14 : margin)
                .offset(x: (shown / width - 1) * (width + margin + geometry.safeAreaInsets.leading + 10))
                // Out of sight, the glass costs nothing.
                .opacity(shown == 0 ? 0 : 1)
                .accessibilityHidden(!isMenuOpen)
                .accessibilityAction(.escape) { setMenu(open: false) }
            }
        }
        // Here instead of on the thumbnails, which come and go.
        .sheet(item: Binding { connection.listing } set: { connection.listing = $0 }) { item in
            AddToListView(item: item, store: connection.store(for: item.project))
                .environment(connection)
        }
        .sheet(isPresented: $showsSettings) { SettingsView(connection: connection).environment(connection) }
        .sheet(isPresented: $showsNews) {
            if let store {
                NotificationsView(store: store) { item in
                    showsNews = false
                    show(item, in: store)
                }
                .environment(connection)
            }
        }
        .environment(connection)
        .task { if projects == nil { await load() } }
        // Whenever something may have changed: another project, coming back to the app, and a notification.
        .task(id: [store?.project.name ?? "", "\(scenePhase == .active)", "\(notifications.arrivals)"]) {
            if scenePhase == .active { await store?.news.load(connection) }
        }
        // Not only at launch, because the addon may be installed or updated while the app is in the background.
        .onChange(of: scenePhase, initial: true) {
            if scenePhase == .active { Task { await notifications.start(connection.client) } }
        }
        .onChange(of: store?.rows, initial: true) {
            withAnimation(.snappy) { foldersWidth = SideMenu.width(fitting: store?.rows ?? []) }
        }
        .task(id: notifications.link) { await openLink() }
        .onChange(of: drag != nil) {
            if drag != nil {
                isSwiping = true
            } else {
                // Lifting the finger over a product or folder must not open it.
                Task {
                    try? await Task.sleep(for: .milliseconds(100))
                    isSwiping = drag != nil
                }
            }
        }
    }

    private func pages(menuWidth: CGFloat) -> some View {
        TabView(selection: $page) {
            tasks(menuWidth: menuWidth)
                .tabItem { Label("Tasks", systemImage: "checklist") }
                .badge(store?.news.changedTasks.count ?? 0)
                .tag(Page.tasks)
            lists(menuWidth: menuWidth)
                .tabItem { Label("Lists", systemImage: "list.bullet.rectangle.portrait") }
                .tag(Page.lists)
            products(menuWidth: menuWidth)
                .tabItem { Label("Products", systemImage: "square.grid.2x2") }
                .badge(store?.news.productCounts.count ?? 0)
                .tag(Page.products)
            PlaylistView(connection: connection)
                .tabItem { Label("Playlist", systemImage: "play.square.stack") }
                .badge(connection.playlist.items.count)
                .tag(Page.playlist)
            publish(menuWidth: menuWidth)
                .tabItem { Label("Publish", systemImage: "square.and.arrow.up") }
                .tag(Page.publish)
        }
        .sensoryFeedback(.success, trigger: connection.playlist.items.count) { $1 > $0 }
        .accessibilityHidden(isSearching)
        .overlay {
            if isSearching {
                SearchPanel(
                    text: page == .lists ? $listSearch : $search,
                    prompt: page == .lists ? "Search lists" : "Search \(store?.project.title ?? "")", close: closeSearch
                )
                .transition(.opacity)
            }
        }
        // A notification opens a product.
        .onChange(of: notifications.link) { closeSearch() }
    }

    private func openSearch() { withAnimation(.snappy) { isSearching = true } }
    private func closeSearch() { withAnimation(.snappy) { isSearching = false } }

    private func products(menuWidth: CGFloat) -> some View {
        NavigationStack(path: $path) {
            root(menuWidth: menuWidth, filtersTaskTypes: true) { store in
                ProductGrid(
                    store: store, folderID: folderID.isEmpty ? nil : folderID, search: search, layout: layout, feedLink: feedLink
                ) { product in
                    if !isSwiping { path.append(ProductRoute(project: store.project, product: product)) }
                } openVersion: { product, start in
                    guard !isSwiping else { return false }
                    path.append(ProductRoute(
                        project: store.project, product: product, version: product.latestVersion.id, start: start))
                    return true
                }
                .id("\(projectName)/\(folderID)/\(visit)")
            }
            .toolbar {
                title(
                    search.isEmpty ? folder?.title ?? store?.project.title ?? "Ayon" : "“\(search)”",
                    subtitle: folder != nil || !search.isEmpty ? store?.project.title : nil)
                if store != nil {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        SearchButton(text: search, open: openSearch)
                        ProductLayoutButton(layout: $layout)
                    }
                }
            }
        }
    }

    private func tasks(menuWidth: CGFloat) -> some View {
        NavigationStack {
            root(menuWidth: menuWidth) { store in
                TasksView(
                    store: store, folder: store.tree?.folder(folderID), folderID: folderID.isEmpty ? nil : folderID,
                    isSwiping: isSwiping, openNews: { showsNews = true }
                )
                .id("\(projectName)/\(folderID)")
            }
            .toolbar {
                let folder = store?.tree?.folder(folderID)
                title(folder?.title ?? store?.project.title ?? "Tasks", subtitle: folder != nil ? store?.project.title : nil)
            }
        }
    }

    private func lists(menuWidth: CGFloat) -> some View {
        NavigationStack(path: $listPath) {
            root(menuWidth: menuWidth) { store in
                ListsView(
                    store: store, search: listSearch, showsList: showsListInLists, isSwiping: isSwiping
                ) { product in
                    listPath.append(ProductRoute(
                        project: store.project, product: product, version: product.latestVersion.id))
                }
                .id(projectName)
            }
            .toolbar {
                title(listSearch.isEmpty ? "Lists" : "“\(listSearch)”", subtitle: store?.project.title)
                if store != nil {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        SearchButton(text: listSearch, open: openSearch)
                        LayoutButton(showsList: $showsListInLists)
                    }
                }
            }
        }
    }

    private func publish(menuWidth: CGFloat) -> some View {
        NavigationStack(path: $publishPath) {
            root(menuWidth: menuWidth) { store in
                PublishView(
                    store: store, folder: store.tree?.folder(folderID), publisher: publisher, isSwiping: isSwiping,
                    openMenu: { setMenu(open: true) },
                    open: { publishPath.append($0) },
                    published: { visit += 1 })
            }
            .toolbar { title("Publish", subtitle: store?.project.title) }
        }
    }

    /// What the pages of a project have in common.
    private func root(
        menuWidth: CGFloat, filtersTaskTypes: Bool = false, @ViewBuilder content: (ProjectStore) -> some View
    ) -> some View {
        Group {
            if let store {
                content(store).task(id: projectName) { await loadFolders(store) }
            } else if let error, projects == nil {
                LoadFailure(message: error) { await load() }
            } else if projects == nil {
                ProgressView()
            } else {
                ContentUnavailableView("Choose a Project", systemImage: "sidebar.left")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .simultaneousGesture(swipe(menuWidth: menuWidth))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Menu", systemImage: "sidebar.left") { setMenu(open: true) }
            }
            if filtersTaskTypes, let store {
                ToolbarItem(placement: .topBarLeading) { TaskTypeButton(store: store) }
            }
        }
        .navigationDestination(for: ProductRoute.self) { route in
            ReviewView(
                store: connection.store(for: route.project), product: route.product, openVersion: route.version,
                start: route.start
            )
            // Start over when a notification replaces the product or version on screen.
            .id(route)
        }
    }

    private func title(_ title: String, subtitle: String?) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 0) {
                Text(title).font(.subheadline.bold())
                if let subtitle { Text(subtitle).font(.caption2).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
        }
    }

    // MARK: Side menu

    /// Opens the menu from anywhere on the products, and closes it from anywhere.
    private func swipe(menuWidth: CGFloat) -> some Gesture {
        // Global, because the menu itself moves along with the finger.
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($drag) { value, drag, _ in
                let (x, y) = (value.translation.width, value.translation.height)
                // Decide once whether this is a swipe or a scroll.
                guard drag != nil || abs(x) > abs(y) * 1.5 && (x > 0) != isMenuOpen && !startsOnVersions(value) else { return }
                drag = x
            }
            .onEnded { value in
                guard drag != nil || isSwiping else { return }
                let end = (isMenuOpen ? menuWidth : 0) + value.predictedEndTranslation.width
                setMenu(open: end > menuWidth / 2)
            }
    }

    /// On the pictures of the feed, a swipe goes to another version instead.
    private func startsOnVersions(_ value: DragGesture.Value) -> Bool {
        !isMenuOpen && page == .products && path.isEmpty && layout == .feed
            && feedLink.focus?.isPicture(at: value.startLocation) == true
    }

    private func setMenu(open: Bool) {
        if open {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        withAnimation(.snappy) { isMenuOpen = open }
    }

    /// Leaves the menu open, so several folders can be looked at in a row.
    private func select(_ project: Project, _ folder: Folder?) {
        // Lists do not belong to folders. Another project keeps the page, and publishing needs a folder.
        if page == .publish {
            publishPath = []
        } else if page == .tasks {
            // Shows the tasks of whatever is chosen.
        } else if folder != nil || project.name == projectName {
            page = .products
        }
        projectName = project.name
        folderID = folder?.id ?? ""
        search = ""
    }

    private func searchProducts(_ text: String) {
        search = text
        page = .products
        setMenu(open: false)
    }

    // MARK: Loading

    private func load() async {
        do {
            projects = try await connection.client.projects()
            error = nil
            if store == nil { setMenu(open: true) }
        } catch {
            if !error.isCancellation { self.error = error.localizedDescription }
        }
    }

    private func loadFolders(_ store: ProjectStore) async {
        await store.load()
        // The folder may have been deleted since the last time.
        if let tree = store.tree, store.project.name == projectName, tree.folder(folderID) == nil { folderID = "" }
    }

    /// Goes to the version or to the folder with the task.
    private func show(_ item: NewsItem, in store: ProjectStore) {
        closeSearch()
        setMenu(open: false)
        switch item.subject {
        case .version(let product):
            visit += 1
            page = .products
            path = [ProductRoute(project: store.project, product: product, version: product.latestVersion.id, visit: visit)]
        case .task(let task):
            folderID = store.tree?.folder(task.folderID)?.id ?? ""
            store.openTaskTypes.insert(task.type)
            page = .tasks
        }
    }

    /// Goes to the product or version a tapped notification is about, or to its project.
    private func openLink() async {
        guard let link = notifications.link else { return }
        // The project may be newer than the list.
        if projects?.contains(where: { $0.name == link.project }) != true { await load() }
        guard let project = projects?.first(where: { $0.name == link.project }) else {
            notifications.link = nil
            return
        }
        var product: Product?
        if let id = link.product { product = try? await connection.client.product(project: project.name, id: id) }
        guard !Task.isCancelled else { return }
        if project.name != projectName || product == nil {
            projectName = project.name
            folderID = ""
        }
        search = ""
        // What the notification is about is newer than the products on screen.
        visit += 1
        setMenu(open: false)
        page = .products
        path = product.map { [ProductRoute(project: project, product: $0, version: link.version, visit: visit)] } ?? []
        notifications.link = nil
    }
}

/// Opens a small pop-up to choose the task types to show products of, while the products change behind it.
private struct TaskTypeButton: View {
    let store: ProjectStore

    @State private var isOpen = false

    var body: some View {
        Button { isOpen = true } label: {
            Image(systemName: "line.3.horizontal.decrease")
                // Shows that some products are left out.
                .foregroundStyle(store.shownTaskTypes.isEmpty ? Color.primary : Color.accentColor)
        }
        .accessibilityLabel("Task Types")
        .accessibilityValue(
            store.shownTaskTypes.isEmpty ? "All" : store.shownTaskTypes.sorted().joined(separator: ", "))
        .popover(isPresented: $isOpen) {
            TaskTypeFilter(store: store).presentationCompactAdaptation(.popover)
        }
    }
}

private struct TaskTypeFilter: View {
    let store: ProjectStore

    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                row("All Task Types", isOn: store.shownTaskTypes.isEmpty) {
                    Image(systemName: "square.grid.2x2").foregroundStyle(.secondary)
                } action: {
                    store.shownTaskTypes = []
                }
                Divider().padding(.vertical, 4)
                ForEach(store.taskTypes, id: \.name) { type in
                    row(type.name, isOn: store.shownTaskTypes.contains(type.name)) {
                        let icon = store.icon(ofTaskType: type.name)
                        MaterialSymbol(name: icon.name, size: 20).foregroundStyle(Color(hex: icon.color) ?? .secondary)
                    } action: {
                        store.shownTaskTypes.formSymmetricDifference([type.name])
                    }
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        // Half a row at the end shows that there are more.
        .frame(width: 240, height: min(max(height, 60), 397))
    }

    private func row(
        _ title: String, isOn: Bool, @ViewBuilder icon: () -> some View, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                icon().frame(width: 24)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                if isOn { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor) }
            }
            .frame(height: 40)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct SearchButton: View {
    let text: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Image(systemName: "magnifyingglass")
                // Shows that there is a search to clear.
                .foregroundStyle(text.isEmpty ? Color.primary : Color.accentColor)
        }
        .accessibilityLabel("Search")
        .accessibilityValue(text)
    }
}

/// A field to type in, right above the keyboard, while the results show behind it. A tap next to it closes it.
private struct SearchPanel: View {
    @Binding var text: String
    let prompt: String
    let close: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        GeometryReader { geometry in
            // With a hardware keyboard, there is none on screen, and the tabs are at the bottom.
            let isKeyboardShown = geometry.safeAreaInsets.bottom > 100
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.2)
                    .ignoresSafeArea()
                    .contentShape(.rect)
                    .onTapGesture(perform: close)
                    .accessibilityHidden(true)
                field
                    // As wide as the keys of the keyboard, which sit further in when the phone is sideways.
                    .padding(.horizontal, geometry.safeAreaInsets.leading > 0 ? 16 : 6)
                    .padding(.bottom, isKeyboardShown ? 10 : 58)
            }
        }
        .onAppear { isFocused = true }
        .accessibilityAction(.escape, close)
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .focused($isFocused)
                .submitLabel(.search)
                .onSubmit(close)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 52)
        .contentShape(.capsule)
        .onTapGesture { isFocused = true }
        .glass()
    }
}
