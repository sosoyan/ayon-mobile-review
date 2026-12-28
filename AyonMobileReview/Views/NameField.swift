import SwiftUI

/// A text field that does not accept spaces. SwiftUI's can only remove them afterwards, which loses letters that are
/// typed meanwhile.
struct NameField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    @Binding var isTyping: Bool

    /// Text to insert, without spaces around it and with underscores between words, like in names of files.
    nonisolated static func withoutSpaces(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).replacing(/\s+/, with: "_")
    }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
        field.font = .preferredFont(forTextStyle: .footnote)
        field.adjustsFontForContentSizeCategory = true
        field.textAlignment = .right
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartInsertDeleteType = .no
        field.returnKeyType = .done
        field.accessibilityLabel = "Name"
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.field = self
        field.placeholder = placeholder
        if field.text != text { field.text = text }
        guard field.isFirstResponder != isTyping else { return }
        // Not during the update, because it changes the state of the views.
        Task {
            let isTyping = context.coordinator.field.isTyping
            if isTyping, !field.isFirstResponder {
                field.becomeFirstResponder()
                // The app asks for another name then, so typing replaces the current one.
                field.selectAll(nil)
            }
            if !isTyping, field.isFirstResponder { field.resignFirstResponder() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(field: self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var field: NameField

        init(field: NameField) { self.field = field }

        @objc func changed(_ view: UITextField) { field.text = view.text ?? "" }

        func textFieldDidBeginEditing(_ view: UITextField) { field.isTyping = true }
        func textFieldDidEndEditing(_ view: UITextField) { field.isTyping = false }

        func textFieldShouldReturn(_ view: UITextField) -> Bool {
            view.resignFirstResponder()
            return false
        }

        func textField(_ view: UITextField, shouldChangeCharactersIn range: NSRange, replacementString text: String) -> Bool {
            guard text.contains(where: \.isWhitespace) else { return true }
            let allowed = NameField.withoutSpaces(text)
            if !allowed.isEmpty, let start = view.position(from: view.beginningOfDocument, offset: range.location),
                let end = view.position(from: start, offset: range.length),
                let selection = view.textRange(from: start, to: end)
            {
                view.replace(selection, withText: allowed)
                changed(view)
                // Pasting moves the cursor once more after this.
                Task {
                    guard let end = view.position(from: view.beginningOfDocument, offset: range.location + allowed.utf16.count)
                    else { return }
                    view.selectedTextRange = view.textRange(from: end, to: end)
                }
            }
            return false
        }
    }
}
