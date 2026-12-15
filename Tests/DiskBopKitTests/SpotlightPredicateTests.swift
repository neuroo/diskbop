//
//  SpotlightPredicateTests.swift
//  DiskBopKitTests
//
//  The one thing about the media query a compiler cannot check.
//

import Foundation
import Testing
@testable import DiskBopKit

@MainActor
@Suite("The Spotlight query", .serialized)
struct SpotlightPredicateTests {

    /// Starts a real query against a real folder.
    ///
    /// `NSMetadataQuery` translates its predicate into Spotlight's own query
    /// language when it starts, and an operator it cannot express raises an
    /// `NSException` from inside `startQuery()`. Swift cannot catch one: it
    /// goes past every `do`/`catch`, out through whatever was on the stack —
    /// a SwiftUI layout pass, in the crash that found this — and into
    /// `+[NSApplication _crashOnException:]`. So the only way to know the
    /// predicate is acceptable is to hand it to a query and start it, which
    /// is what this does. If it is ever wrong again, this test takes the
    /// runner down rather than somebody's app.
    @Test("the predicate is one Spotlight will accept")
    func theQueryStarts() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "diskbop-spotlight-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let query = NSMetadataQuery()
        query.searchScopes = [folder]
        query.predicate = SpotlightGatherer.mediaPredicate
        query.valueListAttributes = SpotlightGatherer.attributes
        defer { query.stop() }

        // A temporary folder may be outside every indexed scope, so a refusal
        // to run is a fine answer. Raising on the way there is not, and that
        // is what this call is here to catch.
        _ = query.start()
    }

    /// The spelling that crashed, held as the thing not to go back to.
    @Test("and the obvious spelling is not one of them")
    func theOperatorMatters() {
        let predicate = SpotlightGatherer.mediaPredicate
        #expect(!predicate.predicateFormat.contains(" IN "),
                "kMDItemContentTypeTree IN {…} raises inside startQuery()")
        #expect(predicate.predicateFormat.contains("public.image"))
        #expect(predicate.predicateFormat.contains("public.movie"))
    }
}
