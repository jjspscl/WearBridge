import Contacts
import ContactsUI
import SwiftUI

/// System contact picker. It runs out of process, so no broad Contacts permission is requested.
/// Only the single chosen contact and phone number are returned.
struct ToolContactPicker: UIViewControllerRepresentable {
    let onPick: (_ name: String, _ number: String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> CNContactPickerViewController {
        let picker = CNContactPickerViewController()
        picker.displayedPropertyKeys = [CNContactPhoneNumbersKey]
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: CNContactPickerViewController, context: Context) {}

    final class Coordinator: NSObject, CNContactPickerDelegate {
        private let onPick: (_ name: String, _ number: String) -> Void

        init(onPick: @escaping (_ name: String, _ number: String) -> Void) {
            self.onPick = onPick
        }

        func contactPicker(_ picker: CNContactPickerViewController, didSelect contactProperty: CNContactProperty) {
            guard let phone = contactProperty.value as? CNPhoneNumber else { return }
            let fullName = CNContactFormatter.descriptorForRequiredKeys(for: .fullName)
            let contact = contactProperty.contact
            let name = contact.areKeysAvailable([fullName])
                ? CNContactFormatter.string(from: contact, style: .fullName) ?? phone.stringValue
                : phone.stringValue
            onPick(name, phone.stringValue)
        }
    }
}
