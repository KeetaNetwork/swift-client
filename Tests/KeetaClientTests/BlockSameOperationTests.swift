import XCTest
import KeetaClient

/// Verifies `Block.representsSameOperation(as:)` — the recognition primitive used to tell whether a
/// recovered `LEDGER_SUCCESSOR_VOTE_EXISTS` successor is the same logical operation a fresh publish
/// attempt was about to submit (so recovery can report success instead of double-executing).
final class BlockSameOperationTests: XCTestCase {

    private let seed = "2401D206735C20485347B9A622D94DE9B21F2F1450A77C42102237FA4077567D"
    private let baseToken = try! AccountBuilder.create(fromPublicKey: "keeta_apawchjv3mp6odgesjluzgolzk6opwq3yzygmor2ojkkacjb4ra6anxxzwsti")

    private let t1 = Block.dateFormatter.date(from: "2026-01-01T00:00:00.000Z")!
    private let t2 = Block.dateFormatter.date(from: "2026-01-02T12:34:56.000Z")!

    // The two ingredients that differ between two attempts of the same intent are the block's
    // timestamp and (indirectly) its hash — never the operation set. A match must ignore them.
    func test_sameOperationDifferentTimestamp_matches() throws {
        let signer = try AccountBuilder.create(fromSeed: seed, index: 0, algorithm: .ED25519)
        let recipient = try AccountBuilder.create(fromSeed: seed, index: 1, algorithm: .ED25519)
        let previous = try openingBlock(signer: signer).hash

        let attempt1 = try BlockBuilder()
            .start(from: previous, network: 0)
            .add(signer: signer)
            .add(operation: SendOperation(amount: TokenAmount(raw: 10), to: recipient, token: baseToken))
            .seal(created: t1)
        let attempt2 = try BlockBuilder()
            .start(from: previous, network: 0)
            .add(signer: signer)
            .add(operation: SendOperation(amount: TokenAmount(raw: 10), to: recipient, token: baseToken))
            .seal(created: t2)

        XCTAssertNotEqual(attempt1.hash, attempt2.hash, "Timestamps differ, so the blocks must differ")
        XCTAssertTrue(attempt1.representsSameOperation(as: attempt2))
    }

    // Recovery compares blocks parsed from the network with blocks built locally. Parsing yields a
    // lowercase `previous`, the builder an uppercase one.
    func test_sameOperationParsedFromNetwork_matches() throws {
        let signer = try AccountBuilder.create(fromSeed: seed, index: 0, algorithm: .ED25519)
        let recipient = try AccountBuilder.create(fromSeed: seed, index: 1, algorithm: .ED25519)
        let previous = try openingBlock(signer: signer).hash

        for version in [Block.Version.v1, .v2] {
            // `nil` covers the first block of an account
            for previous in [previous, nil] {
                let stuck = try BlockBuilder(version: version)
                    .start(from: previous, network: 0)
                    .add(signer: signer)
                    .add(operation: SendOperation(amount: TokenAmount(raw: 10), to: recipient, token: baseToken))
                    .seal(created: t1)
                let retry = try BlockBuilder(version: version)
                    .start(from: previous, network: 0)
                    .add(signer: signer)
                    .add(operation: SendOperation(amount: TokenAmount(raw: 10), to: recipient, token: baseToken))
                    .seal(created: t2)
                let recovered = try Block.create(from: stuck.base64String())

                XCTAssertEqual(recovered.hash, stuck.hash)
                XCTAssertTrue(recovered.representsSameOperation(as: retry), "Version: \(version)")
                XCTAssertTrue(retry.representsSameOperation(as: recovered), "Version: \(version)")
            }
        }
    }

    func test_differentAmount_doesNotMatch() throws {
        let signer = try AccountBuilder.create(fromSeed: seed, index: 0, algorithm: .ED25519)
        let recipient = try AccountBuilder.create(fromSeed: seed, index: 1, algorithm: .ED25519)
        let previous = try openingBlock(signer: signer).hash

        let ten = try BlockBuilder()
            .start(from: previous, network: 0)
            .add(signer: signer)
            .add(operation: SendOperation(amount: TokenAmount(raw: 10), to: recipient, token: baseToken))
            .seal(created: t1)
        let twenty = try BlockBuilder()
            .start(from: previous, network: 0)
            .add(signer: signer)
            .add(operation: SendOperation(amount: TokenAmount(raw: 20), to: recipient, token: baseToken))
            .seal(created: t1)

        XCTAssertFalse(ten.representsSameOperation(as: twenty))
    }

    func test_differentPrevious_doesNotMatch() throws {
        let signer = try AccountBuilder.create(fromSeed: seed, index: 0, algorithm: .ED25519)
        let recipient = try AccountBuilder.create(fromSeed: seed, index: 1, algorithm: .ED25519)

        let previousA = try openingBlock(signer: signer).hash
        let previousB = try BlockBuilder()
            .start(from: previousA, network: 0)
            .add(signer: signer)
            .add(operation: SendOperation(amount: TokenAmount(raw: 1), to: recipient, token: baseToken))
            .seal(created: t1)
            .hash

        let onA = try BlockBuilder()
            .start(from: previousA, network: 0)
            .add(signer: signer)
            .add(operation: SendOperation(amount: TokenAmount(raw: 10), to: recipient, token: baseToken))
            .seal(created: t1)
        let onB = try BlockBuilder()
            .start(from: previousB, network: 0)
            .add(signer: signer)
            .add(operation: SendOperation(amount: TokenAmount(raw: 10), to: recipient, token: baseToken))
            .seal(created: t1)

        XCTAssertFalse(onA.representsSameOperation(as: onB), "Same op on a different parent is not the same operation")
    }

    // MARK: - Helper

    private func openingBlock(signer: Account) throws -> Block {
        try BlockBuilder()
            .start(from: nil, network: 0)
            .add(signer: signer)
            .add(operation: SetRepOperation(to: signer))
            .seal(created: t1)
    }
}
