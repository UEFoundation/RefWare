import Foundation

/// One attributed step in a claim's review: a judgment (a status), a flag ("this needs
/// another look"), a comment, or a resolution of a flag. Kept forever — the claim's
/// current status is the latest *final* judgment; everything before stays visible.
public struct ReviewEvent: Codable, Hashable, Sendable, Identifiable {
    /// Marks an acceptance made under the cross-model test condition.
    public static let crossModelReason = "cross-model-acceptance"

    /// `refusal`: an attempt RefWare refused (a status the evidence didn't allow, a quote not in the PDF,
    /// an acceptance the project doesn't permit) — kept as a record of what was tried.
    /// `other`: a kind this build doesn't know (written by a newer RefWare); its name is kept in `kindName`
    /// and written back unchanged, so an older app never refuses a library or loses the entry.
    public enum Kind: String, Codable, Sendable { case judgment, flag, comment, resolution, refusal, other }

    /// The original kind name when `kind == .other`.
    public var kindName: String?
    public enum ReviewerType: String, Codable, Sendable { case human, ai }
    /// Judgments: `proposed` (an AI's suggestion awaiting a person), `final`, or `superseded`.
    /// Flags: `open` until resolved, then `resolved`. Comments and resolutions are `final`.
    public enum State: String, Codable, Sendable { case proposed, final, superseded, open, resolved }

    public var id: UUID
    public var date: Date
    public var kind: Kind
    public var reviewer: String
    public var reviewerType: ReviewerType
    /// The model behind an AI reviewer, when known (`REFWARE_MODEL`).
    public var model: String?
    /// For judgments: the status given.
    public var status: ClaimStatus?
    /// Short reason codes (`weak-quote`, `overclaim`, `wrong-source`…), free-form.
    public var reasons: [String]
    public var rationale: String?
    /// The quotes the reviewer relied on.
    public var quoteTags: [String]
    public var state: State
    /// For resolutions and accepted proposals: the event this answers.
    public var responds: UUID?

    private enum CodingKeys: String, CodingKey { case id, date, kind, reviewer, reviewerType, model, status, reasons, rationale, quoteTags, state, responds }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        date = try c.decode(Date.self, forKey: .date)
        let raw = try c.decode(String.self, forKey: .kind)
        kind = Kind(rawValue: raw) ?? .other
        kindName = kind == .other && raw != "other" ? raw : nil
        reviewer = try c.decode(String.self, forKey: .reviewer)
        reviewerType = (try? c.decode(ReviewerType.self, forKey: .reviewerType)) ?? .ai
        model = try c.decodeIfPresent(String.self, forKey: .model)
        // A status this build doesn't know is dropped from the event rather than failing the library.
        status = try? c.decodeIfPresent(ClaimStatus.self, forKey: .status)
        reasons = try c.decodeIfPresent([String].self, forKey: .reasons) ?? []
        rationale = try c.decodeIfPresent(String.self, forKey: .rationale)
        quoteTags = try c.decodeIfPresent([String].self, forKey: .quoteTags) ?? []
        state = (try? c.decode(State.self, forKey: .state)) ?? .final
        responds = try c.decodeIfPresent(UUID.self, forKey: .responds)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(date, forKey: .date)
        try c.encode(kindName ?? kind.rawValue, forKey: .kind)
        try c.encode(reviewer, forKey: .reviewer)
        try c.encode(reviewerType, forKey: .reviewerType)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encodeIfPresent(status, forKey: .status)
        try c.encode(reasons, forKey: .reasons)
        try c.encodeIfPresent(rationale, forKey: .rationale)
        try c.encode(quoteTags, forKey: .quoteTags)
        try c.encode(state, forKey: .state)
        try c.encodeIfPresent(responds, forKey: .responds)
    }

    public init(kind: Kind, reviewer: Reviewer, status: ClaimStatus? = nil, reasons: [String] = [], rationale: String? = nil,
                quoteTags: [String] = [], state: State, responds: UUID? = nil, date: Date = Date()) {
        id = UUID()
        self.date = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
        self.kind = kind
        self.reviewer = reviewer.name
        reviewerType = reviewer.type
        model = reviewer.model
        self.status = status
        self.reasons = reasons
        self.rationale = rationale
        self.quoteTags = quoteTags
        self.state = state
        self.responds = responds
    }
}

