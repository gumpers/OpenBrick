import XCTest
@testable import StillCore

final class SubsetURLPolicyCompilerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private var pack: ListPack {
        ListPack(revision: "fixture", publishedAt: now, downloadedAt: now,
                 lists: ["adult": ["adult.test", "shared.test", "www.alias.test"],
                         "gambling": ["gambling.test", "shared.test"],
                         "malware": ["malware.test"]], hashes: [:])
    }
    private var union: Set<String> {
        ["adult.test", "shared.test", "alias.test", "gambling.test", "malware.test", "custom.test", URLDataset.probeKeyword]
    }
    private func compile(_ policy: Policy, union: Set<String>? = nil) throws -> SubsetURLPolicyCompiler {
        try SubsetURLPolicyCompiler(pack: pack, policy: policy, union: union ?? self.union, at: now)
    }

    func testAllCategoryCombinationsAndOverlappingEntries() throws {
        let categories = Category.allCases
        for mask in 0..<8 {
            var p = Policy(); p.blockedCategories = Set(categories.enumerated().compactMap { mask & (1 << $0.offset) != 0 ? $0.element : nil })
            let result = try compile(p)
            var expected: Set<String> = [URLDataset.probeKeyword]
            if p.blockedCategories.contains(.adult) { expected.formUnion(["adult.test", "shared.test", "alias.test"]) }
            if p.blockedCategories.contains(.gambling) { expected.formUnion(["gambling.test", "shared.test"]) }
            if p.blockedCategories.contains(.malware) { expected.insert("malware.test") }
            XCTAssertEqual(Set(result.keywords), expected)
            for key in expected { XCTAssertTrue(SubsetURLPolicyCompiler.contains(result.bloom, key), "false negative: \(key)") }
            for key in union.subtracting(expected) { XCTAssertFalse(SubsetURLPolicyCompiler.contains(result.bloom, key), "excluded collision: \(key)") }
        }
    }

    func testAllowAndBlockPrecedenceAndAliases() throws {
        var p = Policy(); p.blockedCategories = [.adult, .gambling]
        p.exceptions = [try ExceptionRule(host: "alias.test", action: .allow),
                        try ExceptionRule(host: "shared.test", action: .allow),
                        try ExceptionRule(host: "shared.test", action: .block)]
        let result = try compile(p)
        XCTAssertFalse(result.keywords.contains("alias.test"))
        XCTAssertTrue(result.keywords.contains("shared.test"))
        XCTAssertFalse(SubsetURLPolicyCompiler.contains(result.bloom, "alias.test"))
    }

    func testRejectsChildAllowUnderBlockedParentIncludingCustomBlock() throws {
        var p = Policy(); p.blockedCategories = [.adult]
        p.exceptions = [try ExceptionRule(host: "child.adult.test", action: .allow)]
        XCTAssertThrowsError(try compile(p))
        p.blockedCategories = []
        p.exceptions = [try ExceptionRule(host: "child.custom.test", action: .allow), try ExceptionRule(host: "custom.test", action: .block)]
        XCTAssertThrowsError(try compile(p))
    }

    func testRejectsInsufficientUnionAndUnsupportedPolicy() throws {
        var p = Policy(); p.blockedCategories = []
        XCTAssertThrowsError(try compile(p, union: union.subtracting([URLDataset.probeKeyword])))
        XCTAssertThrowsError(try compile(p, union: union.subtracting(["malware.test"])))
        p.exceptions = [try ExceptionRule(host: "outside.test", action: .block)]
        XCTAssertThrowsError(try compile(p))
        p.exceptions = []; p.schedule.enabled = true
        XCTAssertThrowsError(try compile(p))
        p.schedule.enabled = false; p.exceptions = [try ExceptionRule(host: "adult.test", action: .allow, expiresAt: now.addingTimeInterval(10))]
        XCTAssertThrowsError(try compile(p))
    }

    func testCollisionRetriesAndExhaustionFailClosed() throws {
        var p = Policy(); p.blockedCategories = []
        var calls = 0
        let result = try SubsetURLPolicyCompiler(pack: pack, policy: p, union: union, at: now,
            falsePositiveTolerance: 0.000001, firstSeed: 9, maxAttempts: 2,
            collisionCheck: { filter, key in
                calls += 1
                return filter.murmurSeed == 9 || SubsetURLPolicyCompiler.contains(filter, key)
            })
        XCTAssertEqual(result.attempts, 2); XCTAssertEqual(result.bloom.murmurSeed, 10); XCTAssertGreaterThan(calls, 1)
        XCTAssertThrowsError(try SubsetURLPolicyCompiler(pack: pack, policy: p, union: union, at: now,
            falsePositiveTolerance: 0.000001, firstSeed: 9, maxAttempts: 2, collisionCheck: { _, _ in true }))
    }

    func testRejectsWWWExceptionRatherThanWideningItsScope() throws {
        var p = Policy(); p.blockedCategories = [.adult]
        for action in [RuleAction.allow, .block] {
            p.exceptions = [try ExceptionRule(host: "www.alias.test", action: action)]
            XCTAssertThrowsError(try compile(p))
        }
    }

    func testRejectsTooManyExceptionsBeforeScanning() throws {
        var p = Policy()
        let rule = try ExceptionRule(host: "adult.test", action: .allow)
        p.exceptions = Array(repeating: rule, count: 1_025)
        XCTAssertThrowsError(try compile(p))
    }

    func testRealExcludedCollisionIsRejected() throws {
        var p = Policy(); p.blockedCategories = []
        let candidate = try BloomFilter(items: [URLDataset.probeKeyword], falsePositiveTolerance: 0.9, murmurSeed: 3)
        let collision = try XCTUnwrap((0..<1000).map { "x\($0).test" }.first { SubsetURLPolicyCompiler.contains(candidate, $0) })
        XCTAssertThrowsError(try SubsetURLPolicyCompiler(pack: pack, policy: p, union: union.union([collision]), at: now,
                                                        falsePositiveTolerance: 0.9, firstSeed: 3, maxAttempts: 1))
        XCTAssertThrowsError(try compile(p, union: union.union(["www.noncanonical.test"])))
    }

}
