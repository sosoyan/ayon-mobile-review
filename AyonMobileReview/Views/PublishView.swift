import PhotosUI
import SwiftUI

/// Publishes a photo or video from the iPhone as a new product in the folder chosen in the side menu.
struct PublishView: View {
    let store: ProjectStore
    let folder: Folder?
    @Bindable var publisher: Publisher
    let isSwiping: Bool
    let openMenu: () -> Void
    let open: (ProductRoute) -> Void
    let published: () -> Void

    @State private var choosesPhoto = false
    @State private var choosesFile = false
    @State private var photo: PhotosPickerItem?
    @State private var isTyping = false
    @State private var confirmsName = false

    var body: some View {
        Group {
            switch publisher.phase {
            case .publishing(let target, let progress): publishing(target, progress)
            case .done(let target, let route): done(target, route)
            case .editing:
                if let folder {
                    form(folder)
                } else if store.tree == nil {
                    if let error = store.error {
                        LoadFailure(message: error) { await store.load(refresh: true) }
                    } else {
                        ProgressView()
                    }
                } else {
                    ContentUnavailableView {
                        Label("Choose a Folder", systemImage: "folder")
                    } description: {
                        Text("New products go to the folder you choose in the side menu.")
                    } actions: {
                        Button("Open Menu", action: openMenu)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: folder?.id) { if let folder { await publisher.load(store, folder: folder) } }
        .sensoryFeedback(.success, trigger: publisher.isDone) { $1 }
        .photosPicker(
            isPresented: $choosesPhoto, selection: $photo,
            matching: .any(of: [.images, .videos]),
            // Formats that browsers can show too.
            preferredItemEncoding: .compatible)
        .onChange(of: photo) {
            guard let item = photo else { return }
            photo = nil
            publisher.choose { try await item.loadTransferable(type: PublishFile.Picked.self)?.url }
        }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: PublishFile.types) { result in
            publisher.choose {
                let url = try result.get()
                let isScoped = url.startAccessingSecurityScopedResource()
                defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
                return try PublishFile.copy(url)
            }
        }
        .alert(
            "Could Not Publish",
            isPresented: Binding { publisher.failure != nil } set: { if !$0 { publisher.failure = nil } }
        ) {
        } message: {
            Text(publisher.failure ?? "")
        }
    }

    // MARK: Form

    private func form(_ folder: Folder) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                card {
                    folderRow(folder)
                    Divider().padding(.leading, 14)
                    if publisher.loadedFolder == folder.id, publisher.task == nil { missingTask } else { taskRow }
                }
                section("Photo or video")
                card { fileRow }
                section("New product")
                if publisher.loadedFolder == folder.id {
                    newProduct
                    publishButton(folder)
                } else if let error = publisher.loadError {
                    LoadFailure(message: error) { await publisher.load(store, folder: folder) }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 60)
                }
            }
            .font(.footnote)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .settlesScroll()
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await publisher.load(store, folder: folder) }
    }

    private func folderRow(_ folder: Folder) -> some View {
        button(action: openMenu) {
            line("Folder") {
                if let icon = store.icon(ofFolderType: folder.folderType) {
                    MaterialSymbol(name: icon.name).foregroundStyle(Color(hex: icon.color) ?? .secondary)
                }
                VStack(alignment: .trailing, spacing: 0) {
                    Text(folder.title).fontWeight(.semibold)
                    let path = store.tree?.ancestors(of: folder.id).reversed().map(\.title).joined(separator: " / ")
                    if let path, !path.isEmpty {
                        Text(path).font(.caption2).foregroundStyle(.secondary).truncationMode(.head)
                    }
                }
                .lineLimit(1)
            }
        }
        .accessibilityHint("Opens the side menu")
    }

    private var taskRow: some View {
        line("Task") {
            if let task = publisher.task {
                let icon = store.icon(ofTaskType: task.taskType)
                MaterialSymbol(name: icon.name).foregroundStyle(Color(hex: icon.color) ?? .secondary)
                Text(task.title).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Says why nothing can be published here.
    private var missingTask: some View {
        Label {
            Text("This folder has no task of the type Reference, so you cannot publish to it. Add one in AYON, or choose another folder.")
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .foregroundStyle(.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }

    private var newProduct: some View {
        VStack(alignment: .leading, spacing: 6) {
            card { nameField }
            if let problem = publisher.nameProblem {
                Text(problem).font(.caption2).foregroundStyle(.red).padding(.horizontal, 14)
            }
        }
    }

    private var nameField: some View {
        HStack {
            Text("Name")
            NameField(
                placeholder: publisher.file == nil ? "Name of the file" : "Type a name",
                text: Binding { publisher.newName } set: { publisher.typedName = $0 }, isTyping: $isTyping)
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
    }

    private var fileRow: some View {
        Menu {
            Button("Photo Library", systemImage: "photo.on.rectangle") { choosesPhoto = true }
            Button("Files", systemImage: "folder") { choosesFile = true }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Color(.tertiarySystemGroupedBackground)
                    if publisher.isReadingFile {
                        ProgressView()
                    } else if let file = publisher.file {
                        if let image = file.thumbnail {
                            Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }.clipped()
                        }
                        if file.isVideo {
                            Image(systemName: "play.fill")
                                .foregroundStyle(.white)
                                .padding(9)
                                .background(.black.opacity(0.45), in: .circle)
                        }
                    } else {
                        Image(systemName: "plus").font(.title3).foregroundStyle(.tint)
                    }
                }
                .frame(width: 128, height: 72)
                .clipShape(.rect(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    if publisher.isReadingFile {
                        Text("Getting the file").foregroundStyle(.secondary)
                    } else if let file = publisher.file {
                        Text(file.name).fontWeight(.semibold).foregroundStyle(Color.primary).truncationMode(.middle)
                        Text(file.detail).font(.caption2).foregroundStyle(Color.secondary)
                        Text("Change").font(.caption.bold()).foregroundStyle(.tint).padding(.top, 3)
                    } else {
                        Text("Choose Photo or Video")
                            .fontWeight(.semibold)
                            .foregroundStyle(.tint)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(12)
            .contentShape(.rect)
        }
        .disabled(publisher.isReadingFile)
    }

    private func publishButton(_ folder: Folder) -> some View {
        let isReady = publisher.isReady && publisher.loadedFolder == folder.id
        return button {
            if publisher.needsName {
                isTyping = true
            } else {
                isTyping = false
                if publisher.keepsFileName {
                    confirmsName = true
                } else {
                    publisher.publish(store, folder: folder, published: published)
                }
            }
        } label: {
            Label(publisher.title.map { "Publish \($0)" } ?? "Publish", systemImage: "square.and.arrow.up")
                .font(.subheadline.bold())
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(isReady ? .white : .secondary)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .glass(.capsule, tint: isReady ? .accentColor.opacity(0.6) : nil, isInteractive: isReady)
                .contentShape(.capsule)
        }
        .disabled(!isReady)
        .alert("Keep the File Name?", isPresented: $confirmsName) {
            Button("Publish Anyway") { publisher.publish(store, folder: folder, published: published) }
            Button("Rename", role: .cancel) { isTyping = true }
        } message: {
            Text("The new product is still named after the file, “\(publisher.newName)”.")
        }
    }

    // MARK: Afterwards

    private func publishing(_ target: Publisher.Target, _ progress: Progress) -> some View {
        VStack(spacing: 14) {
            picture(target.file)
            summary(target)
            ProgressView(progress).labelsHidden().frame(width: 250).padding(.top, 6)
            Text("Keep Ayon open until it is done.").font(.caption).foregroundStyle(.secondary)
            button { publisher.cancel() } label: { wideLabel("Cancel") }
        }
    }

    private func done(_ target: Publisher.Target, _ route: ProductRoute?) -> some View {
        VStack(spacing: 14) {
            picture(target.file)
            Label("Published", systemImage: "checkmark.circle.fill").font(.title3.bold()).foregroundStyle(.tint)
            summary(target)
            if let route {
                button { open(route) } label: { wideLabel("Open Version", isMain: true) }.padding(.top, 6)
            }
            button { startOver() } label: { wideLabel("Publish Another") }
        }
    }

    private func startOver() {
        publisher.startOver()
        // The name of the product that was just published is taken now.
        if let folder { Task { await publisher.load(store, folder: folder) } }
    }

    private func picture(_ file: PublishFile) -> some View {
        ZStack {
            Color(.quaternaryLabel)
            if let image = file.thumbnail { Image(uiImage: image).resizable().scaledToFit() }
        }
        .frame(width: 250, height: 141)
        .clipShape(.rect(cornerRadius: 14))
    }

    private func summary(_ target: Publisher.Target) -> some View {
        VStack(spacing: 3) {
            Text(target.title).font(.subheadline.bold()).truncationMode(.middle)
            Text("\(target.folder.title) · \(target.task.title)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .padding(.horizontal, 16)
    }

    // MARK: Parts

    /// A button that ignores the end of a swipe that opens the side menu.
    private func button(action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: { if !isSwiping { action() } }, label: label).buttonStyle(.plain)
    }

    private func wideLabel(_ title: String, isMain: Bool = false) -> some View {
        Text(title)
            .font(.subheadline.weight(isMain ? .bold : .regular))
            .frame(width: 250, height: 44)
            .glass(.capsule, tint: isMain ? .accentColor.opacity(0.6) : nil, isInteractive: true)
            .contentShape(.capsule)
    }

    private func section(_ title: String) -> some View {
        Text(title).foregroundStyle(.secondary).padding(.leading, 14).padding(.bottom, -8)
            .accessibilityAddTraits(.isHeader)
    }

    private func card(@ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0, content: content)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 20))
    }

    private func line(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer()
            content()
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .contentShape(.rect)
    }
}
