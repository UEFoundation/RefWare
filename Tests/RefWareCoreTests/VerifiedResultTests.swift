import Foundation
import Testing
@testable import RefWareCore

@Suite struct VerifiedResultTests {
    let human = Reviewer(name: "SMH", type: .human)
    let agent = Reviewer(name: "Claude Opus 5.5", type: .ai, model: "claude-opus-5-5")

    func setup() throws -> (Library, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("refware-vr-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "stage 5: 0 records close\n".write(to: dir.appendingPathComponent("M17.out.txt"), atomically: true, encoding: .utf8)
        try "print('stage 5')\n".write(to: dir.appendingPathComponent("M17.py"), atomically: true, encoding: .utf8)
        try "# M17\nNo five-place record closes.\n".write(to: dir.appendingPathComponent("M17.md"), atomically: true, encoding: .utf8)
        var lib = Library()
        lib.projects["UEF-2609"] = ProjectCitationIndex(project: "UEF-2609", claims: [
            Claim(id: "C17", text: "No five-place record closes at order five.", status: .selfCitation),
            Claim(id: "C18", text: "Unbound result."),
        ])
        return (lib, dir)
    }

    @Test func needsACurrentBoundOutput() throws {
        var (lib, dir) = try setup()
        #expect(throws: EvidenceError.statusNeedsOutput("C18")) { try lib.judge(project: "UEF-2609", claim: "C18", status: .verifiedResult, by: human) }
        // Not even as an AI proposal.
        #expect(throws: EvidenceError.statusNeedsOutput("C18")) { try lib.judge(project: "UEF-2609", claim: "C18", status: .verifiedResult, by: agent) }
        try lib.bindOutput(project: "UEF-2609", claim: "C17", file: dir.appendingPathComponent("M17.out.txt"), excerpt: "stage 5: 0 records close",
                           datasets: [], by: "Fable", script: dir.appendingPathComponent("M17.py"), summary: dir.appendingPathComponent("M17.md"))
        #expect(try lib.judge(project: "UEF-2609", claim: "C17", status: .verifiedResult, by: agent) == .proposed)
        #expect(lib.projects["UEF-2609"]!.claims[0].status == .selfCitation)
        #expect(try lib.judge(project: "UEF-2609", claim: "C17", status: .verifiedResult, by: human) == .applied)
        #expect(lib.projects["UEF-2609"]!.claims[0].status == .verifiedResult)
        #expect(lib.claimsNeedingRevalidation().isEmpty)
    }

    @Test func scriptAndSummaryAreFingerprintedAndChangesReported() throws {
        var (lib, dir) = try setup()
        let ev = try lib.bindOutput(project: "UEF-2609", claim: "C17", file: dir.appendingPathComponent("M17.out.txt"), excerpt: "stage 5: 0 records close",
                                    datasets: [], by: nil, script: dir.appendingPathComponent("M17.py"), summary: dir.appendingPathComponent("M17.md"))
        #expect(ev.companions?.map(\.role) == ["script", "summary"])
        #expect(lib.changedCompanions().isEmpty)
        try "print('stage 5, fixed')\n".write(to: dir.appendingPathComponent("M17.py"), atomically: true, encoding: .utf8)
        let changed = lib.changedCompanions()
        #expect(changed.count == 1 && changed[0].claim == "C17" && changed[0].file.role == "script")
        // Older libraries (no companions) still decode.
        let data = try JSONEncoder().encode(lib.projects["UEF-2609"]!.claims[0].outputs!)
        #expect(try JSONDecoder().decode([OutputEvidence].self, from: data).first?.companions?.count == 2)
        let legacy = #"{"path":"~/x.txt","excerpt":"a","line":1,"sha256":"00","boundOn":"2026-11-01T00:00:00Z","datasets":[]}"#
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        #expect(try d.decode(OutputEvidence.self, from: Data(legacy.utf8)).companions == nil)
    }

    @Test func aStaleOutputMeansTheResultNeedsRevalidating() throws {
        var (lib, dir) = try setup()
        let out = dir.appendingPathComponent("M17.out.txt")
        try lib.bindOutput(project: "UEF-2609", claim: "C17", file: out, excerpt: "stage 5: 0 records close", datasets: [], by: nil)
        try lib.judge(project: "UEF-2609", claim: "C17", status: .verifiedResult, by: human)
        try "stage 5: 2 records close\n".write(to: out, atomically: true, encoding: .utf8)
        _ = lib.recheckOutputs()
        #expect(lib.claimsNeedingRevalidation().map(\.claim.id) == ["C17"])
        #expect(throws: EvidenceError.self) { try lib.judge(project: "UEF-2609", claim: "C17", status: .verifiedResult, by: human) }
    }

    @Test func statusIsListedAndRoundTrips() throws {
        #expect(ClaimStatus(rawValue: "verified-result") == .verifiedResult)
        #expect(ClaimsReport.sectionOrder.prefix(2) == [.supported, .verifiedResult])
        #expect(ClaimsReport.label(.verifiedResult) == "Verified Result")
    }
}
