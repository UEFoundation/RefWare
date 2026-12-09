import AppKit
import RefWareCore
import SwiftUI
import UniformTypeIdentifiers

// Reorganizing the library: renaming projects and sub-projects, filing and moving records,
// and importing PDFs straight into a project or sub-project. Claims, quotes and PDFs never
// move — only the labels that group them — and every change is logged.

/// A place records can be filed: a project, or one of its sub-projects.
struct Place: Hashable {
    var project: String
    var subproject: String?
    var label: String { subproject.map { "\(project) › \($0)" } ?? project }
}

extension LibraryStore {
    var places: [Place] {
        projectNames.flatMap { p in [Place(project: p)] + (library.projects[p]?.subprojects ?? []).map { Place(project: p, subproject: $0) } }
    }

    /// Where these records are "from" for a move: the project and sub-project being viewed, if
    /// they're in it; else the one project they share.
    func source(of ids: [IDI]) -> Place? {
        let refs = ids.compactMap { library[$0] }
        guard !refs.isEmpty else { return nil }
        if let p = project, refs.allSatisfy({ r in r.projects.contains { $0.project == p } }) {
            if let s = subproject, refs.allSatisfy({ r in r.projects.first { $0.project == p }?.subprojects.contains(s) ?? false }) {
                return Place(project: p, subproject: s)
            }
            return Place(project: p)
        }
        let shared = refs.map { Set($0.projects.map(\.project)) }.reduce(Set(refs[0].projects.map(\.project))) { $0.intersection($1) }
        return shared.count == 1 ? Place(project: shared.first!) : nil
    }

