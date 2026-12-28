import SwiftUI

extension View {
    /// Changes and deletes sent comments. On the page and not on the comments, because those go away when the iPhone is
    /// turned.
    func sentComments(_ thread: CommentThread, fail: @escaping (String) -> Void) -> some View {
        modifier(SentComments(thread: thread, fail: fail))
    }
}

private struct SentComments: ViewModifier {
    @Bindable var thread: CommentThread
    let fail: (String) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(item: $thread.editing) { CommentEditor(thread: thread, sent: $0) }
            .alert(
                "Delete this comment?", isPresented: Binding { thread.deleting != nil } set: { if !$0 { thread.deleting = nil } },
                presenting: thread.deleting
            ) { sent in
                Button("Delete", role: .destructive) {
                    Task {
                        do { try await thread.delete(sent) } catch { fail(error.localizedDescription) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { sent in
                Text(sent.comment.attachments.isEmpty
                    ? "It is deleted in AYON for everyone." : "It is deleted in AYON for everyone, with its pictures.")
            }
    }
}

/// Changes the text of a sent comment.
private struct CommentEditor: View {
    let thread: CommentThread
    let sent: CommentThread.Sent
    @State private var text: String
    @State private var isSaving = false
    @State private var failure: String?
    @FocusState private var isWriting: Bool
    @Environment(\.dismiss) private var dismiss

    init(thread: CommentThread, sent: CommentThread.Sent) {
        self.thread = thread
        self.sent = sent
        _text = State(initialValue: sent.comment.body)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isChanged: Bool { trimmed != sent.comment.body.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                TextField("Comment", text: $text, axis: .vertical)
                    .font(.subheadline)
                    .focused($isWriting)
                    .disabled(isSaving)
                    .padding(14)
                    .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
                    .padding(.horizontal)
                if !sent.comment.attachments.isEmpty {
                    Text("Its pictures stay as they are.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
            }
            .navigationTitle("Edit Comment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(isSaving) }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save", action: save)
                            // Without pictures, an empty comment would be nothing at all.
                            .disabled(!isChanged || trimmed.isEmpty && sent.comment.attachments.isEmpty)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(isChanged || isSaving)
        .onAppear { isWriting = true }
        .alert("Could Not Save", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
        } message: {
            Text(failure ?? "")
        }
    }

    private func save() {
        isSaving = true
        Task {
            do {
                try await thread.edit(sent, text: trimmed)
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
            isSaving = false
        }
    }
}
