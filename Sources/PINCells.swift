import SwiftUI

enum PINRow: Hashable { case pin, confirmation }

/// One secure field handles typing, paste, deletion, keyboard focus and VoiceOver.
struct PINCells: View {
    let label: String
    @Binding var digits: String
    @Binding var focus: PINRow?
    var row: PINRow = .pin
    var onReturn: () -> Void

    var body: some View {
        PINTextField(label: label, digits: $digits, focus: $focus, row: row, onReturn: onReturn)
            // Keep the native editor and its focus ring behind the first opaque slot.
            // The gaps between slots then show the actual window or sheet material.
            .frame(width: 28, height: 22)
            .padding(.leading, 9)
            .frame(width: 208, height: 48, alignment: .leading)
            .overlay {
                HStack(spacing: 8) {
                    ForEach(0..<FacePIN.length, id: \.self) { index in
                        let active = focus == row && index == min(digits.count, FacePIN.length - 1)
                        RoundedRectangle(cornerRadius: 9)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .overlay {
                                RoundedRectangle(cornerRadius: 9)
                                    .strokeBorder(active ? Color.accentColor : .primary.opacity(0.2),
                                                  lineWidth: active ? 2 : 1)
                            }
                            .overlay {
                                if index < digits.count {
                                    Circle().fill(.primary).frame(width: 9, height: 9)
                                }
                            }
                    }
                }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { focus = row })
            .accessibilityLabel(label)
    }
}

private struct PINTextField: NSViewRepresentable {
    let label: String
    @Binding var digits: String
    @Binding var focus: PINRow?
    let row: PINRow
    let onReturn: () -> Void

    final class Field: NSSecureTextField {
        var wantsFocus = false
        var didFocus: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if wantsFocus { requestFocus() }
        }

        func requestFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self, wantsFocus, let window, currentEditor() == nil else { return }
                window.makeFirstResponder(self)
            }
        }

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { didFocus?() }
            return accepted
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PINTextField
        init(_ parent: PINTextField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? Field else { return }
            let value = String(field.stringValue.filter { $0.isASCII && $0.isNumber }.prefix(FacePIN.length))
            if value != field.stringValue {
                if let editor = field.currentEditor() { editor.string = value }
                field.stringValue = value
            }
            parent.digits = value
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            if parent.focus == parent.row { parent.focus = nil }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            parent.onReturn()
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.didFocus = { [weak coordinator = context.coordinator] in
            guard let coordinator, coordinator.parent.focus != coordinator.parent.row else { return }
            coordinator.parent.focus = coordinator.parent.row
        }
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.setAccessibilityLabel(label)
        field.isEnabled = context.environment.isEnabled
        if field.stringValue != digits { field.stringValue = digits }
        let wantsFocus = focus == row
        if wantsFocus != field.wantsFocus {
            field.wantsFocus = wantsFocus
            if wantsFocus { field.requestFocus() }
        }
    }
}
