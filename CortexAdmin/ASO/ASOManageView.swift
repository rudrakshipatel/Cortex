import SwiftUI

/// Keyword, category and country management, plus the run log.
struct ASOManageView: View {
    @ObservedObject var aso: ASOService
    @State private var editing: ASOKeyword?
    @State private var showNewKeyword = false
    @State private var showCategories = false
    @State private var showCountries = false
    @State private var confirmDelete: ASOKeyword?
    @State private var error: String?

    private var grouped: [(String, [ASOKeyword])] {
        let byCat = Dictionary(grouping: aso.keywords) { aso.category($0.categoryId)?.name ?? "Uncategorised" }
        let order = aso.categories.map(\.name) + ["Uncategorised"]
        return order.compactMap { name in byCat[name].map { (name, $0.sorted { $0.keyword < $1.keyword }) } }
    }

    var body: some View {
        List {
            Section {
                Button { showNewKeyword = true } label: { Label("Add keyword", systemImage: "plus.circle.fill") }
                Button { showCategories = true } label: { Label("Categories · \(aso.categories.count)", systemImage: "folder") }
                Button { showCountries = true } label: {
                    Label("Countries · \(aso.enabledCountries.count) of \(aso.countries.count) on", systemImage: "globe")
                }
                NavigationLink { ASORunLogView(aso: aso) } label: { Label("Run log", systemImage: "list.bullet.clipboard") }
            }

            if aso.keywords.isEmpty {
                Section { Text("No keywords yet.").foregroundStyle(CX.muted) }
            }
            ForEach(grouped, id: \.0) { name, kws in
                Section("\(name) · \(kws.count)") {
                    ForEach(kws) { k in
                        Button { editing = k } label: { keywordRow(k) }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { confirmDelete = k } label: { Label("Delete", systemImage: "trash") }
                                Button { Task { await aso.refreshNow(keywordId: k.id) } } label: {
                                    Label("Check", systemImage: "arrow.clockwise")
                                }.tint(CX.blue)
                            }
                    }
                }
            }
        }
        .refreshable { await aso.loadAll() }
        .sheet(item: $editing) { k in NavigationStack { ASOKeywordEditor(aso: aso, keyword: k) } }
        .sheet(isPresented: $showNewKeyword) { NavigationStack { ASOKeywordEditor(aso: aso, keyword: nil) } }
        .sheet(isPresented: $showCategories) { NavigationStack { ASOCategoriesView(aso: aso) } }
        .sheet(isPresented: $showCountries) { NavigationStack { ASOCountriesView(aso: aso) } }
        .confirmationDialog("Delete “\(confirmDelete?.keyword ?? "")” and all its ranking history?",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete keyword", role: .destructive) {
                guard let k = confirmDelete else { return }
                Task { do { try await aso.deleteKeyword(k.id) } catch { self.error = ASOService.message(for: error) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("To stop checking but keep history, turn tracking off instead.") }
        .alert("Something went wrong", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
    }

    private func keywordRow(_ k: ASOKeyword) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(k.keyword).font(.system(size: 16, weight: .semibold)).foregroundStyle(k.enabled ? CX.ink : CX.muted)
                HStack(spacing: 4) {
                    ForEach(k.countries.sorted { (aso.country($0)?.sortOrder ?? 0) < (aso.country($1)?.sortOrder ?? 0) }, id: \.self) {
                        Text($0.uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(CX.muted)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(CX.sandLight, in: RoundedRectangle(cornerRadius: 4))
                    }
                    if k.countries.isEmpty { Text("No countries").font(.caption2).foregroundStyle(CX.tomato) }
                }
                Text("Last checked \(ASOFormat.relative(k.lastCheckedAt))").font(.caption2).foregroundStyle(CX.muted)
            }
            Spacer()
            Toggle("Track", isOn: Binding(get: { k.enabled }, set: { v in
                Task { do { try await aso.setKeywordEnabled(k.id, v) } catch { self.error = ASOService.message(for: error) } }
            }))
            .labelsHidden().tint(CX.olive)
            .accessibilityLabel("Track \(k.keyword)")
        }
    }
}

