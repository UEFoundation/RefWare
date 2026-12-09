import Foundation

/// Adds PDFs from disk straight into a project (and sub-project): each file is identified
/// from its own text (DOI, arXiv ID, title) against the registries and the library, then
/// copied into PDFs/ under its IDI name. A PDF the library already has is filed, not added twice.
public struct PDFImport: Sendable {
    public enum Outcome: Sendable, Equatable {
        /// A new record, registry-verified.
        case added(IDI, verified: Bool)
        /// A new record whose details couldn't be confirmed — check it in Review.
        case placeholder(IDI)
        /// The PDF (or its work) is already in the library; that record was filed here.
        case existing(IDI, attached: Bool)
        case failed(String)
    }

    public struct Item: Sendable {
        public var file: URL
        public var outcome: Outcome
        public var evidence: String?
    }

    public var cascade: SearchCascade

    public init(cascade: SearchCascade) { self.cascade = cascade }

    public func run(_ files: [URL], project: String, subproject: String?, library: inout Library,
                    pdfDirectory: URL, now: Date = Date()) async -> [Item] {
        var out: [Item] = []
        for f in files {
            do {
                out.append(try await one(f, project: project, subproject: subproject, library: &library, pdfDirectory: pdfDirectory, now: now))
            } catch {
                out.append(Item(file: f, outcome: .failed("\(error)")))
            }
        }
        return out
    }

    func one(_ file: URL, project: String, subproject: String?, library: inout Library, pdfDirectory: URL, now: Date) async throws -> Item {
        guard let data = try? Data(contentsOf: file), data.starts(with: Data("%PDF".utf8)) else {
            return Item(file: file, outcome: .failed("not a PDF"))
        }
        let tag = ProjectTag(project: project, subprojects: subproject.map { [$0] } ?? [])

        // 1. This exact file is already some record's PDF.
        if let sha = Library.sha256(of: file), let owner = library.owner(ofPDFWithSHA: sha, excluding: 0, pdfDirectory: pdfDirectory) {
            try library.file([owner], in: project, subproject: subproject)
            return Item(file: file, outcome: .existing(owner, attached: false), evidence: "the same file is already IDI \(owner)'s PDF")
        }

        // 2. Identify it from its own text.
        let pages = (try? PDFText.pages(of: data)) ?? []
        let candidates = await PDFIdentifier(cascade: cascade).identify(pages, library: library)
        let pick = PDFIdentifier.confident(candidates)
        let id: IDI
        let outcome: Outcome
        switch pick?.kind {
        case .existing(let e)?:
            let hadPDF = library[e]?.fileName != nil
            try library.file([e], in: project, subproject: subproject)
            if !hadPDF { try library.attachPDF(from: file, to: e, pdfDirectory: pdfDirectory) }
            return Item(file: file, outcome: .existing(e, attached: !hadPDF),
                        evidence: (pick?.evidence ?? "") + (hadPDF ? " — that record already has a PDF, so this copy wasn't attached" : ""))
        case .registry(let m)?:
            id = library.nextIDI
            let verified = pick?.verifies ?? false
            try library.add(m.makeReference(id: id, verified: verified, retrieved: now, projects: [tag]))
            outcome = .added(id, verified: verified)
        case nil:
            // Not identifiable with confidence: the PDF's own properties and cover, kept unverified.
            id = library.nextIDI
            if let m = PDFDetails.read(file), !m.title.isEmpty {
                try library.add(m.makeReference(id: id, verified: false, retrieved: now, projects: [tag]))
            } else {
                try library.add(Reference(id: id, authors: [], year: nil,
                                          title: file.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " "),
                                          projects: [tag],
                                          provenance: Provenance(source: .manual, key: file.lastPathComponent, retrieved: now, verified: false)))
            }
            outcome = .placeholder(id)
        }
        try library.file([id], in: project, subproject: subproject)
        try library.attachPDF(from: file, to: id, pdfDirectory: pdfDirectory)
        return Item(file: file, outcome: outcome, evidence: pick?.evidence)
    }
}

extension PDFImport.Item {
    public var summary: String {
        let name = file.lastPathComponent
        switch outcome {
        case .added(let id, let v): return "\(name) → IDI \(id)\(v ? " (verified)" : " (unverified — check it)")"
        case .placeholder(let id): return "\(name) → IDI \(id) (not identified — check it in Review)"
        case .existing(let id, let attached): return "\(name) → already IDI \(id)\(attached ? "; PDF attached" : "")"
        case .failed(let why): return "\(name): \(why)"
        }
    }
}