/// Who is reviewing. In the app it's the person at the keyboard; on the command line it's
/// `--by` / `REFWARE_ACTOR`, with `REFWARE_ACTOR_TYPE` (`human` or `ai`) and `REFWARE_MODEL`.
/// A named actor without a type is taken to be an AI agent (that's who AGENTS.md asks to set it).
public struct Reviewer: Hashable, Sendable {
    public var name: String
    public var type: ReviewEvent.ReviewerType
    public var model: String?

    public init(name: String, type: ReviewEvent.ReviewerType, model: String? = nil) {
        self.name = name
        self.type = type
        self.model = model
    }

    nonisolated(unsafe) public static var typeOverride: ReviewEvent.ReviewerType?

    /// The reviewer for this process. `fallbackHuman` names the person when no actor is set.
    public static func current(fallbackHuman: String) -> Reviewer {
        let env = ProcessInfo.processInfo.environment
        guard let name = HistoryEvent.defaultActor, !name.isEmpty else { return Reviewer(name: fallbackHuman, type: .human) }
        let type = typeOverride ?? env["REFWARE_ACTOR_TYPE"].flatMap { ReviewEvent.ReviewerType(rawValue: $0.lowercased()) } ?? .ai
        return Reviewer(name: name, type: type, model: type == .ai ? env["REFWARE_MODEL"] : nil)
    }
}

public enum ReviewOutcome: Equatable, Sendable {
    case applied
    /// An AI's judgment, recorded as a proposal for a person to accept.
    case proposed
}

extension Claim {
    public var reviews: [ReviewEvent] {
        get { reviewLog ?? [] }
        set { reviewLog = newValue.isEmpty ? nil : newValue }
    }
    /// Questioned: someone flagged it and nobody has resolved that yet. Independent of status —
    /// a supported claim can be questioned.
    public var openFlags: [ReviewEvent] { reviews.filter { $0.kind == .flag && $0.state == .open } }
    public var isQuestioned: Bool { !openFlags.isEmpty }
    public var pendingProposals: [ReviewEvent] { reviews.filter { $0.kind == .judgment && $0.state == .proposed } }
    /// Attempts RefWare refused on this claim, oldest first.
    public var refusals: [ReviewEvent] { reviews.filter { $0.kind == .refusal } }
}

extension Library {
    private mutating func withClaim<T>(_ project: String, _ claimID: String, _ body: (inout Claim, ProjectCitationIndex) throws -> T) throws -> T {
        guard var index = projects[project] else { throw EvidenceError.unknownProject(project) }
        guard let c = index.claimIndex(claimID) else { throw EvidenceError.unknownClaim(claimID) }
        let result = try body(&index.claims[c], index)
        projects[project] = index
        return result
    }

    /// Records a judgment. A person's judgment (or an AI's, where the project allows it)
    /// sets the status and supersedes open proposals; otherwise it's kept as a proposal.
    @discardableResult
    public mutating func judge(project: String, claim claimID: String, status: ClaimStatus, by reviewer: Reviewer,
                               reasons: [String] = [], rationale: String? = nil, note: String? = nil) throws -> ReviewOutcome {
        let mayFinalize = reviewer.type == .human || projects[project]?.aiMayFinalize == true
        let quotes = projects[project].flatMap { i in i.claimIndex(claimID).map { i.claims[$0].quotes } } ?? []
        if mayFinalize {
            try setClaimStatus(project: project, claim: claimID, status: status, note: note, by: reviewer.name)
        } else if status == .supported {
            // Same rule as a final judgment: no proposal of "supported" without a current verified quote.
            try checkSupportable(project: project, claim: claimID)
        } else if status == .verifiedResult {
            try checkVerifiedResult(project: project, claim: claimID)
        }
        return try withClaim(project, claimID) { claim, _ in
            if mayFinalize {
                for i in claim.reviews.indices where claim.reviews[i].kind == .judgment && claim.reviews[i].state != .superseded {
                    claim.reviews[i].state = .superseded
                }
            }
            claim.reviews.append(ReviewEvent(kind: .judgment, reviewer: reviewer, status: status, reasons: reasons, rationale: rationale,
                                             quoteTags: quotes, state: mayFinalize ? .final : .proposed))
            return mayFinalize ? .applied : .proposed
        }
    }

