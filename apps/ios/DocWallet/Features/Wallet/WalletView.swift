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
    @State private var holderFilter: UUID?
    @State private var categoryFilter: DocumentCategory?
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
    /// Comma-separated ids of collapsed home sections. "Recently added" repeats documents listed below it, so it
    /// starts collapsed.
    @AppStorage(AppSettings.collapsedSectionsKey) private var collapsedRaw = WalletView.recentSectionID

    static let recentSectionID = "recent"

    private var collapsed: Set<String> { Set(collapsedRaw.split(separator: ",").map(String.init)) }

    private func toggle(_ id: String) {
        var ids = collapsed
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        collapsedRaw = ids.sorted().joined(separator: ",")
    }

    private var isFiltering: Bool {
        !search.isEmpty || holderFilter != nil || categoryFilter != nil || statusFilter != .all
    }

    private var results: [WalletDocument] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let filtered = documents.filter { doc in
            (holderFilter == nil || doc.holder?.id == holderFilter)
                && (categoryFilter == nil || doc.type.category == categoryFilter)
                && statusFilter.matches(doc.expiryStatus)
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
        documents.filter { $0.expiryStatus.needsAttention }.sorted { ($0.expiryDate ?? "") < ($1.expiryDate ?? "") }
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
        NavigationStack {
            ScrollView {
                // Not lazy: one document can be in two sections (Needs attention and its category).
                VStack(alignment: .leading, spacing: 12) {
                    if documents.isEmpty {
                        emptyState
                    } else {
                        filterChips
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
            .navigationTitle("Wallet")
            .onChange(of: holders.map(\.id)) { _, ids in
                // A deleted holder must not keep filtering (and hiding) everything.
                if let filter = holderFilter, !ids.contains(filter) { holderFilter = nil }
            }
            .onChange(of: Set(documents.map(\.type.category))) { _, categories in
                // Same for a category whose last document was deleted: its chip is gone too.
                if let filter = categoryFilter, !categories.contains(filter) { categoryFilter = nil }
            }
            .onChange(of: scenePhase) { _, phase in if phase == .active { activeSince = .now } }
            .searchable(text: $search, prompt: "Search documents")
            .navigationDestination(for: WalletDocument.self) { DocumentDetailView(document: $0) }
            .toolbar { toolbar }
            .sheet(isPresented: $showingAdd) { AddDocumentView(preferredHolderID: holderFilter) }
            .sheet(isPresented: $showingHolders) { HoldersView() }
            .sheet(isPresented: $showingSettings) { SettingsView() }
            .sheet(isPresented: $showingTripCheck) { TripCheckView() }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Button { showingHolders = true } label: { Label("People", systemImage: "person.2") }
                Button { showingTripCheck = true } label: { Label("Trip Check", systemImage: "airplane.departure") }
                Button { showingSettings = true } label: { Label("Settings", systemImage: "gear") }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .accessibilityIdentifier("moreMenu")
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

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if holders.count > 1 {
                        ForEach(holders) { holder in
                            Chip(title: holder.name, systemImage: "person", isOn: holderFilter == holder.id) {
                                holderFilter = holderFilter == holder.id ? nil : holder.id
                            }
                        }
                        Divider().frame(height: 20)
                    }
                    ForEach(DocumentCategory.all.filter { c in documents.contains { $0.type.category == c } }) { category in
                        Chip(title: category.localizedName, systemImage: nil, isOn: categoryFilter == category) {
                            categoryFilter = categoryFilter == category ? nil : category
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
            .padding(.horizontal, -16)
    }

    @ViewBuilder
    private var resultsSection: some View {
        let results = results
        if results.isEmpty {
            ContentUnavailableView.search(text: search)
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
        if !attention.isEmpty {
            SectionHeader(title: Text("Needs attention"))
            ForEach(attention) { card($0) }
        }
        if documents.count > 3 {
            collapsibleSection(id: Self.recentSectionID, title: Text("Recently added"), count: 3) {
                ForEach(documents.prefix(3)) { card($0) }
            }
        }
        ForEach(DocumentCategory.all) { category in
            let docs = sorted(documents.filter { $0.type.category == category })
            if !docs.isEmpty {
                collapsibleSection(id: "category.\(category)", title: Text(category.localizedName), count: docs.count) {
                    ForEach(docs) { card($0) }
                }
            }
        }
    }
}

extension WalletView {
    /// A section whose header taps to show or hide its rows; the state is kept between launches.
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

    fileprivate func card(_ document: WalletDocument) -> some View {
        NavigationLink(value: document) {
            DocumentCard(document: document)
        }
        .buttonStyle(.plain)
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

struct Chip: View {
    let title: String
    let systemImage: String?
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.fill.tertiary), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
