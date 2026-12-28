import SwiftUI

/// Puts a version in lists of its project, or in a new one.
struct AddToListView: View {
    let store: ProjectStore

    @Environment(\.dismiss) private var dismiss
    @State private var model: ListMembership
    @State private var makesList = false

    init(item: PlaylistItem, store: ProjectStore) {
        self.store = store
        _model = State(initialValue: ListMembership(item: item, client: store.client))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VersionHeader(store: store, product: model.item.product)
                    Button { makesList = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "plus").font(.body.weight(.semibold)).frame(width: 20)
                            Text("New List").fontWeight(.semibold)
                            Spacer()
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48)
                        .background(Color(.tertiarySystemGroupedBackground), in: .rect(cornerRadius: 20))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    lists
                }
                .font(.footnote)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            .navigationTitle("Add to List")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.semibold).disabled(!model.busy.isEmpty)
                }
            }
            .navigationDestination(isPresented: $makesList) { NewListView(store: store, model: model) }
        }
        .presentationDetents([.large])
        // Stays until the server has answered, so a refused change does not go unnoticed.
        .interactiveDismissDisabled(!model.busy.isEmpty)
        .task { await model.load() }
        .alert("Could Not Change the List", isPresented: Binding { model.failure != nil && !makesList } set: { if !$0 { model.failure = nil } }) {
        } message: {
            Text(model.failure ?? "")
        }
        .sensoryFeedback(.success, trigger: model.choices?.count { !$0.entries.isEmpty } ?? 0) { $1 > $0 && model.hasChanged }
        .onDisappear {
            // The Lists page may be right below.
            if model.hasChanged, store.reviewLists.lists != nil { Task { await store.reviewLists.load(store) } }
        }
    }

    @ViewBuilder
    private var lists: some View {
        if let choices = model.choices {
            if !choices.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Lists in \(model.item.project.title)").foregroundStyle(.secondary).padding(.horizontal, 14)
                    LazyVStack(spacing: 0) {
                        ForEach(choices) { choice in
                            row(choice)
                            if choice.id != choices.last?.id { Divider().padding(.leading, 46) }
                        }
                    }
                    .background(Color(.tertiarySystemGroupedBackground))
                    .clipShape(.rect(cornerRadius: 20))
                }
            }
        } else if let error = model.error {
            LoadFailure(message: error) { await model.load() }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding()
        }
    }

    private func row(_ choice: ListChoice) -> some View {
        let isIn = !choice.entries.isEmpty
        return Button { Task { await model.toggle(choice) } } label: {
            HStack(spacing: 12) {
                MaterialSymbol(name: choice.list.icon, size: 20).foregroundStyle(.secondary).frame(width: 20)
                Text(choice.list.label).lineLimit(1)
                Spacer(minLength: 0)
                Text("\(choice.count)").foregroundStyle(.secondary).monospacedDigit()
                Group {
                    if isIn {
                        Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                    } else if !choice.canChange {
                        Image(systemName: "lock").foregroundStyle(.secondary)
                    }
                }
                .fontWeight(.semibold)
                .frame(width: 20)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .contentShape(.rect)
            .opacity(choice.canChange ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(!choice.canChange || model.busy.contains(choice.id))
        .accessibilityValue(isIn ? "Contains the version" : "")
        .accessibilityHint(choice.canChange ? (isIn ? "Removes the version" : "Adds the version") : "You may not change this list")
        .accessibilityAddTraits(isIn ? .isSelected : [])
    }
}

private struct NewListView: View {
    let store: ProjectStore
    let model: ListMembership

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isSaving = false
    @FocusState private var isTyping: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isTaken: Bool {
        model.choices?.contains { $0.list.label.localizedCaseInsensitiveCompare(trimmed) == .orderedSame } ?? false
    }

    var body: some View {
        let isReady = !trimmed.isEmpty && !isSaving
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VersionHeader(store: store, product: model.item.product)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Name").foregroundStyle(.secondary).padding(.horizontal, 14)
                    TextField("Type a name", text: $name)
                        .focused($isTyping)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48)
                        .background(Color(.tertiarySystemGroupedBackground), in: .rect(cornerRadius: 20))
                    if isTaken {
                        Text("There is already a list with this name.")
                            .font(.caption2).foregroundStyle(.orange).padding(.horizontal, 14)
                    }
                }
                Button(action: save) {
                    Group {
                        if isSaving { ProgressView() } else { Text("Create and Add").font(.subheadline.bold()) }
                    }
                    .foregroundStyle(isReady ? .white : .secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .glass(.capsule, tint: isReady ? .accentColor.opacity(0.6) : nil, isInteractive: isReady)
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .disabled(!isReady)
            }
            .font(.footnote)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .navigationTitle("New List")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isSaving)
        .interactiveDismissDisabled(isSaving)
        .onAppear { isTyping = true }
        .alert("Could Not Create the List", isPresented: Binding { model.failure != nil } set: { if !$0 { model.failure = nil } }) {
        } message: {
            Text(model.failure ?? "")
        }
    }

    private func save() {
        guard !trimmed.isEmpty, !isSaving else { return }
        isSaving = true
        Task {
            let isDone = await model.create(trimmed)
            isSaving = false
            if isDone { dismiss() }
        }
    }
}

/// Shows which version it is about.
private struct VersionHeader: View {
    let store: ProjectStore
    let product: Product

    var body: some View {
        let version = product.latestVersion
        HStack(spacing: 12) {
            RemoteImage(
                url: store.client.versionThumbnailURL(
                    project: store.project.name, versionID: version.id, updatedAt: version.updatedAt),
                maxPixels: 480
            ) {
                Image(systemName: Symbols.product(product.productType)).foregroundStyle(.tertiary)
            }
            .frame(width: 80, height: 45)
            .clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(product.name).font(.subheadline.weight(.semibold))
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color(hex: store.color(ofStatus: store.changedStatuses[version.id] ?? version.status)) ?? .secondary)
                        .frame(width: 6, height: 6)
                    Text(version.name)
                    Text(product.parents.suffix(2).joined(separator: " / ")).truncationMode(.head).padding(.leading, 4)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }
}