    func ask(_ title: String, _ info: String, value: String, placeholder: String = "", button: String) -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = value
        field.placeholderString = placeholder
        a.accessoryView = field
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        a.layout()
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let s = field.stringValue.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    func confirm(_ title: String, _ info: String, button: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    // MARK: Projects and sub-projects

    func renameProject(_ old: String) {
        guard let index = library.projects[old] else { return }
        let n = LibraryInsights(library: library, history: history, project: old).references.count
        guard let raw = ask("Rename project \(old)", "Its \(n) records, \(index.claims.count) claims, \(index.quotes.count) verified quotes, sub-projects and history all come along. Nothing is deleted, and a backup is saved first.",
                            value: old, placeholder: "UEF-XXXX", button: "Rename") else { return }
        let new = raw.uppercased()
        guard new != old else { return }
        let backup: String
        do { backup = try Library.backup(at: libURL, reason: "before-rename-\(old)") } catch { message = "Couldn't save a backup first, so nothing was changed: \(error)"; return }
        var result: ProjectRenameResult?
        guard mutate({ lib in
            result = try lib.renameProject(old, to: new)
            return ""
        }), let r = result else { return }
        var moved = 0
        try? History.update(forLibraryAt: libURL) { moved = $0.renameProject(old, to: new) }
        record(HistoryEvent(kind: .projectEdited, project: new, title: "Project \(old) renamed \(new)"))
        var cfg = RefWareConfig.loadSaved()
        if cfg.project == old { cfg.project = new; try? cfg.save() }
        if project == old { project = new }
        message = "Renamed \(old) → \(new): \(r.records) records, \(r.claims) claims and \(r.quotes) verified quotes came along; \(moved) history entries now list \(new). Backup: Backups/\(backup)."
    }

    func addSubproject(to p: String) {
        guard let s = ask("New sub-project in \(p)", "Then file records in it: right-click them, or use the record's Projects section.", value: "", placeholder: "e.g. Section 1.3, Talk deck", button: "Add") else { return }
        if mutate({ lib in
            guard var index = lib.projects[p] else { throw ProjectEditError.unknownProject(p) }
            guard !index.subprojects.contains(s) else { throw ProjectEditError.subprojectExists(s, project: p) }
            index.subprojects.append(s)
            lib.projects[p] = index
            return "Sub-project “\(s)” added to \(p)."
        }) {
            record(HistoryEvent(kind: .projectEdited, project: p, subproject: s, title: "Sub-project “\(s)” added"))
            project = p; subproject = s
        }
    }

    func renameSubproject(_ s: String, in p: String) {
        guard let new = ask("Rename sub-project “\(s)”", "Its records and claims in \(p) come along.", value: s, button: "Rename"), new != s else { return }
        if mutate({ lib in
            let r = try lib.renameSubproject(s, to: new, in: p)
            return "Renamed “\(s)” → “\(new)” in \(p): \(r.records) records and \(r.claims) claims."
        }) {
            try? History.update(forLibraryAt: libURL) { _ = $0.renameSubproject(s, to: new, in: p) }
            record(HistoryEvent(kind: .projectEdited, project: p, subproject: new, title: "Sub-project “\(s)” renamed “\(new)”"))
            if project == p, subproject == s { subproject = new }
        }
    }

    func removeSubproject(_ s: String, from p: String) {
        let n = LibraryInsights(library: library, history: history, project: p, subproject: s).references.count
        guard confirm("Remove the sub-project “\(s)”?", "Its \(n) records and its claims stay in \(p); only the “\(s)” label goes.", button: "Remove") else { return }
        if mutate({ lib in
            let r = try lib.removeSubproject(s, from: p)
            return "Removed “\(s)”; its \(r.records) records and \(r.claims) claims stay in \(p)."
        }) {
            record(HistoryEvent(kind: .projectEdited, project: p, title: "Sub-project “\(s)” removed"))
            if project == p, subproject == s { subproject = nil }
        }
    }

    func isEmptyProject(_ p: String) -> Bool {
        guard let index = library.projects[p] else { return false }
        return index.claims.isEmpty && index.quotes.isEmpty && LibraryInsights(library: library, history: history, project: p).references.isEmpty
    }

    func removeEmptyProject(_ p: String) {
        guard confirm("Remove the empty project \(p)?", "It holds no records, claims or quotes.", button: "Remove") else { return }
        if mutate({ lib in try lib.removeEmptyProject(p); return "Removed the empty project \(p)." }) {
            record(HistoryEvent(kind: .projectEdited, title: "Empty project \(p) removed"))
            if project == p { project = nil; subproject = nil }
        }
    }

    // MARK: Records

    func file(_ ids: [IDI], in place: Place) {
        var changed: [IDI] = []
        if mutate({ lib in
            changed = try lib.file(ids, in: place.project, subproject: place.subproject)
            return changed.isEmpty ? "Already filed in \(place.label)." : "Filed \(count(changed)) in \(place.label)."
        }), !changed.isEmpty {
            record(HistoryEvent(kind: .projectEdited, project: place.project, subproject: place.subproject, title: "\(count(changed)) filed in \(place.label)", idis: changed))
        }
    }

    func move(_ ids: [IDI], from: Place, to: Place) {
        var result: (moved: [IDI], kept: [IDI: String]) = ([], [:])
        if mutate({ lib in
            result = try lib.move(ids, from: (from.project, from.subproject), to: (to.project, to.subproject))
            var note = "Moved \(count(result.moved)) from \(from.label) to \(to.label)."
            if !result.kept.isEmpty {
                note += " \(count(Array(result.kept.keys))) also stay in \(from.project), because its claims or quotes use them: " + result.kept.keys.sorted().map { "IDI \($0)" }.joined(separator: ", ") + "."
            }
            return note
        }) {
            record(HistoryEvent(kind: .projectEdited, project: to.project, subproject: to.subproject,
                                title: "\(count(ids)) moved from \(from.label) to \(to.label)" + (result.kept.isEmpty ? "" : " (\(result.kept.count) also kept in \(from.project))"), idis: ids))
        }
    }

    func unfile(_ ids: [IDI], from place: Place) {
        var changed: [IDI] = []
        if mutate({ lib in
            changed = try lib.unfile(ids, from: place.project, subproject: place.subproject)
            return changed.isEmpty ? "Nothing to change." : "Took \(count(changed)) out of \(place.label)."
        }), !changed.isEmpty {
            record(HistoryEvent(kind: .projectEdited, project: place.project, subproject: place.subproject, title: "\(count(changed)) taken out of \(place.label)", idis: changed))
        }
    }

    private func count(_ ids: [IDI]) -> String { ids.count == 1 ? "IDI \(ids[0])" : "\(ids.count) records" }

    // MARK: PDFs

    func choosePDFs(into place: Place) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .folder]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.message = "Choose PDFs (or folders of PDFs) to add to \(place.label)"
        panel.prompt = "Import"
        guard panel.runModal() == .OK else { return }
        Task { await importPDFs(panel.urls, into: place) }
    }

    func importPDFs(_ urls: [URL], into place: Place) async {
        var files: [URL] = []
        for u in urls {
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let inside = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []
                files += inside.filter { $0.pathExtension.lowercased() == "pdf" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            } else if u.pathExtension.lowercased() == "pdf" {
                files.append(u)
            }
        }
        guard !files.isEmpty else { message = "No PDFs there."; return }
        busy = "Identifying \(files.count) PDF\(files.count == 1 ? "" : "s") for \(place.label)…"
        defer { busy = nil }
        HistoryEvent.defaultActor = reviewer
        do {
            var lib = try Library.load(from: libURL)
            let items = await PDFImport(cascade: cascade).run(files, project: place.project, subproject: place.subproject, library: &lib, pdfDirectory: pdfDir)
            try lib.save(to: libURL)
            let ids = items.compactMap { i -> IDI? in
                switch i.outcome { case .added(let id, _), .placeholder(let id), .existing(let id, _): id; case .failed: nil }
            }
            record(HistoryEvent(kind: .pdfAdded, project: place.project, subproject: place.subproject,
                                title: "\(ids.count) PDF(s) imported into \(place.label)", idis: ids))
            let added = items.filter { if case .added = $0.outcome { true } else { false } }.count
            let review = items.filter { if case .placeholder = $0.outcome { true } else { false } }.count
            let existing = items.filter { if case .existing = $0.outcome { true } else { false } }.count
            let failed = items.filter { if case .failed = $0.outcome { true } else { false } }
            message = "\(place.label): \(added) new record(s)" + (review > 0 ? ", \(review) to check in Review (not identified)" : "")
                + (existing > 0 ? ", \(existing) already in the library (filed here)" : "")
                + (failed.isEmpty ? "." : ". Not imported: " + failed.map(\.summary).joined(separator: "; ") + ".")
            project = place.project; subproject = place.subproject
        } catch {
            message = LibraryStore.explain(error)
            reload()
        }
    }
}

