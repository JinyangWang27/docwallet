import DocWalletCore
import SwiftData
import SwiftUI

enum StatusFilter: String, CaseIterable, Identifiable {
    case all, attention, valid, expired, noExpiry
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .all: "Any status"
        case .attention: "Expiring soon"
        case .valid: "Valid"
        case .expired: "Expired"
        case .noExpiry: "No expiry date"
        }
    }

    func matches(_ status: ExpiryStatus) -> Bool {
        switch (self, status) {
        case (.all, _), (.attention, .expiringSoon), (.valid, .valid), (.expired, .expired), (.noExpiry, .noExpiry): true
        default: false
        }
    }
}

enum WalletSort: String, CaseIterable, Identifiable {
    case recent, title, expiry
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .recent: "Recently added"
        case .title: "Title"
        case .expiry: "Expiry date"
        }
    }
}

struct WalletView: View {
    @Environment(WalletStore.self) private var store
    @Query(sort: \WalletDocument.createdAt, order: .reverse) private var documents: [WalletDocument]
    @Query(sort: \Holder.createdAt) private var holders: [Holder]
    @State private var search = ""
    /// The person whose documents are shown; `nil` shows everyone's.
    @State private var holderFilter: UUID?
    @State private var statusFilter = StatusFilter.all
    @State private var sort = WalletSort.recent
    @State private var showingAdd = false
    @State private var showingHolders = false
    @State private var showingSettings = false
    @State private var showingTripCheck = false
    @AppStorage(AppSettings.lastBackupKey) private var lastBackup = 0.0
    @AppStorage(AppSettings.backupBannerDismissedKey) private var bannerDismissedAt = 0.0
    @Environment(\.scenePhase) private var scenePhase
    /// Set when the app becomes active, so a snooze that ran out while the app was away is noticed.
    @State private var activeSince = Date.now
    /// Comma-separated ids of collapsed home sections.
    @AppStorage(AppSettings.collapsedSectionsKey) private var collapsedRaw = ""
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The document shown beside the list in the wide (iPad) layout.
    @State private var selectedID: UUID?

    private var isWide: Bool { sizeClass == .regular }
    private var selected: WalletDocument? { documents.first { $0.id == selectedID } }

    private var collapsed: Set<String> { Set(collapsedRaw.split(separator: ",").map(String.init)) }

    private func toggle(_ id: String) {
        var ids = collapsed
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        collapsedRaw = ids.sorted().joined(separator: ",")
    }

    /// The chosen person's documents (everyone's when there is no choice).
    private var scoped: [WalletDocument] {
        guard let holderFilter else { return documents }
        return documents.filter { $0.holder?.id == holderFilter }
    }

    private var isFiltering: Bool { !search.isEmpty || statusFilter != .all }

