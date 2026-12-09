import Foundation
import Testing
@testable import RefWareCore

@Suite struct ProjectEditingTests {
    /// UEF-2608 holds three records (2 in a sub-project), a claim citing IDI 1 with a quote, and a sub-project claim.
    func library() throws -> Library {
        var lib = Library()
        let tag = ProjectTag(project: "UEF-2608", subprojects: ["Note"])
        try lib.add(Reference(id: 1, authors: [Author(family: "Conway", given: "J.")], year: 1973, title: "Triangulated polygons", projects: [tag]))
        try lib.add(Reference(id: 2, authors: [Author(family: "Coxeter", given: "H.")], year: 1971, title: "Frieze patterns", projects: [tag]))
        try lib.add(Reference(id: 3, authors: [Author(family: "Other", given: "A.")], year: 2020, title: "Elsewhere",
                              projects: [ProjectTag(project: "UEF-2608"), ProjectTag(project: "UEF-2602")]))
        var claim = Claim(id: "C1", text: "Friezes come from triangulations.", sources: [ClaimSource(reference: 1)], quotes: ["IDI 1-Q1"])
        claim.subproject = "Note"
        var index = ProjectCitationIndex(project: "UEF-2608", references: [1, 2, 3],
                                         quotes: [QuoteRecord(label: "Q1", reference: 1, text: "every frieze", verified: true)], claims: [claim])
        index.subprojects = ["Note"]
        index.aiMayFinalize = true
        lib.projects["UEF-2608"] = index
        lib.projects["UEF-2602"] = ProjectCitationIndex(project: "UEF-2602", references: [3])
        lib.projects["UEF-2407"] = ProjectCitationIndex(project: "UEF-2407")
        return lib
    }

    @Test func renamingAProjectCarriesEverythingAndTouchesNothingElse() throws {
        var lib = try library()
        let before = try library()
        let r = try lib.renameProject("UEF-2608", to: "uef-2609")
        #expect(r == ProjectRenameResult(records: 3, claims: 1, quotes: 1))
        #expect(lib.projects["UEF-2608"] == nil)
        let index = try #require(lib.projects["UEF-2609"])
        #expect(index.project == "UEF-2609")
        #expect(index.claims == before.projects["UEF-2608"]!.claims)
        #expect(index.quotes == before.projects["UEF-2608"]!.quotes)
        #expect(index.subprojects == ["Note"] && index.aiMayFinalize == true && index.references == [1, 2, 3])
        #expect(lib[1]?.projects == [ProjectTag(project: "UEF-2609", subprojects: ["Note"])])
        #expect(Set(lib[3]!.projects.map(\.project)) == ["UEF-2609", "UEF-2602"])
        #expect(lib.projects["UEF-2602"] == before.projects["UEF-2602"])
        #expect(lib[1]?.title == before[1]?.title && lib[1]?.authors == before[1]?.authors)
    }

    @Test func renamingRefusesCollisionsAndBadIDs() throws {
        var lib = try library()
        #expect(throws: ProjectEditError.projectExists("UEF-2602")) { try lib.renameProject("UEF-2608", to: "UEF-2602") }
        #expect(throws: ProjectEditError.badName("2609")) { try lib.renameProject("UEF-2608", to: "2609") }
        #expect(throws: ProjectEditError.unknownProject("UEF-9999")) { try lib.renameProject("UEF-9999", to: "UEF-9998") }
        #expect(lib.projects["UEF-2608"] != nil)
    }

    @Test func historyFollowsARenameButKeepsWhatWasRecorded() throws {
        var h = History(events: [
            HistoryEvent(kind: .quoteVerified, project: "UEF-2608", title: "IDI 1-Q1 verified for UEF-2608"),
            HistoryEvent(kind: .build, project: "UEF-2602", title: "other"),
        ])
        #expect(h.renameProject("UEF-2608", to: "UEF-2609") == 1)
        #expect(h.events[0].project == "UEF-2609" && h.events[0].formerProject == "UEF-2608")
        #expect(h.events[0].title == "IDI 1-Q1 verified for UEF-2608")
        #expect(h.events[1].project == "UEF-2602" && h.events[1].formerProject == nil)
        // Survives a save and reload.
        let data = try JSONEncoder().encode(h)
        let back = try JSONDecoder().decode(History.self, from: data)
        #expect(back.events[0].formerProject == "UEF-2608")
        // A second rename keeps the first recorded name.
        _ = h.renameProject("UEF-2609", to: "UEF-2610")
        #expect(h.events[0].project == "UEF-2610" && h.events[0].formerProject == "UEF-2608")
    }