    /// Accepts the latest pending proposal: its status becomes the claim's. A person may always
    /// accept; an AI only where the project allows AI finalizing, or — under the cross-model
    /// test condition — when the proposal came from a different model.
    public mutating func acceptProposal(project: String, claim claimID: String, by reviewer: Reviewer, note: String? = nil) throws -> ClaimStatus {
        let proposal = try withClaim(project, claimID) { claim, _ in claim.pendingProposals.last }
        guard let proposal, let status = proposal.status else { throw ReviewError.noProposal(claimID) }
        var crossModel = false
        if reviewer.type == .ai && projects[project]?.aiMayFinalize != true {
            guard projects[project]?.crossModelAcceptance == true else { throw ReviewError.needsPerson }
            try Self.checkCrossModel(proposal: proposal, acceptor: reviewer)
            crossModel = true
        }
        try setClaimStatus(project: project, claim: claimID, status: status, note: nil, by: reviewer.name)
        try withClaim(project, claimID) { claim, _ in
            for i in claim.reviews.indices where claim.reviews[i].kind == .judgment && claim.reviews[i].state != .superseded { claim.reviews[i].state = .superseded }
            let by = "\(proposal.reviewer)\(proposal.model.map { " (\($0))" } ?? "")"
            claim.reviews.append(ReviewEvent(kind: .judgment, reviewer: reviewer, status: status,
                                             reasons: crossModel ? [ReviewEvent.crossModelReason] : [],
                                             rationale: note ?? (crossModel ? "Accepted the proposal by \(by) — cross-model acceptance (test condition)" : "Accepted the proposal by \(by)"),
                                             quoteTags: proposal.quoteTags, state: .final, responds: proposal.id))
        }
        return status
    }

    /// Cross-model acceptance needs both models known, and different, and a different reviewer.
    static func checkCrossModel(proposal: ReviewEvent, acceptor: Reviewer) throws {
        guard let mine = acceptor.model?.lowercased(), !mine.isEmpty else { throw ReviewError.modelUnknown }
        guard proposal.reviewerType == .ai, let theirs = proposal.model?.lowercased(), !theirs.isEmpty else { throw ReviewError.proposerModelUnknown }
        guard mine != theirs, acceptor.name.caseInsensitiveCompare(proposal.reviewer) != .orderedSame else {
            throw ReviewError.sameModel(proposal.model ?? theirs)
        }
    }

    /// Records an attempt RefWare refused, on the claim. Returns false if there's no such claim.
    @discardableResult
    /// `action` says what was tried ("set status", "accept proposal", "record quote"); `code` is the
    /// refusal's short code (see `Refusal.code`); `detail` keeps what was attempted (e.g. the quote text).
    public mutating func recordRefusal(project: String, claim claimID: String, by reviewer: Reviewer, attempted: ClaimStatus?,
                                       action: String, code: String, message: String, detail: String? = nil) -> Bool {
        (try? withClaim(project, claimID) { claim, _ -> Bool in
            let text = "Refused — \(action): \(message)" + (detail.map { "\nAttempted: \($0)" } ?? "")
            claim.reviews.append(ReviewEvent(kind: .refusal, reviewer: reviewer, status: attempted, reasons: [code],
                                             rationale: text, quoteTags: claim.quotes, state: .final))
            return true
        }) ?? false
    }

    /// Every refused attempt in a project (or all projects), oldest first.
    public func refusals(project only: String? = nil) -> [(project: String, claim: String, event: ReviewEvent)] {
        projects.keys.sorted().filter { only == nil || $0 == only }.flatMap { name in
            (projects[name]?.claims ?? []).flatMap { c in c.refusals.map { (name, c.id, $0) } }
        }.sorted { $0.event.date < $1.event.date }
    }

