import Foundation
import Testing
@testable import RefWareCore

@Suite struct RefusalAndCrossModelTests {
    let person = Reviewer(name: "SMH", type: .human)
    let claude = Reviewer(name: "Claude", type: .ai, model: "claude-opus-5-5")
    let grok = Reviewer(name: "Grok", type: .ai, model: "grok-5")
    let claude2 = Reviewer(name: "Claude-2", type: .ai, model: "claude-opus-5-5")

    func library(quote: Bool = true) throws -> Library {
        var lib = Library()
        try lib.add(Reference(id: 1, authors: [Author(family: "Doe", given: "J.")], year: 2024, title: "A study"))
        var index = ProjectCitationIndex(project: "UEF-T", references: [1],
                                         quotes: quote ? [QuoteRecord(label: "Q1", reference: 1, text: "pilots stall", page: 2, line: 4, verified: true)] : [],
                                         claims: [Claim(id: "C1", text: "Pilots stall.", sources: [ClaimSource(reference: 1)], quotes: quote ? ["IDI 1-Q1"] : []),
                                                  Claim(id: "C2", text: "Unbacked.", sources: [ClaimSource(reference: 1)])])
        index.crossModelAcceptance = nil
        lib.projects["UEF-T"] = index
        return lib
    }

    @Test func refusalsAreClassifiedAndRecordedWithoutChangingTheClaim() throws {
        var lib = try library()
        do {
            try lib.judge(project: "UEF-T", claim: "C2", status: .supported, by: grok)
            Issue.record("should have been refused")
        } catch {
            #expect(Refusal.code(for: error) == "no-current-quote")
            let logged = lib.recordRefusal(project: "UEF-T", claim: "C2", by: grok, attempted: .supported, action: "set status supported",
                                           code: Refusal.code(for: error)!, message: "\(error)")
            #expect(logged)
        }
        let c2 = lib.projects["UEF-T"]!.claims[1]
        #expect(c2.status == .unreviewed && c2.pendingProposals.isEmpty)
        #expect(c2.refusals.count == 1)
        let r = c2.refusals[0]
        #expect(r.reviewer == "Grok" && r.model == "grok-5" && r.status == .supported && r.reasons == ["no-current-quote"])
        #expect(lib.refusals(project: "UEF-T").map(\.claim) == ["C2"])
        #expect(Refusal.code(for: EvidenceError.unknownClaim("C9")) == nil) // typos aren't refusals
        #expect(Refusal.code(for: EvidenceError.quoteNotFound(1, matchedWords: 0, totalWords: 5, nearest: nil)) == "quote-not-in-pdf")
    }

    @Test func pendingProposalsAndRefusalsAppearInTheExport() throws {
        var lib = try library()
        try lib.judge(project: "UEF-T", claim: "C1", status: .unsupported, by: grok, rationale: "the quote is about pilots in general")
        lib.recordRefusal(project: "UEF-T", claim: "C2", by: claude, attempted: .supported, action: "set status supported", code: "no-current-quote", message: "no quote")
        let md = ClaimsReport(library: lib, project: "UEF-T").markdown()
        #expect(md.contains("- **Proposed:** unsupported by source (by Grok (grok-5)"))
        #expect(md.contains("the quote is about pilots in general"))
        #expect(md.contains("- **Refused:** Claude (claude-opus-5-5) tried to mark it supported by source") || md.contains("- **Refused:** Claude (claude-opus-5-5) tried to mark it supported — no-current-quote"))
        #expect(md.contains("| Refused attempts | 1 (Claude (claude-opus-5-5) 1) |"))
        #expect(md.contains("| Claims with a pending proposal | 1 |"))
    }

    @Test func crossModelAcceptanceIsOffByDefault() throws {
        var lib = try library()
        try lib.judge(project: "UEF-T", claim: "C1", status: .supported, by: claude)
        #expect(throws: ReviewError.needsPerson) { try lib.acceptProposal(project: "UEF-T", claim: "C1", by: grok) }
        #expect(lib.projects["UEF-T"]!.claims[0].status == .unreviewed)
    }

