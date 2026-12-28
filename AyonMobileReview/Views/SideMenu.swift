import SwiftUI

/// Goes to any folder of the project, or to another project.
struct SideMenu: View {
    let connection: Connection
    let projects: [Project]
    let store: ProjectStore?
    let folderID: String
    let isOpen: Bool
    let isSwiping: Bool
    let select: (Project, Folder?) -> Void
    let searchProducts: (String) -> Void
    let openNews: () -> Void
    let openSettings: () -> Void

    @Environment(Appearance.self) private var appearance
    @State private var choosesProject = false
    @State private var search = ""
    @FocusState private var isSearching: Bool

    private var showsProjects: Bool { choosesProject || store == nil }

    private static let indent: CGFloat = 14

    /// The width at which no folder name is cut off.
    static func width(fitting rows: [FolderTree.Row]) -> CGFloat {
        let font = UIFont.preferredFont(forTextStyle: .subheadline)
        let widest = rows.map { row in
            CGFloat(row.depth) * indent + (row.folder.title as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        // Margins, arrow, icon and status dot.
        return widest.rounded(.up) + 116
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            searchField
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if showsProjects { projectRows } else if let store { folderRows(store) }
                    }
                    .padding(.horizontal, 8)
                    // Otherwise found folders that were on screen keep their place in the tree, without a path.
                    .id(search.isEmpty)
                }
                .scrollDismissesKeyboard(.immediately)
                .refreshable { await store?.load(refresh: true) }
                .onChange(of: isOpen) {
                    if isOpen { reveal(scroll) } else { reset() }
                }
                // A folder found by searching may be deep in the tree.
                .onChange(of: search.isEmpty) { if isOpen, search.isEmpty { reveal(scroll) } }
            }
            footer
        }
        .buttonStyle(.plain)
    }

    /// Shows where you are in the tree.
    private func reveal(_ scroll: ScrollViewProxy) {
        guard let store, let tree = store.tree, !folderID.isEmpty else { return }
        store.expanded.formUnion(tree.ancestors(of: folderID).map(\.id))
        Task { scroll.scrollTo(folderID, anchor: .center) }
    }

    private func reset() {
        search = ""
        isSearching = false
        choosesProject = false
    }

    /// A button that ignores the end of a swipe.
    private func button(action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: { if !isSwiping { action() } }, label: label)
    }

    // MARK: Parts

    private var header: some View {
        button { withAnimation(.snappy) { choosesProject.toggle(); search = "" } } label: {
            HStack(spacing: 10) {
                if let project = store?.project {
                    thumbnail(project)
                    Text(project.title).font(.subheadline.bold()).lineLimit(1)
                } else {
                    Text("Projects").font(.subheadline.bold())
                }
                Spacer()
                if store != nil {
                    Image(systemName: "chevron.down")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(choosesProject ? 180 : 0))
                }
            }
            .padding(.horizontal, 18)
            .frame(height: 52)
            .contentShape(.rect)
        }
        .disabled(store == nil)
        .accessibilityHint("Switches between projects and folders")
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(showsProjects ? "Search projects" : "Folders and products", text: $search)
                .focused($isSearching)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(showsProjects ? .done : .search)
                .onSubmit { if !showsProjects, !search.isEmpty { searchProducts(search) } }
            if !search.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { search = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(.white.opacity(0.09), in: .capsule)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var projectRows: some View {
        let matches = search.isEmpty ? projects : projects.filter {
            $0.title.localizedCaseInsensitiveContains(search) || $0.name.localizedCaseInsensitiveContains(search)
                || $0.code.localizedCaseInsensitiveContains(search)
        }
        let current = matches.filter { !$0.isArchived }
        projectSection("Pinned", current.filter { $0.pinned == true })
        projectSection("Projects", current.filter { $0.pinned != true && $0.library != true })
        projectSection("Libraries", current.filter { $0.pinned != true && $0.library == true })
        projectSection("Archived", matches.filter(\.isArchived))
        if matches.isEmpty { note(search.isEmpty ? "No projects" : "No matches") }
    }

    @ViewBuilder
    private func projectSection(_ title: String, _ projects: [Project]) -> some View {
        if !projects.isEmpty {
            Text(title)
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 10)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(projects) { project in
                let isDimmed = project.isArchived && project != store?.project
                button {
                    select(project, nil)
                    withAnimation(.snappy) { choosesProject = false }
                    search = ""
                } label: {
                    HStack(spacing: 10) {
                        thumbnail(project).opacity(isDimmed ? 0.5 : 1)
                        Text(project.title).font(.subheadline).lineLimit(1)
                            .foregroundStyle(isDimmed ? .secondary : .primary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 38)
                    .background { highlight(project == store?.project) }
                    .contentShape(.rect)
                }
            }
        }
    }

    @ViewBuilder
    private func folderRows(_ store: ProjectStore) -> some View {
        if let tree = store.tree {
            if search.isEmpty {
                row("All Products", icon: { Image(systemName: "square.grid.2x2").font(.footnote).foregroundStyle(folderID.isEmpty ? .primary : .secondary) }, isSelected: folderID.isEmpty) { select(store.project, nil) }
                ForEach(store.rows) { row in
                    folderRow(store, row.folder, depth: row.depth, hasChildren: row.hasChildren).id(row.id)
                }
            } else {
                let matches = tree.matches(search)
                ForEach(matches) { folderRow(store, $0, showsPath: true) }
                if matches.isEmpty { note("No folders found") }
                row("Products with “\(search)”", icon: { Image(systemName: "magnifyingglass").font(.footnote).foregroundStyle(.secondary) }, isSelected: false) { searchProducts(search) }
            }
        } else if let error = store.error {
            LoadFailure(message: error) { await store.load(refresh: true) }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding()
        }
    }

    private func folderRow(
        _ store: ProjectStore, _ folder: Folder, depth: Int = 0, hasChildren: Bool = false, showsPath: Bool = false
    ) -> some View {
        let isExpanded = store.expanded.contains(folder.id)
        return HStack(spacing: 0) {
            if !showsPath {
                button {
                    withAnimation(.snappy) { store.expanded.formSymmetricDifference([folder.id]) }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 32, height: 36)
                        .contentShape(.rect)
                }
                .opacity(hasChildren ? 1 : 0)
                .disabled(!hasChildren)
                .accessibilityHidden(!hasChildren)
                .accessibilityLabel(isExpanded ? "Collapse \(folder.title)" : "Expand \(folder.title)")
                .padding(.leading, CGFloat(depth) * Self.indent)
            }
            row(
                folder.title, subtitle: showsPath ? folder.path : nil,
                icon: {
                    if let icon = store.icon(ofFolderType: folder.folderType) {
                        MaterialSymbol(name: icon.name, size: 18).foregroundStyle(Color(hex: icon.color) ?? .secondary)
                    }
                },
                dot: folder.status.map { Color(hex: store.color(ofStatus: $0)) ?? .secondary },
                isSelected: folder.id == folderID
            ) { choose(folder, in: store, togglesExpanded: !showsPath) }
        }
    }

    /// Shows the products of a folder and opens it in the tree. Choosing it again closes and opens it.
    private func choose(_ folder: Folder, in store: ProjectStore, togglesExpanded: Bool) {
        withAnimation(.snappy) {
            if togglesExpanded, folder.id == folderID, store.expanded.contains(folder.id) {
                store.expanded.remove(folder.id)
            } else {
                store.expanded.insert(folder.id)
            }
        }
        select(store.project, folder)
    }

    private func row(
        _ title: String, subtitle: String? = nil, @ViewBuilder icon: () -> some View, dot: Color? = nil, isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let icon = icon()
        return button(action: action) {
            HStack(spacing: 8) {
                icon.frame(width: 20)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(subtitle == nil ? .subheadline : .footnote)
                    if let subtitle { Text(subtitle).font(.caption2).foregroundStyle(isSelected ? .primary : .secondary).truncationMode(.head) }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
            }
            .padding(.horizontal, 8)
            .frame(height: 36)
            .background { highlight(isSelected) }
            .contentShape(.rect)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var footer: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                if let logo = appearance.image(appearance.logo) {
                    Image(uiImage: logo).resizable().scaledToFit()
                        .frame(maxWidth: 110, maxHeight: 30, alignment: .leading)
                        .accessibilityHidden(true)
                }
                Text(Bundle.main.appVersion)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            Spacer(minLength: 4)
            if let store {
                button(action: openNews) {
                    footerIcon("bell")
                        .overlay(alignment: .topTrailing) { NewBadge(count: store.news.unread.count).offset(x: -1, y: 1) }
                }
                .accessibilityLabel("Notifications")
                .accessibilityValue(store.news.unread.isEmpty ? "" : "\(store.news.unread.count) new")
            }
            button(action: openSettings) { footerIcon("gearshape") }
                .accessibilityLabel("Settings")
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private func footerIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 21))
            .frame(width: 48, height: 48)
            .contentShape(.rect)
    }

    private func thumbnail(_ project: Project) -> some View {
        RemoteImage(url: connection.client.projectThumbnailURL(project), maxPixels: 160) {
            Text(project.code.prefix(4)).font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
        }
        .frame(width: 46, height: 26)
        .clipShape(.rect(cornerRadius: 4))
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding()
    }

    /// The green of the Log In button. The glass below would make it paler, and the text on it harder to read.
    @ViewBuilder
    private func highlight(_ isSelected: Bool) -> some View {
        if isSelected { Capsule().fill(.black).overlay(Color.accentColor.opacity(0.6), in: .capsule) }
    }
}
