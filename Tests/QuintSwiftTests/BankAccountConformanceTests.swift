import Foundation
import QuintSwift
import XCTest

/// End-to-end conformance test for `Examples/BankAccount.qnt`.
final class BankAccountConformanceTests: XCTestCase {
    private var traceURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("bank-account-seed-42.itf.json")
    }

    func testBankAccountConformsToTrace() throws {
        let fixture = try ITFTraceFixture.load(url: traceURL, seed: 42)
        let report = QuintReplay.run(BankAccountDriver.self, fixtures: [fixture])

        XCTAssertTrue(report.passed, report.summary)
        XCTAssertEqual(report.tracesReplayed, 1)
        XCTAssertEqual(report.stepsReplayed, 5)
        XCTAssertTrue(report.failures.isEmpty)
    }

    func testBuggyBankAccountReportsExactDivergenceAndReproduceCommand() throws {
        let fixture = try ITFTraceFixture.load(url: traceURL, seed: 42)
        let report = QuintReplay.run(BuggyBankAccountDriver.self, fixtures: [fixture])

        XCTAssertFalse(report.passed)
        XCTAssertEqual(report.tracesReplayed, 1)
        XCTAssertEqual(report.stepsReplayed, 1)
        XCTAssertEqual(report.failures.count, 1)

        let failure = try XCTUnwrap(report.failures.first)
        XCTAssertEqual(failure.file, "bank-account-seed-42.itf.json")
        XCTAssertEqual(failure.seed, 42)
        XCTAssertEqual(failure.stateIndex, 2)
        XCTAssertEqual(failure.actionTaken, "withdraw")
        XCTAssertEqual(failure.expected, "BankAccountState(balance: 20, frozen: false)")
        XCTAssertEqual(failure.actual, "BankAccountState(balance: 19, frozen: false)")
        XCTAssertEqual(failure.reproduce, "quint run --mbt --seed 42 BankAccount.qnt")
        XCTAssertEqual(
            report.summary,
            """
            1 trace(s), 1 step(s) replayed, 1 failure(s)

            bank-account-seed-42.itf.json seed 42 state 2 action withdraw
            - expected: BankAccountState(balance: 20, frozen: false)
            + actual:   BankAccountState(balance: 19, frozen: false)
            Reproduce this error with `quint run --mbt --seed 42 BankAccount.qnt`
            """
        )
    }
}

// MARK: - System Under Test

private struct BankAccountState: Equatable, CustomStringConvertible {
    let balance: Int64
    let frozen: Bool

    var description: String {
        "BankAccountState(balance: \(balance), frozen: \(frozen))"
    }
}

private struct BankAccount {
    private(set) var balance: Int64
    private(set) var frozen: Bool
    private let withdrawFee: Int64

    init(balance: Int64 = 0, frozen: Bool = false, withdrawFee: Int64 = 0) {
        self.balance = balance
        self.frozen = frozen
        self.withdrawFee = withdrawFee
    }

    mutating func deposit(_ amount: Int64) {
        guard !frozen, amount > 0 else { return }
        balance += amount
    }

    mutating func withdraw(_ amount: Int64) {
        guard !frozen, amount > 0, amount <= balance else { return }
        balance -= (amount + withdrawFee)
    }

    mutating func freeze() {
        frozen = true
    }

    mutating func unfreeze() {
        frozen = false
    }
}

// MARK: - Drivers

private struct BankAccountDriver: QuintDriver {
    static let module = "BankAccount"
    static let slice = "core"

    private var account: BankAccount

    init(initial: QuintStep) throws {
        let state = try Self.projection(of: initial)
        self.account = BankAccount(balance: state.balance, frozen: state.frozen)
    }

    mutating func apply(_ step: QuintStep) throws {
        try applyStep(step, to: &account)
    }

    func projection() -> BankAccountState {
        BankAccountState(balance: account.balance, frozen: account.frozen)
    }

    static func projection(of step: QuintStep) throws -> BankAccountState {
        try decodeBankAccountState(step)
    }
}

/// Identical driver wired to a buggy `BankAccount` that deducts an unintended 1-unit withdrawal fee.
private struct BuggyBankAccountDriver: QuintDriver {
    static let module = "BankAccount"
    static let slice = "core"

    private var account: BankAccount

    init(initial: QuintStep) throws {
        let state = try Self.projection(of: initial)
        self.account = BankAccount(balance: state.balance, frozen: state.frozen, withdrawFee: 1)
    }

    mutating func apply(_ step: QuintStep) throws {
        try applyStep(step, to: &account)
    }

    func projection() -> BankAccountState {
        BankAccountState(balance: account.balance, frozen: account.frozen)
    }

    static func projection(of step: QuintStep) throws -> BankAccountState {
        try decodeBankAccountState(step)
    }
}

private func applyStep(_ step: QuintStep, to account: inout BankAccount) throws {
    switch step.actionTaken {
    case "deposit":
        account.deposit(try requireIntPick("depositAmount", in: step))
    case "withdraw":
        account.withdraw(try requireIntPick("withdrawAmount", in: step))
    case "freeze":
        account.freeze()
    case "unfreeze":
        account.unfreeze()
    default:
        throw QuintDriverError.unknownAction(step.actionTaken)
    }
}

private func requireIntPick(_ name: String, in step: QuintStep) throws -> Int64 {
    guard let pick = step.nondetPicks[name], let value = pick else {
        throw QuintDriverError.unmappedValue(name, .variant(tag: "None", value: .tuple([])))
    }
    guard case .int(let amount) = value else {
        throw QuintDriverError.unmappedValue(name, value)
    }
    return amount
}

private func decodeBankAccountState(_ step: QuintStep) throws -> BankAccountState {
    guard case .int(let balance)? = step.state["balance"] else {
        throw QuintDriverError.unmappedValue("balance", step.state["balance"] ?? .record([:]))
    }
    guard case .bool(let frozen)? = step.state["frozen"] else {
        throw QuintDriverError.unmappedValue("frozen", step.state["frozen"] ?? .record([:]))
    }
    return BankAccountState(balance: balance, frozen: frozen)
}