    @Test func underTheTestConditionADifferentModelMayAccept() throws {
        var lib = try library()
        lib.projects["UEF-T"]!.crossModelAcceptance = true
        try lib.judge(project: "UEF-T", claim: "C1", status: .supported, by: claude)
        #expect(throws: ReviewError.sameModel("claude-opus-5-5")) { try lib.acceptProposal(project: "UEF-T", claim: "C1", by: claude2) }
        #expect(throws: ReviewError.sameModel("claude-opus-5-5")) { try lib.acceptProposal(project: "UEF-T", claim: "C1", by: claude) }
        #expect(throws: ReviewError.modelUnknown) { try lib.acceptProposal(project: "UEF-T", claim: "C1", by: Reviewer(name: "Anon", type: .ai)) }
        let accepted = try lib.acceptProposal(project: "UEF-T", claim: "C1", by: grok)
        #expect(accepted == .supported)
        let c = lib.projects["UEF-T"]!.claims[0]
        #expect(c.status == .supported)
        #expect(c.reviews.last?.reasons == [ReviewEvent.crossModelReason] && c.reviews.last?.reviewer == "Grok")
        let md = ClaimsReport(library: lib, project: "UEF-T").markdown()
        #expect(md.contains("Test condition — cross-model acceptance is on"))
        #expect(md.contains("- **Accepted by another model (test condition):** Grok (grok-5) accepted Claude (claude-opus-5-5)'s proposal of supported"))
        #expect(md.contains("| Accepted by another model (test condition) | 1 |"))
    }

    @Test func crossModelAcceptanceStillNeedsTheEvidence() throws {
        // A proposal recorded while a quote existed can't be accepted as supported once it's gone.
        var lib = try library()
        lib.projects["UEF-T"]!.crossModelAcceptance = true
        try lib.judge(project: "UEF-T", claim: "C1", status: .supported, by: claude)
        lib.projects["UEF-T"]!.quotes[0].staleSince = Date()
        #expect(throws: EvidenceError.statusNeedsQuote("C1")) { try lib.acceptProposal(project: "UEF-T", claim: "C1", by: grok) }
        #expect(lib.projects["UEF-T"]!.claims[0].status == .unreviewed)
    }

    @Test func aPersonCanAlwaysAccept() throws {
        var lib = try library()
        try lib.judge(project: "UEF-T", claim: "C1", status: .supported, by: claude)
        let accepted = try lib.acceptProposal(project: "UEF-T", claim: "C1", by: person)
        #expect(accepted == .supported)
        #expect(lib.projects["UEF-T"]!.claims[0].reviews.last?.reasons.isEmpty == true)
    }
}

@Suite struct ForwardCompatibilityTests {
    @Test func unknownReviewKindsAndStatusesNeitherFailNorGetLost() throws {
        let json = #"""
        [{"date":"2026-12-02T20:10:00Z","id":"6B1D8E3C-2F4A-4C7E-9A11-0C2B7E5D4A10","kind":"arbitration","reviewer":"Grok","reviewerType":"ai",
          "model":"grok-9","status":"supported","reasons":["x"],"quoteTags":[],"state":"final"},
         {"date":"2026-12-02T20:11:00Z","id":"6B1D8E3C-2F4A-4C7E-9A11-0C2B7E5D4A11","kind":"judgment","reviewer":"Grok","reviewerType":"ai",
          "status":"a-status-from-the-future","reasons":[],"quoteTags":[],"state":"proposed"}]
        """#
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let events = try d.decode([ReviewEvent].self, from: Data(json.utf8))
        #expect(events[0].kind == .other && events[0].kindName == "arbitration" && events[0].status == .supported)
        #expect(events[1].kind == .judgment && events[1].status == nil)
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let again = String(decoding: try e.encode(events), as: UTF8.self)
        #expect(again.contains("\"kind\":\"arbitration\""))
    }
}
