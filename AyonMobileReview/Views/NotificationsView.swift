import SwiftUI

/// What others did in the project, newest first, with a dot on what the user has not seen yet.
struct NotificationsView: View {
    let store: ProjectStore
    let open: (NewsItem) -> Void

    @Environment(Connection.self) private var connection
    @Environment(\.dismiss) private var dismiss
    /// They stay marked until the page closes.
    @State private var new: Set<String> = []

    private struct Day: Identifiable {
        let id: Date
        let items: [NewsItem]
    }

    private var news: News { store.news }

    private var days: [Day] {
        Dictionary(grouping: news.items) { Calendar.current.startOfDay(for: $0.date) }
            .map { Day(id: $0, items: $1) }
            .sorted { $0.id > $1.id }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(days) { day in
                    Section(Self.name(of: day.id)) {
                        ForEach(day.items) { item in
                            Button { open(item) } label: { NewsRow(store: store, item: item, isNew: new.contains(item.id)) }
                                .buttonStyle(.plain)
                                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 74 }
                        }
                    }
                }
                if !news.items.isEmpty || news.reached != nil, !news.isComplete { more }
            }
            .listSectionSpacing(.compact)
            .contentMargins(.top, 0, for: .scrollContent)
            .refreshable { await news.load(connection) }
            .overlay {
                if news.items.isEmpty {
                    if news.isComplete {
                        ContentUnavailableView(
                            "No Notifications", systemImage: "bell",
                            description: Text("New versions, comments and changes to your tasks show up here."))
                    } else if news.reached == nil {
                        if let error = news.error {
                            LoadFailure(message: error) { await news.load(connection) }
                        } else {
                            ProgressView()
                        }
                    }
                }
            }
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text("Notifications").font(.subheadline.bold())
                        Text(store.project.title).font(.caption2).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }.tint(.primary)
                }
            }
        }
        .onChange(of: news.unlisted, initial: true) { new.formUnion(news.list()) }
        .task { await news.load(connection) }
        .task { if store.artists.isEmpty { try? await store.loadArtists() } }
        .task { await store.load() }
    }

    /// Loads what is older as soon as the end of the list comes into sight.
    private var more: some View {
        Section {
            Group {
                if let error = news.error {
                    Button("Try Again") { Task { await news.loadMore(connection) } }.accessibilityHint(error)
                } else {
                    ProgressView().id(news.items.count)
                }
            }
            .font(.footnote)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .task(id: news.items.count) { if news.error == nil { await news.loadMore(connection) } }
        }
    }

    private static func name(of day: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: day)
    }
}

private struct NewsRow: View {
    let store: ProjectStore
    let item: NewsItem
    let isNew: Bool

    var body: some View {
        HStack(spacing: 10) {
            picture
                .frame(width: 52, height: 30)
                .clipShape(.rect(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.footnote).fontWeight(isNew ? .semibold : .regular)
                Text(subtitle).font(.caption2).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 4) {
                Text(item.date.formatted(date: .omitted, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                NewDot().opacity(isNew ? 1 : 0)
            }
            .fixedSize()
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isNew ? "New" : "")
    }

    @ViewBuilder
    private var picture: some View {
        switch item.subject {
        case .version(let product):
            let version = product.latestVersion
            RemoteImage(
                url: store.client.versionThumbnailURL(
                    project: store.project.name, versionID: version.id, updatedAt: version.updatedAt),
                maxPixels: 240
            ) {
                Image(systemName: Symbols.product(product.productType)).font(.caption).foregroundStyle(.tertiary)
            }
        case .task(let task):
            let icon = store.icon(ofTaskType: task.type)
            MaterialSymbol(name: icon.name, size: 18)
                .foregroundStyle(Color(hex: icon.color) ?? .secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.tertiarySystemGroupedBackground))
        }
    }

    private var author: String {
        item.authorName ?? item.author.map { store.fullName(of: $0) ?? $0 } ?? "Someone"
    }

    private var title: String {
        switch item.change {
        case .version: "New version \(item.product?.latestVersion.name ?? "")"
        case .comment: "\(author) commented"
        case .added: "\(author) added you"
        case .removed: "\(author) removed you"
        case .status(let old, let new): [old, new].compactMap(\.self).joined(separator: " → ")
        }
    }

    private var subtitle: String {
        let place = switch item.subject {
        case .version(let product): [product.parents.last, product.name].compactMap(\.self).joined(separator: " ")
        case .task(let task): "\(task.folder) \(task.title)"
        }
        return switch item.change {
        case .version, .status: "\(place), by \(author)"
        case .comment(let text):
            "\(place) \(item.product?.latestVersion.name ?? ""): "
                + (text.isEmpty ? "Added a file" : text.replacing(/\s+/, with: " "))
        case .added, .removed: place
        }
    }
}

/// How many new things there are.
struct NewBadge: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text(count > 99 ? "99+" : "\(count)")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 19, minHeight: 19)
                .background(.red, in: .capsule)
                .fixedSize()
                .accessibilityLabel("\(count) new")
        }
    }
}

/// Marks something new.
struct NewDot: View {
    var body: some View { Circle().fill(.red).frame(width: 7, height: 7).accessibilityLabel("New") }
}
