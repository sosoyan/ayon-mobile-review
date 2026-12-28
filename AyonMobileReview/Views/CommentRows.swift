import SwiftUI

/// A field to write a comment, and the comments on a version below it.
struct CommentRows: View {
    let store: ProjectStore
    let versionID: String
    let thread: CommentThread
    let playback: Playback
    let user: CurrentUser?
    /// The IDs of comments that were not seen before.
    let new: Set<String>
    /// Whether comments can be tied to a frame.
    let hasFrames: Bool
    var isWriting: FocusState<Bool>.Binding
    /// Opens a frame to draw on, or a drawing to go on with. Missing when there is nothing to draw on.
    let draw: ((DraftDrawing?) -> Void)?
    /// Called when a comment has brought its frame on screen.
    let showsFrame: () -> Void
    let send: () -> Void

    /// Of every row on the page.
    static let insets = EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14)

    var body: some View {
        let draft = Binding { store.drafts[versionID] ?? "" } set: { store.drafts[versionID] = $0 }
        VStack(alignment: .leading, spacing: 4) {
            TextField("Add a comment", text: draft, axis: .vertical)
                .focused(isWriting)
                .lineLimit(3...6)
                .padding(.vertical, 5)
            if !images.isEmpty || !drawings.isEmpty || thread.pendingImages > 0 { chosenImages }
            HStack(spacing: 8) {
                attachMenu
                if let draw {
                    Button { draw(nil) } label: { toolLabel("pencil.tip.crop.circle") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Draw")
                        .disabled(thread.isSending)
                }
                if hasFrames { FrameLink(store: store, versionID: versionID, playback: playback).disabled(thread.isSending) }
                Spacer()
                if isWriting.wrappedValue { stopButton }
                if thread.isSending {
                    ProgressView().frame(width: 30, height: 30)
                } else {
                    sendButton(isEmpty: images.isEmpty && drawings.isEmpty
                        && draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || thread.pendingImages > 0)
                }
            }
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        if let comments = thread.comments {
            ForEach(comments) { comment in
                HStack(alignment: .top, spacing: 8) {
                    if let author = comment.author { Avatar(user: author.name, fullName: author.attrib?.fullName) }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(comment.authorName).font(.caption.bold())
                            if new.contains(comment.id) { NewDot() }
                            Spacer()
                            if let date = AyonDate.parse(comment.createdAt) {
                                Text(date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if hasFrames, let frames = comment.frames { frameButton(frames) }
                            // Comments can consist of images only.
                            if !comment.text.characters.isEmpty { Text(comment.text) }
                        }
                        if !comment.attachments.isEmpty { attachments(of: comment) }
                    }
                }
                .accessibilityElement(
                    children: comment.attachments.isEmpty && (comment.frames == nil || !hasFrames) ? .combine : .contain)
                .padding(Self.insets)
                .contentShape(.rect)
                .contextMenu { if user?.canChange(comment) == true { menu(for: comment) } }
                .swipeButtons(user?.canChange(comment) == true ? swipeButtons(for: comment) : [])
                .listRowInsets(EdgeInsets())
                .alignmentGuide(.listRowSeparatorLeading) { _ in Self.insets.leading }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width - 20 }
                .listRowBackground(CommentBackground(playback: playback, frames: hasFrames ? comment.frames : nil))
            }
            // Mentions are links to people and folders, which only the web app can open.
            .environment(\.openURL, OpenURLAction { url in
                ["http", "https"].contains(url.scheme) ? .systemAction : .discarded
            })
        } else if let error = thread.error {
            Text(error).foregroundStyle(.secondary)
        }
    }

    private func sent(_ comment: Comment) -> CommentThread.Sent {
        .init(comment: comment, versionID: versionID, store: store)
    }

    private func swipeButtons(for comment: Comment) -> [SwipeButton] {
        [
            .init(name: "Edit", symbol: "square.and.pencil", color: Color(.systemGray)) { thread.editing = sent(comment) },
            .init(name: "Delete", symbol: "trash", color: .red) { thread.deleting = sent(comment) },
        ]
    }

    @ViewBuilder
    private func menu(for comment: Comment) -> some View {
        Button("Edit", systemImage: "square.and.pencil") { thread.editing = sent(comment) }
        Button("Delete", systemImage: "trash", role: .destructive) { thread.deleting = sent(comment) }
    }

    // MARK: Writing

    private var images: [PublishFile] { store.draftImages[versionID] ?? [] }
    private var drawings: [DraftDrawing] { store.draftDrawings[versionID] ?? [] }

    private func toolLabel(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.footnote)
            .foregroundStyle(Color.accentColor)
            .frame(width: 30, height: 30)
            .glass(.circle)
            .contentShape(.circle)
    }

    private func frameButton(_ frames: ClosedRange<Int>) -> some View {
        Button {
            playback.pause()
            playback.show(frames.lowerBound - 1)
            showsFrame()
        } label: {
            let name = frames.count > 1 ? "\(frames.lowerBound)-\(frames.upperBound)" : "\(frames.lowerBound)"
            HStack(spacing: 3) {
                Image(systemName: "play.fill").font(.system(size: 7))
                Text(name).font(.caption2.weight(.semibold).monospacedDigit())
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.2), in: .capsule)
            // Easier to hit than it looks.
            .contentShape(Rectangle().inset(by: -8))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Go to Frame \(frames.lowerBound)")
    }

    private var attachMenu: some View {
        Menu {
            Button("Photo Library", systemImage: "photo.on.rectangle") {
                thread.chooseImages(from: false, for: versionID, in: store)
            }
            Button("Files", systemImage: "folder") { thread.chooseImages(from: true, for: versionID, in: store) }
        } label: {
            toolLabel("photo.badge.plus")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Attach Images")
        .disabled(thread.isSending)
    }

    /// Closes the keyboard. What was typed stays.
    private var stopButton: some View {
        Button { isWriting.wrappedValue = false } label: {
            Image(systemName: "keyboard.chevron.compact.down")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop Writing")
    }

    private func sendButton(isEmpty: Bool) -> some View {
        Button(action: send) {
            Image(systemName: "arrow.up")
                .font(.footnote.bold())
                .foregroundStyle(isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
                .frame(width: 30, height: 30)
                .glass(.circle, tint: isEmpty ? nil : .accentColor.opacity(0.7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Send Comment")
        .disabled(isEmpty)
    }

    private var chosenImages: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(drawings) { drawing in
                    let name = hasFrames ? "Drawing on Frame \(drawing.frame + 1)" : "Drawing"
                    Button { draw?(drawing) } label: { thumbnail(drawing.composite, width: 100) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(name)
                        .disabled(thread.isSending)
                        .overlay(alignment: .topTrailing) {
                            removeButton(name) { thread.replace(drawing, with: nil, for: versionID, in: store) }
                        }
                }
                ForEach(images) { image in
                    thumbnail(image, width: 56)
                        .accessibilityLabel(image.name)
                        .overlay(alignment: .topTrailing) {
                            removeButton(image.name) { thread.remove(image, from: versionID, in: store) }
                        }
                }
                if thread.pendingImages > 0 { ProgressView().frame(width: 56, height: 56) }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func thumbnail(_ file: PublishFile, width: CGFloat) -> some View {
        Image(uiImage: file.thumbnail ?? UIImage())
            .resizable()
            .scaledToFill()
            .frame(width: width, height: 56)
            .clipShape(.rect(cornerRadius: 8))
            .contentShape(.rect)
    }

    private func removeButton(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.body)
                .foregroundStyle(.white, .black.opacity(0.6))
                .frame(width: 30, height: 30, alignment: .topTrailing)
                .padding([.top, .trailing], 2)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove \(name)")
        .disabled(thread.isSending)
    }

    // MARK: Attachments

    private func attachments(of comment: Comment) -> some View {
        let images = comment.attachments.filter(\.isImage)
        return VStack(alignment: .leading, spacing: 4) {
            if !images.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72, maximum: 110), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(images) { image in
                        Button {
                            thread.opened = OpenImages(project: store.project.name, images: images, selection: image.id)
                        } label: {
                            RemoteImage(
                                url: store.client.fileThumbnailURL(project: store.project.name, fileID: image.id), maxPixels: 330
                            ) {
                                Image(systemName: "photo").foregroundStyle(.secondary)
                            }
                            .frame(height: 72)
                            .clipShape(.rect(cornerRadius: 8))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(image.name ?? "Image")
                    }
                }
            }
            // Other files can only be attached on the web, and are only listed here.
            ForEach(comment.attachments.filter { !$0.isImage }) { file in
                Label(file.name ?? "File", systemImage: "paperclip")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.top, 2)
    }
}

/// Ties the comment to the frame on screen, or takes it off again. On its own, because it changes with every frame.
private struct FrameLink: View {
    let store: ProjectStore
    let versionID: String
    let playback: Playback

    var body: some View {
        let linked = store.draftFrames[versionID]
        Button {
            if linked == nil {
                playback.pause()
                store.draftFrames[versionID] = playback.frame
            } else {
                store.draftFrames[versionID] = nil
            }
        } label: {
            HStack(spacing: 5) {
                Text("Frame \((linked ?? playback.frame) + 1)").monospacedDigit()
                if linked != nil { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(linked == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(linked == nil ? Color.white.opacity(0.08) : Color.accentColor.opacity(0.2), in: .capsule)
            .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(linked.map { "Remove Link to Frame \($0 + 1)" } ?? "Link to Frame \(playback.frame + 1)")
    }
}

/// Stands out while the video is stopped on the frame of the comment.
private struct CommentBackground: View {
    let playback: Playback
    let frames: ClosedRange<Int>?

    var body: some View {
        ZStack {
            Color(.secondarySystemGroupedBackground)
            if let frames, !playback.isPlaying, frames.contains(playback.frame + 1) { Color.accentColor.opacity(0.13) }
        }
    }
}