// MARK: - Keyword editor

struct ASOKeywordEditor: View {
    @ObservedObject var aso: ASOService
    let keyword: ASOKeyword?
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var categoryId: String?
    @State private var enabled = true
    @State private var notes = ""
    @State private var countries: Set<String> = []
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("Search term, e.g. clinical simulator", text: $text)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Picker("Category", selection: $categoryId) {
                    Text("Uncategorised").tag(String?.none)
                    ForEach(aso.categories) { Text($0.name).tag(Optional($0.id)) }
                }
                Toggle("Track daily", isOn: $enabled).tint(CX.olive)
            } footer: {
                Text("Checked exactly as typed against Apple's search, in each selected country.")
            }

            Section {
                ForEach(aso.countries) { c in
                    Toggle(isOn: Binding(get: { countries.contains(c.code) },
                                         set: { if $0 { countries.insert(c.code) } else { countries.remove(c.code) } })) {
                        HStack {
                            Text("\(c.flag) \(c.name)")
                            if !c.enabled { Text("paused").font(.caption2).foregroundStyle(CX.muted) }
                        }
                    }
                    .tint(CX.olive)
                }
            } header: {
                HStack {
                    Text("Countries")
                    Spacer()
                    Button("All") { countries = Set(aso.countries.map(\.code)) }.font(.caption.bold())
                }
            }

            Section("Notes") { TextField("Optional", text: $notes, axis: .vertical) }

            if let keyword {
                Section {
                    LabeledContent("Last checked", value: ASOFormat.dateTime(keyword.lastCheckedAt))
                }
            }
            if let error { Section { Text(error).foregroundStyle(CX.tomato).font(.footnote) } }
        }
        .navigationTitle(keyword == nil ? "New keyword" : "Edit keyword")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(text.trimmed.isEmpty || text.trimmed.count > 100 || saving)
            }
        }
        .onAppear {
            if let k = keyword {
                text = k.keyword; categoryId = k.categoryId; enabled = k.enabled
                notes = k.notes ?? ""; countries = Set(k.countries)
            } else {
                countries = Set(aso.enabledCountries.map(\.code))
            }
        }
    }

    private func save() {
        saving = true; error = nil
        Task {
            defer { saving = false }
            do {
                try await aso.saveKeyword(id: keyword?.id, keyword: text, categoryId: categoryId,
                                          enabled: enabled, notes: notes, countries: countries)
                dismiss()
            } catch { self.error = ASOService.message(for: error) }
        }
    }
}

// MARK: - Categories

