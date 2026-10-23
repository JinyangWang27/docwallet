import SwiftData
import SwiftUI

struct OnboardingView: View {
    @Environment(WalletStore.self) private var store
    @State private var name = ""
    @State private var failed = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: "wallet.pass.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("DocWallet").font(.largeTitle.bold())
                Text("Your boring important stuff organized.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("What should we call you?").font(.headline)
                TextField("Your name", text: $name)
                    .textContentType(.givenName)
                    .submitLabel(.done)
                    .focused($focused)
                    .padding(12)
                    .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 12))
                    .onSubmit(create)
                    .accessibilityIdentifier("onboardingName")
                Text("You can add family members later.").font(.footnote).foregroundStyle(.secondary)
            }
            Button(action: create) {
                Text("Get Started").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityIdentifier("getStarted")
            Spacer()
            Label("Stored only on this device. No account, no tracking.", systemImage: "lock.shield")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(maxWidth: 500)
        .alert("Couldn't create your profile", isPresented: $failed) { Button("OK", role: .cancel) {} }
    }

    private func create() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do { try store.createHolder(name: name) } catch { failed = true }
    }
}

struct HoldersView: View {
    @Environment(WalletStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Holder.createdAt) private var holders: [Holder]
    @State private var editing: HolderEditTarget?
    @State private var pendingDelete: Holder?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(holders) { holder in
                        Button { editing = .existing(holder) } label: {
                            HStack {
                                Image(systemName: "person.crop.circle.fill").font(.title2).foregroundStyle(.tint)
                                VStack(alignment: .leading) {
                                    Text(holder.name).foregroundStyle(.primary)
                                    Text("\(holder.documents.count) documents").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .swipeActions {
                            // Keep at least one person so new documents always have a holder.
                            if holders.count > 1 {
                                Button("Delete", role: .destructive) { pendingDelete = holder }
                            }
                        }
                    }
                } footer: {
                    Text("Every document belongs to a person. Add family members to keep their documents apart.")
                }
            }
            .navigationTitle("People")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { editing = .new } label: { Label("Add Person", systemImage: "person.badge.plus") }
                }
            }
            .sheet(item: $editing) { HolderEditor(target: $0) }
            .confirmationDialog(
                "Delete \(pendingDelete?.name ?? "")?",
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                titleVisibility: .visible
            ) {
                Button("Delete Person and Documents", role: .destructive) {
                    if let holder = pendingDelete { try? store.deleteHolder(holder) }
                }
            } message: {
                Text("This also deletes their \(pendingDelete?.documents.count ?? 0) documents and attachments from this device.")
            }
        }
    }
}

enum HolderEditTarget: Identifiable {
    case new
    case existing(Holder)

    var id: String {
        switch self {
        case .new: "new"
        case .existing(let h): h.id.uuidString
        }
    }
}

struct HolderEditor: View {
    @Environment(WalletStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Holder.createdAt) private var holders: [Holder]
    let target: HolderEditTarget
    @State private var name = ""
    @State private var notes = ""
    @State private var aliases: [String] = []
    @State private var pendingMerge: Holder?
    @State private var failed = false

    private var existing: Holder? {
        if case .existing(let h) = target { h } else { nil }
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                TextField("Notes (optional)", text: $notes, axis: .vertical).lineLimit(2...4)
                if !aliases.isEmpty {
                    Section {
                        ForEach(aliases, id: \.self) { Text($0) }
                            .onDelete { aliases.remove(atOffsets: $0) }
                    } header: {
                        Text("Other Names")
                    } footer: {
                        Text("Scans with any of these names are matched to this person.")
                    }
                }
                if let holder = existing {
                    let others = holders.filter { $0.id != holder.id }
                    if !others.isEmpty {
                        Section {
                            Menu("Combine with Another Person…") {
                                ForEach(others) { other in
                                    Button(other.name) { pendingMerge = other }
                                }
                            }
                        } footer: {
                            Text("Moves the other person's documents here and keeps their name as another name.")
                        }
                    }
                }
            }
            .confirmationDialog(
                "Combine \(pendingMerge?.name ?? "") into \(existing?.name ?? "")?",
                isPresented: Binding(get: { pendingMerge != nil }, set: { if !$0 { pendingMerge = nil } }),
                titleVisibility: .visible
            ) {
                Button("Combine") { merge() }
            } message: {
                Text("Their \(pendingMerge?.documents.count ?? 0) documents move to \(existing?.name ?? ""), and \(pendingMerge?.name ?? "") is removed from People.")
            }
            .navigationTitle({ if case .new = target { "New Person" } else { "Edit Person" } }())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                if case .existing(let h) = target {
                    name = h.name
                    notes = h.notes
                    aliases = h.aliases
                }
            }
            .alert("Couldn't save", isPresented: $failed) { Button("OK", role: .cancel) {} }
        }
        .presentationDetents([.medium, .large])
    }

    private func merge() {
        guard let source = pendingMerge, let holder = existing else { return }
        // Keep unsaved edits: add only what the merge brings in to the names and notes being edited.
        let incoming = [source.name] + source.aliases
        let incomingNotes = source.notes
        do {
            try store.mergeHolder(source, into: holder)
            aliases += incoming.filter { !aliases.contains($0) && $0 != name.trimmingCharacters(in: .whitespacesAndNewlines) }
            notes = WalletStore.combinedNotes(notes, incomingNotes)
        } catch {
            failed = true
        }
    }

    private func save() {
        do {
            switch target {
            case .new: try store.createHolder(name: name, notes: notes)
            case .existing(let h): try store.updateHolder(h, name: name, notes: notes, aliases: aliases)
            }
            dismiss()
        } catch {
            failed = true
        }
    }
}
