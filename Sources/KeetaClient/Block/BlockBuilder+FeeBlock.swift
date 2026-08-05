import Foundation

public extension BlockBuilder {

    enum FeeToken: Sendable {
        /// Fetch the account's balance and pick a token that covers the fees. Prefers the base token when it has sufficient balance.
        case autoSelect
        /// Pay fees with the specified token. No balance lookup is performed.
        case dedicated(Account)
        /// Pay fees with the network's base token. No balance lookup is performed.
        case base
    }

    static func feeBlock(
        for voteStape: VoteStaple,
        account: Account,
        signer: Account? = nil,
        feeToken: FeeToken = .autoSelect,
        network: NetworkConfig
    ) async throws -> Block {
        try await feeBlock(for: voteStape, account: account, signer: signer, feeToken: feeToken, api: KeetaApi(config: network))
    }

    static func feeBlock(
        for voteStape: VoteStaple,
        account: Account,
        signer: Account? = nil,
        feeToken: FeeToken = .autoSelect,
        api: KeetaApi
    ) async throws -> Block {
        func resolvePrevious(balance: AccountBalance? = nil) async throws -> String? {
            if let block = voteStape.blocks.last(where: { $0.rawData.account.publicKeyString == account.publicKeyString }) {
                return block.hash
            }
            if let balance {
                return balance.currentHeadBlock
            }
            return try await api.balance(for: account, refreshReps: .skip).currentHeadBlock
        }

        let previous: String?
        let resolvedFeeToken: Account?

        switch feeToken {
        case .autoSelect:
            let balance = try await api.balance(for: account, refreshReps: .skip)
            resolvedFeeToken = try balance.selectFeeToken(for: voteStape, baseToken: api.baseToken)
            previous = try await resolvePrevious(balance: balance)
        case .dedicated(let token):
            resolvedFeeToken = token
            previous = try await resolvePrevious()
        case .base:
            resolvedFeeToken = nil
            previous = try await resolvePrevious()
        }

        return try feeBlock(
            for: voteStape.votes,
            account: account,
            signer: signer,
            feeToken: resolvedFeeToken,
            networkId: api.networkId,
            baseToken: api.baseToken,
            previous: previous
        )
    }

    static func feeBlock(
        for votes: [Vote],
        account: Account,
        signer: Account? = nil,
        network: NetworkConfig,
        feeToken: Account? = nil,
        previous: String?
    ) throws -> Block {
        try feeBlock(
            for: votes,
            account: account,
            signer: signer,
            feeToken: feeToken,
            networkId: network.network.id,
            baseToken: network.baseToken,
            previous: previous
        )
    }

    static func feeBlock(
        for votes: [Vote],
        account: Account,
        signer: Account? = nil,
        feeToken: Account? = nil,
        networkId: NetworkID,
        baseToken: Account,
        previous: String?
    ) throws -> Block {
        guard (signer ?? account).canSign else {
            throw BlockBuilderError.insufficentDataToSignBlock
        }

        // Treat an explicit base token as "no preference" aka nil
        let preferredFeeToken: Account? = feeToken?.publicKeyString == baseToken.publicKeyString ? nil : feeToken

        // Pay each vote issuer aka rep their respective fee.
        var operations = [SendOperation]()
        for vote in votes {
            guard vote.requiresFee, let fee = vote.fee else { continue }

            let entry: FeeEntry
            if let preferredFeeToken {
                guard let match = fee.entry(for: preferredFeeToken) else {
                    throw BlockBuilderError.noFeeEntryForToken
                }
                entry = match
            } else {
                // Prefer base token, fall back to first available entry
                guard let match = fee.entry(for: baseToken, isBaseToken: true) ?? fee.entries.first else {
                    throw BlockBuilderError.noFeeEntryForToken
                }
                entry = match
            }
            let send = try SendOperation(
                amount: TokenAmount(raw: entry.amount),
                to: entry.payTo ?? vote.issuer,
                token: entry.token ?? baseToken
            )
            operations.append(send)
        }

        return try BlockBuilder(purpose: .fee)
            .start(from: previous, network: networkId)
            .add(account: account)
            .add(signer: signer)
            .add(operations: operations)
            .seal()
    }
}