struct ASOCategoriesView: View {
    @ObservedObject var aso: ASOService
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var renaming: ASOCategory?
    @State private var renameText = ""
    @State private var error: String?

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("New category", text: $newName)
                    Button("Add") {
                        let n = newName; newName = ""
                        Task { do { try await aso.saveCategory(id: nil, name: n) } catch { self.error = ASOService.message(for: error) } }
                    }.disabled(newName.trimmed.isEmpty)
                }
            }
            Section {
                ForEach(aso.categories) { c in
                    let count = aso.keywords.filter { $0.categoryId == c.id }.count
                    Button { renaming = c; renameText = c.name } label: {
                        HStack { Text(c.name).foregroundStyle(CX.ink); Spacer(); Text("\(count)").foregroundStyle(CX.muted) }
                    }
                }
                .onDelete { idx in
                    let ids = idx.map { aso.categories[$0].id }
                    Task { for id in ids { do { try await aso.deleteCategory(id) } catch { self.error = ASOService.message(for: error) } } }
                }
            } footer: {
                Text("Deleting a category keeps its keywords (they become Uncategorised). Tap to rename.")
            }
            if let error { Section { Text(error).foregroundStyle(CX.tomato).font(.footnote) } }
        }
        .navigationTitle("Categories")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .alert("Rename category", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Save") {
                guard let c = renaming else { return }
                let n = renameText
                Task { do { try await aso.saveCategory(id: c.id, name: n) } catch { self.error = ASOService.message(for: error) } }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

// MARK: - Countries

struct ASOCountriesView: View {
    @ObservedObject var aso: ASOService
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var name = ""
    @State private var addToAll = true
    @State private var error: String?

    var body: some View {
        List {
            Section {
                ForEach(aso.countries) { c in
                    Toggle(isOn: Binding(get: { c.enabled }, set: { v in
                        Task { do { try await aso.setCountryEnabled(c.code, v) } catch { self.error = ASOService.message(for: error) } }
                    })) {
                        VStack(alignment: .leading) {
                            Text("\(c.flag) \(c.name)")
                            Text(c.label).font(.caption2.monospaced()).foregroundStyle(CX.muted)
                        }
                    }
                    .tint(CX.olive)
                }
            } footer: {
                Text("Paused countries keep their history but aren't checked.")
            }
            Section {
                TextField("Code (e.g. NZ)", text: $code)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .onChange(of: code) { _, v in code = String(v.prefix(2)).uppercased() }
                TextField("Name (e.g. New Zealand)", text: $name)
                Toggle("Track every keyword here", isOn: $addToAll).tint(CX.olive)
                Button("Add country") {
                    let c = code.lowercased(), n = name
                    Task {
                        do {
                            try await aso.addCountry(code: c, name: n)
                            if addToAll { try await aso.assignCountryToAllKeywords(c) }
                            code = ""; name = ""
                        } catch { self.error = ASOService.message(for: error) }
                    }
                }
                .disabled(code.count != 2 || name.trimmed.isEmpty)
            } header: {
                Text("Add a country")
            } footer: {
                Text("Any App Store storefront, by ISO 3166-1 alpha-2 code.")
            }
            if let error { Section { Text(error).foregroundStyle(CX.tomato).font(.footnote) } }
        }
        .navigationTitle("Countries")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}

// MARK: - Run log

struct ASORunLogView: View {
    @ObservedObject var aso: ASOService

    var body: some View {
        List {
            Section {
                ASORefreshBanner(aso: aso).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                Button { Task { await aso.refreshNow() } } label: {
                    Label("Refresh all keywords now", systemImage: "arrow.clockwise")
                }.disabled(aso.isRefreshing)
            } footer: {
                Text("Scheduled check: every 10 minutes from 02:00–06:00 UTC until every enabled keyword × country has today's result. Failed checks are retried up to 3 times a day.")
            }
            Section("Recent runs") {
                if aso.runs.isEmpty { Text("No runs yet.").foregroundStyle(CX.muted) }
                ForEach(aso.runs) { r in
                    DisclosureGroup {
                        if let note = r.note { Text(note).font(.caption).foregroundStyle(CX.muted) }
                        if let rem = r.remaining, rem > 0 { Text("\(rem) pair\(rem == 1 ? "" : "s") left for a later call").font(.caption) }
                        ForEach(r.errors, id: \.self) { e in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(e.keyword) · \(e.country.uppercased())").font(.caption.bold())
                                Text(e.error).font(.caption).foregroundStyle(CX.tomato)
                            }
                        }
                        if r.errors.isEmpty { Text("No errors.").font(.caption).foregroundStyle(CX.muted) }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(ASOFormat.dateTime(r.startedAt)).font(.system(size: 14, weight: .semibold))
                                Spacer()
                                statusPill(r.status)
                            }
                            Text("\(r.trigger.capitalized) · \(r.checksAttempted) checked · \(r.checksRanked) ranked · \(r.checksNotFound) not found · \(r.checksFailed) failed")
                                .font(.caption).foregroundStyle(CX.muted)
                        }
                    }
                }
            }
        }
        .navigationTitle("Run log")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await aso.loadAll() }
    }

    private func statusPill(_ s: String) -> some View {
        let color: Color = switch s {
            case "succeeded": CX.olive
            case "partial": CX.mustard
            case "running": CX.blue
            default: CX.tomato
        }
        return Text(s.capitalized).font(.caption2.bold()).foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 2).background(color.opacity(0.12), in: Capsule())
    }
}
