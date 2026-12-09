import Foundation

/// Reorganizing projects without losing work: renaming a project or sub-project, filing
/// records into a project or sub-project, and taking them out again. Claims, verified quotes
/// and PDFs never move or change — only the labels that group them.
public enum ProjectEditError: Error, CustomStringConvertible, Equatable {
    case badName(String)
    case unknownProject(String)
    case projectExists(String)
    case unknownSubproject(String, project: String)
    case subprojectExists(String, project: String)
    case notEmpty(String, records: Int, claims: Int, quotes: Int)
    case inUse(IDI, project: String, claims: [String], quotes: [String])

    public var description: String {
        switch self {
        case .badName(let n): "“\(n)” isn't a project ID — project IDs look like UEF-XXXX."
        case .unknownProject(let p): "There's no project \(p)."
        case .projectExists(let p): "\(p) already exists. Choose another ID, or file the records into \(p) instead."
        case .unknownSubproject(let s, let p): "\(p) has no sub-project “\(s)”."
        case .subprojectExists(let s, let p): "\(p) already has a sub-project “\(s)”."
        case .notEmpty(let p, let r, let c, let q): "\(p) still holds \(r) record(s), \(c) claim(s) and \(q) quote(s) — only an empty project can be removed."
        case .inUse(let id, let p, let c, let q):
            "IDI \(id) can't leave \(p): " + [c.isEmpty ? nil : "claim(s) \(c.joined(separator: ", ")) cite it", q.isEmpty ? nil : "\(q.count) verified quote(s) belong to it there"]
                .compactMap { $0 }.joined(separator: " and ") + ". File it in the other project as well instead."
        }
    }
}

public struct ProjectRenameResult: Sendable, Equatable {
    public var records: Int
    public var claims: Int
    public var quotes: Int
}

