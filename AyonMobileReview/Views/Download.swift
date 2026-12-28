import SwiftUI

/// Downloads one reviewable and then offers it to Photos, Files and other apps.
@Observable
final class Download {
    struct File: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private(set) var progress: Progress?
    private(set) var error: String?
    var file: File?

    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ reviewable: Reviewable, project: String, client: AyonClient) {
        cancel()
        let pending = Progress(totalUnitCount: 1)
        progress = pending
        task = Task {
            do {
                let url = try await client.download(reviewable, project: project) { transfer in
                    pending.addChild(transfer, withPendingUnitCount: 1)
                }
                guard !Task.isCancelled else { return }
                file = File(url: url)
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            progress = nil
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        progress = nil
        error = nil
    }
}

struct DownloadRow: View {
    let download: Download
    let reviewable: Reviewable
    let store: ProjectStore

    /// In bytes, once AYON has told it.
    @State private var size: Int64?

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                if let progress = download.progress {
                    ProgressView(progress).labelsHidden()
                } else {
                    Text("Download")
                }
                HStack(spacing: 4) {
                    Text(reviewable.downloadName).truncationMode(.middle)
                    if let size { Text("· \(size.formatted(.byteCount(style: .file)))").layoutPriority(1) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                if let error = download.error { Text(error).foregroundStyle(.red) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if download.progress != nil {
                Button("Cancel") { download.cancel() }.buttonStyle(.borderless)
            } else {
                Image(systemName: "arrow.down")
                    .font(.footnote.bold())
                    .frame(width: 30, height: 30)
                    .glass(.circle)
            }
        }
        .contentShape(.rect)
        .onTapGesture { start() }
        .accessibilityElement(children: download.progress == nil ? .combine : .contain)
        .accessibilityAddTraits(download.progress == nil ? .isButton : [])
        .accessibilityAction { start() }
        .task(id: reviewable.fileId) {
            size = store.fileSizes[reviewable.fileId]
            // Not for versions someone only passes by.
            guard size == nil, (try? await Task.sleep(for: .milliseconds(150))) != nil,
                  let new = try? await store.client.fileSize(project: store.project.name, fileID: reviewable.fileId),
                  !Task.isCancelled else { return }
            store.fileSizes[reviewable.fileId] = new
            size = new
        }
    }

    private func start() {
        if download.progress == nil { download.start(reviewable, project: store.project.name, client: store.client) }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