    @Test func renamingAndRemovingSubprojects() throws {
        var lib = try library()
        let r = try lib.renameSubproject("Note", to: "Technical note", in: "UEF-2608")
        #expect(r == (2, 1))
        #expect(lib.projects["UEF-2608"]!.subprojects == ["Technical note"])
        #expect(lib.projects["UEF-2608"]!.claims[0].subproject == "Technical note")
        #expect(lib[2]!.projects[0].subprojects == ["Technical note"])
        #expect(throws: ProjectEditError.self) { try lib.renameSubproject("Nope", to: "X", in: "UEF-2608") }
        let gone = try lib.removeSubproject("Technical note", from: "UEF-2608")
        #expect(gone == (2, 1))
        #expect(lib[1]!.projects == [ProjectTag(project: "UEF-2608")]) // still in the project
        #expect(lib.projects["UEF-2608"]!.claims[0].subproject == nil)
        #expect(lib.projects["UEF-2608"]!.claims.count == 1 && lib.projects["UEF-2608"]!.quotes.count == 1)
    }

    @Test func onlyEmptyProjectsCanBeRemoved() throws {
        var lib = try library()
        try lib.removeEmptyProject("UEF-2407")
        #expect(lib.projects["UEF-2407"] == nil)
        #expect(throws: ProjectEditError.self) { try lib.removeEmptyProject("UEF-2608") }
        #expect(lib.projects["UEF-2608"] != nil)
    }

    @Test func filingAndUnfilingRecords() throws {
        var lib = try library()
        var index = lib.projects["UEF-2608"]!; index.subprojects.append("Slides"); lib.projects["UEF-2608"] = index
        #expect(try lib.file([2, 3], in: "UEF-2608", subproject: "Slides") == [2, 3])
        #expect(lib[3]!.projects.first { $0.project == "UEF-2608" }!.subprojects == ["Slides"])
        #expect(try lib.file([2], in: "UEF-2608", subproject: "Slides") == []) // already there
        #expect(try lib.unfile([2], from: "UEF-2608", subproject: "Slides") == [2])
        #expect(lib[2]!.projects[0].subprojects == ["Note"])
        // A record a claim cites (and with a quote there) can't leave the project.
        #expect(throws: ProjectEditError.self) { try lib.unfile([1], from: "UEF-2608") }
        #expect(lib[1]!.projects.contains { $0.project == "UEF-2608" })
        // One nothing uses can.
        #expect(try lib.unfile([2], from: "UEF-2608") == [2])
        #expect(lib[2]!.projects.isEmpty && !lib.projects["UEF-2608"]!.references.contains(2))
        #expect(lib[2] != nil) // the record itself is never deleted
    }

    @Test func movingBetweenProjectsKeepsWhatWorkUses() throws {
        var lib = try library()
        let r = try lib.move([1, 2], from: ("UEF-2608", "Note"), to: ("UEF-2602", nil))
        #expect(r.moved == [2])
        #expect(r.kept.keys.sorted() == [1]) // C1 cites it and its quote lives in UEF-2608
        #expect(Set(lib[1]!.projects.map(\.project)) == ["UEF-2608", "UEF-2602"])
        #expect(lib[2]!.projects.map(\.project) == ["UEF-2602"])
        #expect(lib.projects["UEF-2608"]!.claims[0].references == [1])
        // Within a project: between sub-projects.
        var index = lib.projects["UEF-2608"]!; index.subprojects.append("Slides"); lib.projects["UEF-2608"] = index
        _ = try lib.move([1], from: ("UEF-2608", "Note"), to: ("UEF-2608", "Slides"))
        #expect(lib[1]!.projects.first { $0.project == "UEF-2608" }!.subprojects == ["Slides"])
    }

    @Test func backupCopiesLibraryAndHistory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("refware-backup-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lib = dir.appendingPathComponent("library.json")
        try Data("{}".utf8).write(to: lib)
        try Data("{\"events\":[]}".utf8).write(to: History.url(forLibraryAt: lib))
        let name = try Library.backup(at: lib, reason: "before-rename-UEF-2608")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("Backups").path)
        #expect(files.contains(name) && name.hasSuffix("before-rename-UEF-2608.json"))
        #expect(files.contains { $0.hasPrefix("refware-history_") })
    }
}
