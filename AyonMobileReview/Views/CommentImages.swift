import PhotosUI
import SwiftUI

/// Images of a comment to look at in full.
struct OpenImages: Identifiable {
    let project: String
    let images: [CommentFile]
    var selection: String

    var id: String { images.map(\.id).joined() }
}

extension View {
    /// Everything that covers the page to choose or see images of comments. On the page and not on the comments, because
    /// those go away when the iPhone is turned.
    func commentImages(_ thread: CommentThread, client: AyonClient, fail: @escaping (String) -> Void) -> some View {
        modifier(CommentImages(thread: thread, client: client, fail: fail))
    }
}

private struct CommentImages: ViewModifier {
    @Bindable var thread: CommentThread
    let client: AyonClient
    let fail: (String) -> Void

    @State private var photos: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .photosPicker(
                isPresented: $thread.choosesPhotos, selection: $photos, selectionBehavior: .ordered, matching: .images,
                // Formats that browsers can show too.
                preferredItemEncoding: .compatible)
            .onChange(of: photos) {
                guard !photos.isEmpty else { return }
                let items = photos
                photos = []
                add(items.map { item in { try await item.loadTransferable(type: PublishFile.Picked.self)?.url } })
            }
            .fileImporter(
                isPresented: $thread.choosesFiles, allowedContentTypes: [.image], allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    add(urls.map { url in
                        {
                            let isScoped = url.startAccessingSecurityScopedResource()
                            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
                            return try PublishFile.copy(url)
                        }
                    })
                case .failure(let error): fail(error.localizedDescription)
                }
            }
            .fullScreenCover(item: $thread.opened) { ImageViewer(open: $0, client: client) }
    }

    private func add(_ sources: [@Sendable () async throws -> URL?]) {
        Task {
            do { try await thread.add(sources) } catch { fail(error.localizedDescription) }
        }
    }
}

/// Attached images over the whole screen. They zoom like in Photos.
private struct ImageViewer: View {
    @State var open: OpenImages
    let client: AyonClient

    @Environment(\.dismiss) private var dismiss
    @State private var isZoomed = false

    var body: some View {
        TabView(selection: $open.selection) {
            ForEach(open.images) { image in
                AttachedImage(url: client.fileURL(project: open.project, fileID: image.id), isZoomed: $isZoomed)
                    .accessibilityLabel(image.name ?? "Image")
                    .tag(image.id)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: open.images.count > 1 ? .automatic : .never))
        .ignoresSafeArea()
        .background(.black)
        .simultaneousGesture(
            DragGesture(minimumDistance: 30).onEnded { value in
                let (x, y) = (value.translation.width, value.translation.height)
                if y > 100, y > abs(x) * 1.5 { dismiss() }
            },
            isEnabled: !isZoomed)
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.body.bold())
                    .frame(width: 40, height: 40)
                    .clearGlass(.circle, isInteractive: true)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 16)
            .accessibilityLabel("Close")
        }
        .onChange(of: open.selection) { isZoomed = false }
    }
}

private struct AttachedImage: View {
    let url: URL
    @Binding var isZoomed: Bool

    @Environment(Connection.self) private var connection
    @State private var picture: Playback.Picture?
    @State private var error: String?

    var body: some View {
        GeometryReader { geometry in
            if let picture {
                ZoomableMedia(picture: picture, next: nil, fittedHeight: geometry.size.height, isZoomed: $isZoomed)
            } else {
                Group {
                    if let error { Text(error).font(.footnote).foregroundStyle(.secondary) } else { ProgressView() }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .task {
            guard picture == nil else { return }
            do {
                // As large as the images of versions.
                guard let image = try await connection.images.image(url, maxPixels: 4096) else {
                    error = "The iPhone cannot show this image."
                    return
                }
                picture = Playback.Picture(view: UIImageView(image: image), size: image.size)
            } catch {
                if !error.isCancellation { self.error = error.localizedDescription }
            }
        }
    }
}
