import SwiftUI

/// Reminder lead time: the preset choices, any custom value already set, and "Custom…" to type a number of
/// days (`AppSettings.customReminderRange`).
struct ReminderDaysPicker: View {
    let title: Text
    @Binding var days: Int?
    let allowsOff: Bool
    /// Label for a number of days, e.g. "30 days before expiry".
    let label: (Int) -> Text

    /// Picker tag for "Custom…": never stored, it only opens the prompt.
    private static let customTag = -1

    @State private var showingCustom = false
    @State private var customText = ""

    init(
        title: LocalizedStringKey, days: Binding<Int?>, allowsOff: Bool, label: @escaping (Int) -> Text
    ) {
        self.init(title: Text(title), days: days, allowsOff: allowsOff, label: label)
    }

    init(title: Text, days: Binding<Int?>, allowsOff: Bool, label: @escaping (Int) -> Text) {
        self.title = title
        _days = days
        self.allowsOff = allowsOff
        self.label = label
    }

    private var choices: [Int] {
        guard let days, !AppSettings.reminderChoices.contains(days) else { return AppSettings.reminderChoices }
        return (AppSettings.reminderChoices + [days]).sorted()
    }

    private var customValue: Int? {
        Int(customText.trimmingCharacters(in: .whitespaces)).flatMap {
            AppSettings.customReminderRange.contains($0) ? $0 : nil
        }
    }

    var body: some View {
        Picker(selection: Binding<Int?>(
            get: { days },
            set: { new in
                if new == Self.customTag {
                    customText = ""  // start empty: typing a number shouldn't mean deleting the old one first
                    showingCustom = true
                } else {
                    days = new
                }
            }
        )) {
            if allowsOff { Text("Off").tag(Int?.none) }
            ForEach(choices, id: \.self) { label($0).tag(Int?.some($0)) }
            Text("Custom…").tag(Int?.some(Self.customTag))
        } label: {
            title
        }
        .alert("Custom Reminder", isPresented: $showingCustom) {
            TextField("Days before expiry", text: $customText)
                .keyboardType(.numberPad)
                .accessibilityIdentifier("customReminderDays")
            Button("Cancel", role: .cancel) {}
            Button("Set") { if let customValue { days = customValue } }
                .disabled(customValue == nil)
        } message: {
            Text("Enter a number of days from \(AppSettings.customReminderRange.lowerBound) to \(AppSettings.customReminderRange.upperBound).")
        }
    }
}
