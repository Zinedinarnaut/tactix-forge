import SwiftUI
import TACTIXForgeEngine

struct ReplacementReview: View {
    let workspace: Workspace
    let plan: ProjectReplacement
    @State private var selected = Set<String>()
    @State private var applying = false
    @Environment(\.dismiss) private var dismiss

    private func reason(_ file: ProjectReplacement.File) -> String? {
        guard let stamp = file.stamp else { return "Changed or unavailable" }
        let url = file.url
        if let doc = workspace.docs[url] {
            if doc.saving || doc.dirty { return "Unsaved work" }
            if doc.stamp != stamp { return "Changed on disk" }
        }
        return nil
    }

    private var eligible: [ProjectReplacement.File] { plan.files.filter { reason($0) == nil } }

    var body: some View {
        let available = eligible
        let included = available.filter { selected.contains($0.path) }
        let count = included.reduce(0) { $0 + $1.hits.count }
        VStack(alignment: .leading, spacing: 12) {
            Text("Review Replacements").font(.title3.bold())
            HStack {
                Text(plan.query).strikethrough().foregroundStyle(.red)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Text(plan.text.isEmpty ? "Remove matches" : plan.text).foregroundStyle(.green)
            }.font(.system(.body, design: .monospaced)).lineLimit(2)
            Text("Apply opens unsaved changes in editor tabs. Save or undo each file separately.")
                .foregroundStyle(.secondary)
            if plan.truncated {
                Text("Only the first 500 search results are included.").foregroundStyle(.orange)
            }
            if plan.files.isEmpty {
                ContentUnavailableView("No changes", systemImage: "checkmark.circle",
                                       description: Text("All matches already have the requested spelling."))
            } else {
                List {
                    ForEach(plan.files) { file in
                        let disabled = reason(file)
                        Section {
                            ForEach(file.hits) { hit in
                                HStack(spacing: 10) {
                                    Text("\(hit.line + 1):\(hit.column + 1)")
                                        .foregroundStyle(.secondary).monospacedDigit().frame(minWidth: 58, alignment: .trailing)
                                    Text(hit.preview).lineLimit(1).truncationMode(.middle)
                                }.font(.system(.caption, design: .monospaced))
                            }
                        } header: {
                            HStack {
                                Toggle(file.path, isOn: Binding(get: { selected.contains(file.path) && disabled == nil },
                                    set: { checked in
                                        if checked { selected.insert(file.path) } else { selected.remove(file.path) }
                                    }))
                                    .toggleStyle(.checkbox).disabled(disabled != nil)
                                Spacer()
                                if let disabled { Text(disabled).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }.listStyle(.inset(alternatesRowBackgrounds: true))
            }
            if !included.isEmpty && !plan.fits(included) {
                Text("Select up to 32 files and 16 MiB of changes at a time.").foregroundStyle(.orange)
            }
            HStack {
                if !available.isEmpty {
                    Button(included.count == available.count ? "Deselect All" : "Select All") {
                        selected = included.count == available.count ? [] : Set(available.map(\.path))
                    }
                }
                Text("\(count) changes in \(included.count) files").foregroundStyle(.secondary)
                Spacer()
                if applying { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply to Tabs") {
                    applying = true
                    let paths = Set(included.map(\.path))
                    Task {
                        let skipped = await workspace.applyReplacement(plan, selected: paths)
                        dismiss()
                        if !skipped.isEmpty {
                            workspace.message = "Skipped files that changed or could not be edited.\n" + skipped.joined(separator: "\n")
                        }
                    }
                }.keyboardShortcut(.defaultAction).disabled(!plan.fits(included))
            }
        }
        .padding(18).frame(width: 680, height: 490)
        .disabled(applying).interactiveDismissDisabled(applying)
        .onAppear { if plan.fits(available) { selected = Set(available.map(\.path)) } }
    }
}
