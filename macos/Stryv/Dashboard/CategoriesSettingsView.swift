import SwiftUI
import StryvCore

/// Settings page header shared by Categories and Rules.
struct SettingsPageHeader<Accessory: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(DashFont.title)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(DashFont.body)
                    .foregroundStyle(Dash.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            accessory
        }
    }
}

/// Categories: rename, recolor, add and delete. Break and Uncategorized are built in and
/// can be renamed and recolored but not deleted.
struct CategoriesSettingsView: View {
    @EnvironmentObject private var tracking: TrackingModel
    @State private var error: String?
    @State private var isAdding = false
    @State private var pendingDelete: ActivityCategory?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                SettingsPageHeader(
                    title: "Categories",
                    subtitle: "What your time counts as. Renaming or recoloring updates every day, past ones included. Changing rules only sorts new activity."
                ) {
                    Button {
                        isAdding = true
                    } label: {
                        Label("New category", systemImage: "plus")
                    }
                    .buttonStyle(DashButtonStyle(kind: .primary))
                    .keyboardShortcut("n", modifiers: .command)
                }

                if let error {
                    DashErrorBanner(message: error) { self.error = nil }
                }

                if isAdding {
                    NewCategoryRow(usedColors: tracking.categories.map(\.colorHex)) { name, hex in
                        try await tracking.saveCategory(name: name, colorHex: hex)
                        isAdding = false
                    } cancel: {
                        isAdding = false
                    }
                }

                VStack(spacing: 0) {
                    ForEach(Array(tracking.categories.enumerated()), id: \.element.id) { index, category in
                        if index > 0 { DashHairline().padding(.leading, 52) }
                        CategoryRow(
                            category: category,
                            ruleCount: tracking.rules.filter { $0.categoryID == category.id }.count,
                            onError: { error = $0 },
                            requestDelete: { pendingDelete = category }
                        )
                    }
                }
                .background(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous).fill(Dash.surface))
                .overlay(RoundedRectangle(cornerRadius: Dash.corner, style: .continuous).strokeBorder(Dash.hairline))
            }
            .padding(.horizontal, 28)
            .padding(.top, 34)
            .padding(.bottom, 28)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog(
            "Delete “\(pendingDelete?.name ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { category in
            Button("Delete category", role: .destructive) {
                Task {
                    do { try await tracking.deleteCategory(id: category.id) } catch { self.error = error.localizedDescription }
                }
            }
        } message: { category in
            let count = tracking.rules.filter { $0.categoryID == category.id }.count
            Text(count == 0
                 ? "Past sessions keep their history."
                 : "\(count) \(count == 1 ? "rule uses" : "rules use") this category. Past sessions keep their history.")
        }
    }
}

private struct CategoryRow: View {
    @EnvironmentObject private var tracking: TrackingModel
    let category: ActivityCategory
    let ruleCount: Int
    let onError: (String) -> Void
    let requestDelete: () -> Void