    private var results: [WalletDocument] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let filtered = scoped.filter { doc in
            statusFilter.matches(doc.expiryStatus)
                // Search covers non-sensitive metadata only; protected values are never indexed.
                && (query.isEmpty || doc.title.localizedCaseInsensitiveContains(query)
                    || doc.type.localizedName.localizedCaseInsensitiveContains(query)
                    || doc.holderName.localizedCaseInsensitiveContains(query))
        }
        return sorted(filtered)
    }

    private func sorted(_ docs: [WalletDocument]) -> [WalletDocument] {
        switch sort {
        case .recent: docs
        case .title: docs.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        // Documents without an expiry date go last.
        case .expiry: docs.sorted { ($0.expiryDate ?? "9999") < ($1.expiryDate ?? "9999") }
        }
    }

    private var attention: [WalletDocument] {
        scoped.filter { $0.expiryStatus.needsAttention }.sorted { ($0.expiryDate ?? "") < ($1.expiryDate ?? "") }
    }

    /// This phone holds the only copy until a backup exists, so say when one is missing or has fallen behind.
    private var backupHint: String? {
        // Reads `activeSince` so returning to the app re-evaluates; the comparison itself uses the current time.
        let now = max(activeSince, Date.now)
        if bannerDismissedAt > 0, now.timeIntervalSince1970 - bannerDismissedAt < AppSettings.backupBannerSnooze {
            return nil
        }
        guard lastBackup > 0 else {
            return documents.count >= 3 ? String(localized: "This phone holds the only copy of your documents.") : nil
        }
        let last = Date(timeIntervalSince1970: lastBackup)
        let changed = (try? store.documentsChanged(since: last)) ?? 0
        guard changed > 0, last < Date.now.addingTimeInterval(-14 * 86_400) else { return nil }
        return String(localized: "\(changed) documents changed since your last backup.")
    }

    var body: some View {
        Group {
            if isWide {
                // iPad and wide windows: the cards beside the chosen document.
                NavigationSplitView {
                    home
                        .navigationSplitViewColumnWidth(min: 320, ideal: 400, max: 520)
                } detail: {
                    NavigationStack {
                        if let selected {
                            DocumentDetailView(document: selected)
                                .id(selected.id)
                        } else {
                            ContentUnavailableView(
                                "Choose a Document", systemImage: "wallet.pass",
                                description: Text("Its details appear here."))
                        }
                    }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                NavigationStack {
                    home.navigationDestination(for: WalletDocument.self) { DocumentDetailView(document: $0) }
                }
            }
        }
        .onChange(of: documents.map(\.id)) { _, ids in
            // A deleted document can't stay open beside the list.
            if let id = selectedID, !ids.contains(id) { selectedID = nil }
        }
        .sheet(isPresented: $showingAdd) { AddDocumentView(preferredHolderID: holderFilter) }
        .sheet(isPresented: $showingHolders) { HoldersView() }
        .sheet(isPresented: $showingSettings) { SettingsView() }
        .sheet(isPresented: $showingTripCheck) { TripCheckView() }
    }

    private var home: some View {
        ScrollView {
            // Not lazy: one document can be in two sections (Needs attention and its category).
            VStack(alignment: .leading, spacing: 12) {
                if documents.isEmpty {
                    emptyState
                } else {
                    if holders.count > 1 { holderSwitch }
                    if isFiltering {
                        resultsSection
                    } else {
                        overviewSections
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(navigationTitle)
        .onChange(of: holders.map(\.id)) { _, ids in
            // A deleted holder must not keep filtering (and hiding) everything.
            if let filter = holderFilter, !ids.contains(filter) || ids.count < 2 { holderFilter = nil }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { activeSince = .now } }
        .searchable(text: $search, prompt: "Search documents")
        .toolbar { toolbar }
    }

    private var navigationTitle: Text {
        // The sidebar has no room for a title between its toolbar groups (it was cut to one letter);
        // the holder chips already show whose documents are listed.
        if isWide { return Text(verbatim: "") }
        if let holder = holders.first(where: { $0.id == holderFilter }) { return Text(holder.name) }
        return Text("Wallet")
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Button { showingSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                .accessibilityIdentifier("settingsButton")
            Button { showingHolders = true } label: { Label("People", systemImage: "person.2") }
                .accessibilityIdentifier("peopleButton")
            Button { showingTripCheck = true } label: { Label("Trip Check", systemImage: "airplane.departure") }
                .accessibilityIdentifier("tripCheckButton")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if !documents.isEmpty {
                Menu {
                    Picker("Status", selection: $statusFilter) {
                        ForEach(StatusFilter.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Sort by", selection: $sort) {
                        ForEach(WalletSort.allCases) { Text($0.title).tag($0) }
                    }
                } label: {
                    Label("Filter and Sort", systemImage: statusFilter == .all
                          ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
            }
            Button { showingAdd = true } label: { Label("Add Document", systemImage: "plus") }
                .accessibilityIdentifier("addDocument")
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Documents Yet", systemImage: "wallet.pass")
        } description: {
            Text("Add a passport, ID card, bank card or certificate. Everything stays on this device.")
        } actions: {
            Button("Add Your First Document") { showingAdd = true }
                .buttonStyle(.borderedProminent)
        }
        .padding(.top, 40)
    }

    /// Whose documents to show: everyone, or one person. The main switch when the wallet holds several people.
    private var holderSwitch: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                HolderChip(name: String(localized: "Everyone"), initials: nil, isOn: holderFilter == nil) {
                    holderFilter = nil
                }
                .accessibilityIdentifier("holder.everyone")
                ForEach(holders) { holder in
                    HolderChip(name: holder.name, initials: HolderChip.initials(of: holder.name), isOn: holderFilter == holder.id) {
                        holderFilter = holder.id
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
        .padding(.horizontal, -16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Show documents of"))
    }

    @ViewBuilder
    private var resultsSection: some View {
        let results = results
        if results.isEmpty {
            if search.isEmpty {
                ContentUnavailableView("No Matching Documents", systemImage: "line.3.horizontal.decrease.circle")
            } else {
                ContentUnavailableView.search(text: search)
            }
        } else {
            SectionHeader(title: Text("\(results.count) documents"))
            ForEach(results) { card($0) }
        }
    }

    @ViewBuilder
    private var overviewSections: some View {
        if let backupHint {
            HStack(alignment: .top) {
                Button { showingSettings = true } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Back Up Your Wallet").font(.headline).foregroundStyle(.primary)
                            Text(backupHint).font(.subheadline).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "externaldrive.badge.exclamationmark").foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 8)
                Button {
                    bannerDismissedAt = Date.now.timeIntervalSince1970
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).imageScale(.large)
                }
                .accessibilityLabel(Text("Dismiss"))
                .accessibilityIdentifier("dismissBackupBanner")
            }
            .buttonStyle(.borderless)
            .padding()
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        if scoped.isEmpty {
            ContentUnavailableView {
                Label("No Documents", systemImage: "person.text.rectangle")
            } description: {
                Text("Nothing has been added for this person yet.")
            } actions: {
                Button("Add Document") { showingAdd = true }.buttonStyle(.bordered)
            }
        }
        if !attention.isEmpty {
            SectionHeader(title: Text("Needs attention"))
            ForEach(attention) { card($0) }
        }
        ForEach(DocumentCategory.all) { category in
            let docs = sorted(scoped.filter { $0.type.category == category })
            if !docs.isEmpty {
                collapsibleSection(id: "category.\(category)", title: Text(category.localizedName), count: docs.count) {
                    ForEach(docs) { card($0) }
                }
            }
        }
    }
}

extension WalletView {
    /// A section whose header taps to show or hide its cards; the state is kept between launches.
    @ViewBuilder
    fileprivate func collapsibleSection<Content: View>(
        id: String, title: Text, count: Int, @ViewBuilder content: () -> Content
    ) -> some View {
        let isCollapsed = collapsed.contains(id)
        Button {
            withAnimation { toggle(id) }
        } label: {
            HStack {
                title
                if isCollapsed { Text(verbatim: "(\(count))").foregroundStyle(.tertiary) }
                Spacer()
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .imageScale(.small)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("section.\(id)")
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isCollapsed ? Text("Collapsed") : Text("Expanded"))
        .font(.headline)
        .foregroundStyle(.secondary)
        .padding(.top, 12)
        if !isCollapsed { content() }
    }

    @ViewBuilder
    fileprivate func card(_ document: WalletDocument) -> some View {
        let card = DocumentCard(document: document, showsHolder: holderFilter == nil)
        if isWide {
            let isSelected = selectedID == document.id
            Button { selectedID = document.id } label: {
                card.overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.primary, lineWidth: isSelected ? 3 : 0)
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            NavigationLink(value: document) { card }
                .buttonStyle(.plain)
        }
    }
}

struct SectionHeader: View {
    let title: Text

    var body: some View {
        title
            .font(.headline)
            .foregroundStyle(.secondary)
            .padding(.top, 12)
            .accessibilityAddTraits(.isHeader)
    }
}

/// One choice in the holder switch: a person (with their initials) or everyone.
struct HolderChip: View {
    let name: String
    let initials: String?
    let isOn: Bool
    let action: () -> Void

    static func initials(of name: String) -> String {
        let words = name.split(separator: " ")
        let letters = words.count > 1 ? [words.first!, words.last!].compactMap(\.first) : Array(name.prefix(2))
        return String(letters).uppercased()
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Group {
                    if let initials {
                        Text(verbatim: initials).font(.caption.weight(.bold))
                    } else {
                        Image(systemName: "person.2.fill").font(.caption)
                    }
                }
                .frame(width: 28, height: 28)
                .background(isOn ? AnyShapeStyle(.white.opacity(0.25)) : AnyShapeStyle(.fill.secondary), in: Circle())
                .accessibilityHidden(true)
                Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
            }
            .padding(.leading, 6)
            .padding(.trailing, 14)
            .padding(.vertical, 6)
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .background(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color(.secondarySystemGroupedBackground)), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