    /// Declines pending proposals; the status stays as it is.
    public mutating func rejectProposals(project: String, claim claimID: String, by reviewer: Reviewer, note: String?) throws -> Int {
        try withClaim(project, claimID) { claim, _ in
            let pending = claim.pendingProposals
            guard let last = pending.last else { throw ReviewError.noProposal(claimID) }
            for i in claim.reviews.indices where claim.reviews[i].state == .proposed { claim.reviews[i].state = .superseded }
            claim.reviews.append(ReviewEvent(kind: .comment, reviewer: reviewer, rationale: note ?? "Declined the proposal", state: .final, responds: last.id))
            return pending.count
        }
    }

    /// Flags a claim as questioned. Anyone may flag; the status is untouched.
    public mutating func flag(project: String, claim claimID: String, by reviewer: Reviewer, reasons: [String], rationale: String?) throws {
        try withClaim(project, claimID) { claim, index in
            claim.reviews.append(ReviewEvent(kind: .flag, reviewer: reviewer, reasons: reasons, rationale: rationale, quoteTags: claim.quotes, state: .open))
        }
    }

    public mutating func comment(project: String, claim claimID: String, by reviewer: Reviewer, text: String) throws {
        try withClaim(project, claimID) { claim, _ in
            claim.reviews.append(ReviewEvent(kind: .comment, reviewer: reviewer, rationale: text, state: .final))
        }
    }

    /// Resolves the open flags (all, or the one given). Returns how many were resolved.
    @discardableResult
    public mutating func resolveFlags(project: String, claim claimID: String, by reviewer: Reviewer, note: String?) throws -> Int {
        try withClaim(project, claimID) { claim, _ in
            let open = claim.reviews.indices.filter { claim.reviews[$0].kind == .flag && claim.reviews[$0].state == .open }
            guard !open.isEmpty else { throw ReviewError.noOpenFlag(claimID) }
            for i in open {
                claim.reviews[i].state = .resolved
                claim.reviews.append(ReviewEvent(kind: .resolution, reviewer: reviewer, rationale: note, state: .final, responds: claim.reviews[i].id))
            }
            return open.count
        }
    }
}

public enum ReviewError: Error, CustomStringConvertible, Equatable {
    case noProposal(String)
    case noOpenFlag(String)
    case needsPerson
    case modelUnknown
    case proposerModelUnknown
    case sameModel(String)

    public var description: String {
        switch self {
        case .noProposal(let c): "\(c) has no pending proposal"
        case .noOpenFlag(let c): "\(c) has no open flag"
        case .needsPerson: "only a person can accept a proposal in this project (an AI may finalize only where the project allows it: `refware project policy <UEF-XXXX> --ai-may-finalize yes`)"
        case .modelUnknown: "cross-model acceptance needs your model: set REFWARE_MODEL"
        case .proposerModelUnknown: "cross-model acceptance needs the proposal's model, and this proposal doesn't record one"
        case .sameModel(let m): "cross-model acceptance: this proposal came from \(m) (or from you) — a different model has to accept it"
        }
    }
}

/// Which errors are refusals worth recording: an attempt to claim more than the evidence
/// allows, or an approval the project doesn't permit. (Typos and missing claims aren't.)
public enum Refusal {
    /// A short code for the refused attempt, or nil if `error` isn't a refusal.
    public static func code(for error: Error) -> String? {
        switch error {
        case EvidenceError.statusNeedsQuote: "no-current-quote"
        case EvidenceError.statusNeedsOutput: "no-current-output"
        case EvidenceError.quoteNotFound: "quote-not-in-pdf"
        case EvidenceError.referenceNotLinkedToClaim: "source-not-linked"
        case ReviewError.needsPerson: "needs-person"
        case ReviewError.sameModel: "same-model"
        case ReviewError.modelUnknown, ReviewError.proposerModelUnknown: "model-unknown"
        default: nil
        }
    }
}