extension Library {
    public static func isProjectID(_ s: String) -> Bool { s.range(of: #"^UEF-\w+$"#, options: .regularExpression) != nil }

    /// Renames a project. Everything in it — records, claims, verified quotes, sub-projects,
    /// review policy — comes along; nothing else changes.
    @discardableResult
    public mutating func renameProject(_ old: String, to new: String) throws -> ProjectRenameResult {
        let new = new.trimmingCharacters(in: .whitespaces).uppercased()
        guard Library.isProjectID(new) else { throw ProjectEditError.badName(new) }
        guard var index = projects[old] else { throw ProjectEditError.unknownProject(old) }
        guard new != old else { return ProjectRenameResult(records: 0, claims: index.claims.count, quotes: index.quotes.count) }
        guard projects[new] == nil else { throw ProjectEditError.projectExists(new) }
        var records = 0
        for (id, var ref) in references where ref.projects.contains(where: { $0.project == old }) {
            for i in ref.projects.indices where ref.projects[i].project == old { ref.projects[i].project = new }
            references[id] = ref
            records += 1
        }
        index.project = new
        projects[old] = nil
        projects[new] = index
        return ProjectRenameResult(records: records, claims: index.claims.count, quotes: index.quotes.count)
    }

    /// Renames a sub-project: on the project, on every record filed in it, and on its claims.
    @discardableResult
    public mutating func renameSubproject(_ old: String, to new: String, in project: String) throws -> (records: Int, claims: Int) {
        let new = new.trimmingCharacters(in: .whitespaces)
        guard var index = projects[project] else { throw ProjectEditError.unknownProject(project) }
        guard let k = index.subprojects.firstIndex(of: old) else { throw ProjectEditError.unknownSubproject(old, project: project) }
        guard !new.isEmpty else { throw ProjectEditError.badName(new) }
        guard new != old else { return (0, 0) }
        guard !index.subprojects.contains(new) else { throw ProjectEditError.subprojectExists(new, project: project) }
        index.subprojects[k] = new
        var claims = 0
        for c in index.claims.indices where index.claims[c].subproject == old { index.claims[c].subproject = new; claims += 1 }
        projects[project] = index
        var records = 0
        for (id, var ref) in references {
            guard let t = ref.projects.firstIndex(where: { $0.project == project }), ref.projects[t].subprojects.contains(old) else { continue }
            ref.projects[t].subprojects = ref.projects[t].subprojects.map { $0 == old ? new : $0 }
            references[id] = ref
            records += 1
        }
        return (records, claims)
    }

    /// Removes a sub-project label. Its records and claims stay in the project, unfiled.
    @discardableResult
    public mutating func removeSubproject(_ s: String, from project: String) throws -> (records: Int, claims: Int) {
        guard var index = projects[project] else { throw ProjectEditError.unknownProject(project) }
        guard index.subprojects.contains(s) else { throw ProjectEditError.unknownSubproject(s, project: project) }
        index.subprojects.removeAll { $0 == s }
        var claims = 0
        for c in index.claims.indices where index.claims[c].subproject == s { index.claims[c].subproject = nil; claims += 1 }
        projects[project] = index
        var records = 0
        for (id, var ref) in references {
            guard let t = ref.projects.firstIndex(where: { $0.project == project }), ref.projects[t].subprojects.contains(s) else { continue }
            ref.projects[t].subprojects.removeAll { $0 == s }
            references[id] = ref
            records += 1
        }
        return (records, claims)
    }

    /// Removes a project that holds nothing (e.g. one created by mistake).
    public mutating func removeEmptyProject(_ project: String) throws {
        guard let index = projects[project] else { throw ProjectEditError.unknownProject(project) }
        let held = Set(index.references).union(references.values.filter { r in r.projects.contains { $0.project == project } }.map(\.id)).count
        guard held == 0, index.claims.isEmpty, index.quotes.isEmpty else {
            throw ProjectEditError.notEmpty(project, records: held, claims: index.claims.count, quotes: index.quotes.count)
        }
        projects[project] = nil
    }

    /// Files records in a project (and optionally one of its sub-projects). Records keep any
    /// other projects they're in. Returns the records newly filed.
    @discardableResult
    public mutating func file(_ ids: [IDI], in project: String, subproject: String? = nil) throws -> [IDI] {
        guard var index = projects[project] else { throw ProjectEditError.unknownProject(project) }
        if let s = subproject, !index.subprojects.contains(s) { throw ProjectEditError.unknownSubproject(s, project: project) }
        var changed: [IDI] = []
        for raw in ids {
            let id = canonical(raw)
            guard var ref = self[id] else { throw LibraryError.unknownIDI(raw) }
            var did = false
            if let t = ref.projects.firstIndex(where: { $0.project == project }) {
                if let s = subproject, !ref.projects[t].subprojects.contains(s) { ref.projects[t].subprojects.append(s); did = true }
            } else {
                ref.projects.append(ProjectTag(project: project, subprojects: subproject.map { [$0] } ?? []))
                did = true
            }
            if !index.references.contains(id) { index.addReference(id); did = true }
            references[id] = ref
            if did { changed.append(id) }
        }
        projects[project] = index
        return changed
    }

    /// Takes records out of a sub-project (they stay in the project), or out of the project
    /// altogether when `subproject` is nil. A record that a claim in that project cites, or that
    /// holds verified quotes there, can't leave the project — that would orphan the work.
    @discardableResult
    public mutating func unfile(_ ids: [IDI], from project: String, subproject: String? = nil) throws -> [IDI] {
        guard var index = projects[project] else { throw ProjectEditError.unknownProject(project) }
        if let s = subproject, !index.subprojects.contains(s) { throw ProjectEditError.unknownSubproject(s, project: project) }
        let canon = ids.map(canonical)
        if subproject == nil {
            for id in canon {
                let c = index.claims.filter { $0.references.contains(id) }.map(\.id)
                let q = index.quotes.filter { $0.reference == id }.map(\.tag)
                if !c.isEmpty || !q.isEmpty { throw ProjectEditError.inUse(id, project: project, claims: c, quotes: q) }
            }
        }
        var changed: [IDI] = []
        for id in canon {
            guard var ref = self[id] else { throw LibraryError.unknownIDI(id) }
            if let s = subproject {
                if let t = ref.projects.firstIndex(where: { $0.project == project }), ref.projects[t].subprojects.contains(s) {
                    ref.projects[t].subprojects.removeAll { $0 == s }
                    changed.append(id)
                }
            } else {
                let before = ref.projects.count + (index.references.contains(id) ? 1 : 0)
                ref.projects.removeAll { $0.project == project }
                index.references.removeAll { $0 == id }
                if before > ref.projects.count { changed.append(id) }
            }
            references[id] = ref
        }
        projects[project] = index
        return changed
    }

    /// Moves records from one place to another. Within a project, between sub-projects (or
    /// out of one, `from: nil` meaning "the project itself"). Between projects, the records are
    /// filed in the destination and leave the source only if no claim or quote there uses them.
    public mutating func move(_ ids: [IDI], from: (project: String, subproject: String?), to: (project: String, subproject: String?)) throws -> (moved: [IDI], kept: [IDI: String]) {
        try file(ids, in: to.project, subproject: to.subproject)
        var kept: [IDI: String] = [:]
        if from.project == to.project {
            if let s = from.subproject, s != to.subproject { try unfile(ids, from: from.project, subproject: s) }
            return (ids.map(canonical), kept)
        }
        var moved: [IDI] = []
        for id in ids.map(canonical) {
            do {
                if let s = from.subproject { try unfile([id], from: from.project, subproject: s) }
                try unfile([id], from: from.project)
                moved.append(id)
            } catch let e as ProjectEditError {
                kept[id] = e.description
            }
        }
        return (moved, kept)
    }
}

extension History {
    /// Points past events at a renamed project. Each event's own wording is left as written,
    /// and the name it was recorded under is kept in `formerProject`.
    public mutating func renameProject(_ old: String, to new: String) -> Int {
        var n = 0
        for i in events.indices where events[i].project == old {
            if events[i].formerProject == nil { events[i].formerProject = old }
            events[i].project = new
            n += 1
        }
        return n
    }

    public mutating func renameSubproject(_ old: String, to new: String, in project: String) -> Int {
        var n = 0
        for i in events.indices where events[i].project == project && events[i].subproject == old {
            if events[i].formerSubproject == nil { events[i].formerSubproject = old }
            events[i].subproject = new
            n += 1
        }
        return n
    }

    /// Re-reads the history file, applies `body`, saves.
    public static func update(forLibraryAt lib: URL, _ body: (inout History) -> Void) throws {
        var h = load(forLibraryAt: lib)
        body(&h)
        try h.save(forLibraryAt: lib)
    }
}

extension Library {
    /// Copies the library and its history into `Backups/` beside them, named for the moment and
    /// the reason ("before-rename-UEF-2608"). Returns the library copy's name.
    @discardableResult
    public static func backup(at lib: URL, reason: String, now: Date = Date()) throws -> String {
        let dir = lib.deletingLastPathComponent().appendingPathComponent("Backups", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HHmmss"
        let stamp = f.string(from: now)
        let tag = reason.replacingOccurrences(of: #"[^A-Za-z0-9._-]+"#, with: "-", options: .regularExpression)
        let name = "library_\(stamp)_\(tag).json"
        try FileManager.default.copyItem(at: lib, to: dir.appendingPathComponent(name))
        let hist = History.url(forLibraryAt: lib)
        if FileManager.default.fileExists(atPath: hist.path) {
            try FileManager.default.copyItem(at: hist, to: dir.appendingPathComponent("refware-history_\(stamp)_\(tag).json"))
        }
        return name
    }
}