    @State private var draftName = ""
    @State private var showsColors = false
    @State private var hovering = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Button {
                showsColors.toggle()
            } label: {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(category.color)
                    .frame(width: 24, height: 24)
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.15)))
            }
            .buttonStyle(.plain)
            .help("Change color")
            .accessibilityLabel("Color for \(category.name)")
            .popover(isPresented: $showsColors, arrowEdge: .bottom) {
                ColorChooser(selected: category.colorHex) { hex in
                    save(name: category.name, hex: hex)
                }
                .preferredColorScheme(.dark)
            }

            TextField("Name", text: $draftName)
                .textFieldStyle(.plain)
                .font(DashFont.bodyStrong)
                .focused($nameFocused)
                .onSubmit(commitName)
                .onChange(of: nameFocused) { _, focused in if !focused { commitName() } }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(nameFocused ? Dash.field : (hovering ? Color.white.opacity(0.03) : .clear))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(nameFocused ? Dash.accent.opacity(0.6) : .clear)
                )
                .frame(maxWidth: 280)
                .accessibilityLabel("Category name")

            if category.isSystem {
                Text("Built in")
                    .font(DashFont.caption)
                    .foregroundStyle(Dash.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Dash.field))
                    .help("Built-in categories can be renamed and recolored, but not deleted.")
            }

            Spacer(minLength: 8)

            Text(ruleCount == 0 ? "No rules" : "\(ruleCount) \(ruleCount == 1 ? "rule" : "rules")")
                .font(DashFont.caption)
                .foregroundStyle(Dash.textTertiary)

            if category.isSystem {
                Image(systemName: "lock")
                    .font(.system(size: 11))
                    .foregroundStyle(Dash.textTertiary)
                    .frame(width: 26, height: 26)
                    .help("Built-in categories can't be deleted.")
                    .accessibilityLabel("Can't be deleted")
            } else {
                DashIconButton(systemImage: "trash", label: "Delete \(category.name)", action: requestDelete)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onAppear { draftName = category.name }
        .onChange(of: category.name) { _, name in if !nameFocused { draftName = name } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(category.name)
    }

    private func commitName() {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            draftName = category.name
            return
        }
        guard trimmed != category.name else { return }
        save(name: trimmed, hex: category.colorHex)
    }

    private func save(name: String, hex: String) {
        Task {
            do {
                try await tracking.saveCategory(id: category.id, name: name, colorHex: hex)
            } catch {
                draftName = category.name
                onError(error.localizedDescription)
            }
        }
    }
}

private struct NewCategoryRow: View {
    let usedColors: [String]
    let save: (String, String) async throws -> Void
    let cancel: () -> Void

    @State private var name = ""
    @State private var hex = ""
    @State private var error: String?
    @State private var isSaving = false
    @FocusState private var focused: Bool

    var body: some View {
        DashPanel(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(activityHex: hex))
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                    DashField(placeholder: "Category name, like Writing", text: $name, onSubmit: submit)
                        .focused($focused)
                    Button("Cancel", action: cancel)
                        .buttonStyle(DashButtonStyle())
                        .keyboardShortcut(.cancelAction)
                    Button("Add", action: submit)
                        .buttonStyle(DashButtonStyle(kind: .primary))
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || isSaving)
                }
                ColorChooser(selected: hex, showsCustom: true, inline: true) { hex = $0 }
                if let error {
                    Text(error)
                        .font(DashFont.caption)
                        .foregroundStyle(Color(hex: 0xFF7A6B))
                }
            }
        }
        .onAppear {
            hex = Dash.categorySwatches.first { swatch in !usedColors.contains { $0.caseInsensitiveCompare(swatch) == .orderedSame } }
                ?? Dash.categorySwatches[0]
            focused = true
        }
    }

    private func submit() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSaving else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do { try await save(trimmed, hex) } catch { self.error = error.localizedDescription }
        }
    }
}

/// Swatches tuned for the dark canvas, plus the system color panel for anything else.
struct ColorChooser: View {
    let selected: String
    var showsCustom = true
    var inline = false
    let choose: (String) -> Void

    @State private var custom: Color = .gray

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                ForEach(Dash.categorySwatches, id: \.self) { swatch in
                    let isSelected = swatch.caseInsensitiveCompare(selected) == .orderedSame
                    Button {
                        choose(swatch)
                    } label: {
                        Circle()
                            .fill(Color(activityHex: swatch))
                            .frame(width: 20, height: 20)
                            .overlay(Circle().strokeBorder(Color.white.opacity(isSelected ? 0.95 : 0), lineWidth: 2))
                            .padding(2)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Color \(swatch)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
                if showsCustom {
                    ColorPicker("Custom color", selection: Binding(
                        get: { custom },
                        set: { custom = $0; choose($0.activityHex) }
                    ), supportsOpacity: false)
                    .labelsHidden()
                    .help("Custom color")
                }
            }
        }
        .padding(inline ? 0 : 12)
        .onAppear { custom = Color(activityHex: selected) }
    }
}