/// Right-click menu (and inspector menus) for one or more records.
struct FilingMenu: View {
    @ObservedObject var store: LibraryStore
    let ids: [IDI]

    var body: some View {
        let from = store.source(of: ids)
        if let from {
            Menu("Move to") {
                ForEach(store.places.filter { $0 != from }, id: \.self) { p in
                    Button(p.label) { store.move(ids, from: from, to: p) }
                }
            }
        }
        Menu("Also file in") {
            ForEach(store.places, id: \.self) { p in Button(p.label) { store.file(ids, in: p) } }
        }
        if let from {
            Button("Remove from \(from.label)") { store.unfile(ids, from: from) }
        }
    }
}

/// The inspector when several records are selected.
struct SelectionPanel: View {
    @ObservedObject var store: LibraryStore
    let ids: [IDI]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(ids.count) records selected").font(.title3.bold())
            Text(ids.sorted().map { "IDI \($0)" }.joined(separator: ", ")).font(.callout).foregroundStyle(.secondary)
            if let from = store.source(of: ids) {
                Text("In \(from.label)").font(.caption).foregroundStyle(.secondary)
            }
            HStack { FilingMenu(store: store, ids: ids) }.fixedSize()
            Text("Moving records changes only which project or sub-project lists them. Claims and verified quotes stay where they are; a record that a claim or quote uses stays in that project too.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding()
    }
}
