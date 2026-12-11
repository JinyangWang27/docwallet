import DocWalletCore
import SwiftData
import SwiftUI

/// "Will my documents still be valid on this date?" The rule itself (including the six months many
/// countries ask of a passport) is the core's `trip_validity`.
struct TripCheckView: View {
    @Environment(\.dismiss) private var dismiss
    @Query private var documents: [WalletDocument]
    @Query(sort: \Holder.createdAt) private var holders: [Holder]
    @State private var tripDate = Date.now
    @State private var holderFilter: UUID?
    /// The core's `IsoDate` has four-digit years; a later day would fail to cross the FFI and crash.
    private static let latestTripDate = ISODay.date(from: "9999-12-31") ?? .distantFuture

    private struct Entry: Identifiable {
        let document: WalletDocument
        let expiry: String
        let validity: TripValidity
        var id: UUID { document.id }
    }

    private var entries: [Entry] {
        let trip = ISODay.string(from: tripDate)
        return documents
            .filter { holderFilter == nil || $0.holder?.id == holderFilter }
            .compactMap { doc in
                guard let expiry = doc.expiryDate else { return nil }
                let validity = tripValidity(documentType: doc.type, expiry: expiry, tripDate: trip)
                return Entry(document: doc, expiry: expiry, validity: validity)
            }
            .sorted { $0.expiry < $1.expiry }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    DatePicker("Trip date", selection: $tripDate, in: Date.now...Self.latestTripDate, displayedComponents: .date)
                    if holders.count > 1 {
                        Picker("Person", selection: $holderFilter) {
                            Text("Everyone").tag(UUID?.none)
                            ForEach(holders) { Text($0.name).tag(Optional($0.id)) }
                        }
                    }
                } footer: {
                    Text("Many countries only admit travellers whose passport is valid for six more months. Check the entry rules for your destination.")
                }

                let entries = entries
                if entries.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing to Check", systemImage: "airplane.departure")
                    } description: {
                        Text("Documents with an expiry date appear here.")
                    }
                    .listRowBackground(Color.clear)
                } else {
                    section("Expired by then", entries.filter { $0.validity == .expiredBeforeTrip })
                    section("Less than six months left", entries.filter { if case .shortValidity = $0.validity { true } else { false } })
                    section("Valid for the trip", entries.filter { if case .valid = $0.validity { true } else { false } })
                }
            }
            .navigationTitle("Trip Check")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, _ entries: [Entry]) -> some View {
        if !entries.isEmpty {
            Section(title) {
                ForEach(entries) { entry in
                    HStack(spacing: 12) {
                        DocumentIcon(type: entry.document.type)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.document.title).font(.headline).lineLimit(1)
                            Text(verbatim: "\(entry.document.holderName) · \(ISODay.display(entry.expiry))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: symbol(entry.validity))
                            .foregroundStyle(color(entry.validity))
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func symbol(_ validity: TripValidity) -> String {
        switch validity {
        case .expiredBeforeTrip: "xmark.circle.fill"
        case .shortValidity: "exclamationmark.triangle.fill"
        case .valid, .noExpiry: "checkmark.circle.fill"
        }
    }

    private func color(_ validity: TripValidity) -> Color {
        switch validity {
        case .expiredBeforeTrip: .red
        case .shortValidity: .orange
        case .valid, .noExpiry: .green
        }
    }
}
