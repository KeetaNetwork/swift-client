import Foundation
import BigInt

public enum KeetaApiError: Error {
    case invalidBalanceValue(_ value: String)
    case invalidSupplyValue(_ value: String)
    case clientRepresentativeNotFound(_ address: String)
    case noVotes(errors: [Error])
    case missingAtLeastOneRep
    case feesRequiredButFeeBuilderMissing
    case insufficientVotingWeight(achieved: Double, required: Double)
    case blockAccountMismatch
    case blockHashMismatch
    case blockNotFound(hash: String, errors: [Error])
    case noPendingBlock(errors: [Error])
    case notPublished
    case invalidHeight(_ raw: String)
    case syncPublishFailed(stapleHash: String, rep: ClientRepresentative)
    case rebuildRequired
}

public enum RepsRefresh: Sendable {
    /// Do not query the representatives endpoint.
    case skip
    /// Fetch updates only for currently-known representatives; do not add new ones.
    case existingOnly
    /// Fetch and replace the entire known representative set.
    case replaceAll
}

public actor KeetaApi: HTTPClient {

    public var minVotingWeight: Double = 0.7
    public var preferredRep: ClientRepresentative
    public var reps: [ClientRepresentative]
    
    public nonisolated let networkId: NetworkID
    public nonisolated let baseToken: Account
    
    private let decoder: Decoder = JSONDecoder()

    @TaskLocal private static var autoSyncEnabled = true

    public init(network: NetworkAlias) throws {
        try self.init(config: .create(for: network))
    }
    
    public init(config: NetworkConfig) throws {
        try self.init(reps: config.reps, networkId: config.network.id, baseToken: config.baseToken)
    }
    
    public init(
        reps: [ClientRepresentative],
        networkId: NetworkID,
        baseToken: Account,
        preferredRep: ClientRepresentative? = nil
    ) throws {
        if reps.isEmpty { throw KeetaApiError.missingAtLeastOneRep }
        
        self.reps = reps
        self.preferredRep = preferredRep ?? reps.preferred ?? reps[0]
        self.networkId = networkId
        self.baseToken = baseToken
    }
    
    public func voteQuotes(for blocks: [Block]) async throws -> [VoteQuote] {
        let requests = try KeetaEndpoint.voteQuote(for: blocks, repBaseUrls: Set(reps.map(\.apiUrl)))
        let responses: [VoteQuoteResponse] = try await TaskGroup.load(requests) { try await self.sendRequest(to: $0) }
        return try responses.map { try VoteQuote.create(from: $0.quote.binary) }
    }
    
    public enum VoteType {
        /// `permanentVotes`: existing permanent votes for the block, sent as the request body. When
        /// recovering an old/expired block, they make the rep skip the block timestamp check and issue
        /// a fresh temporary vote it would otherwise reject as expired.
        case temporary(quotes: [VoteQuote]? = nil, permanentVotes: [Vote]? = nil)
        /// `temporaryVotes` selects the reps to ask (each upgrades its own short vote). The request
        /// body is `temporaryVotes + permanentVotes` — the existing permanent votes are added so the
        /// rep sees the full quorum context and grants the permanent vote.
        case permanent(temporaryVotes: [Vote], permanentVotes: [Vote]? = nil)

        var isPermanent: Bool {
            if case .permanent = self { true } else { false }
        }
    }
    
    @available(*, deprecated, message: "Use votes(for blocks: [Block], type: VoteType) method instead.")
    public func votes(for blocks: [Block], temporaryVotes: [Vote]? = nil) async throws -> [Vote] {
        let type: VoteType = if let temporaryVotes {
            .permanent(temporaryVotes: temporaryVotes)
        } else {
            .temporary(quotes: nil)
        }
        return try await votes(for: blocks, type: type)
    }
    
    public func votes(for blocks: [Block], type: VoteType, excluding excludedIssuers: Set<String> = []) async throws -> [Vote] {
        let requests: [Endpoint]
        
        switch type {
        case .temporary(let quotes, let permanentVotes):
            let quotesInfo = Dictionary(uniqueKeysWithValues: quotes?.map({ ($0.issuer.publicKeyString, $0) }) ?? [])
            let repsInfo = Dictionary(uniqueKeysWithValues: reps.filter { !excludedIssuers.contains($0.address) }.map({ ($0.address, $0.apiUrl) }))
            requests = try KeetaEndpoint.temporaryVotes(for: blocks, quotes: quotesInfo, votes: permanentVotes, from: repsInfo)
        case .permanent(let temporaryVotes, let permanentVotes):
            // Determine reps to ask for votes (each upgrades its own short vote)
            let repUrls = Set(try temporaryVotes.map { vote in
                guard let rep = reps.first(where: { $0.address == vote.issuer.publicKeyString }) else {
                    throw KeetaApiError.clientRepresentativeNotFound(vote.issuer.publicKeyString)
                }
                return rep.apiUrl
            })
            // Body = temp votes to upgrade + existing permanent votes (quorum proof).
            requests = try KeetaEndpoint.permanentVotes(for: blocks, temporaryVotes: temporaryVotes + (permanentVotes ?? []), from: repUrls)
        }
        
        // Request votes
        var errors = [Error]()
        
        let votes: [Vote] = try await TaskGroup.load(requests) { request in
            do {
                let result: VoteResponse = try await self.sendRequest(to: request)
                return try Vote.create(from: result.vote.binary)
            } catch {
                if type.isPermanent {
                    // a permanent vote is required for each temporary vote
                    throw error
                } else {
                    if let knownError = error as? RequestError<KeetaErrorResponse>,
                        case .error(_, let keetaError, _) = knownError  {
                        if keetaError.code == .successorVoteExists {
                            // rep has a vote for a previous block
                            throw error
                        }
                    }
                    
                    // silently skip reps that can't provide a temporary vote
                    errors.append(error)
                    return nil
                }
            }
        }.compactMap { $0 }
        
        guard !votes.isEmpty else {
            throw KeetaApiError.noVotes(errors: errors)
        }
        return votes
    }
    
    public func publish(voteStaple: VoteStaple, toAll: Bool = false) async throws {
        let requests = KeetaEndpoint.publish(voteStaple: voteStaple, to: .init((toAll ? reps : [preferredRep]).map(\.apiUrl)))
        
        // Publish VoteStaple to all known reps, as long as one publish succeeded we can return success
        var succeeded = false
        var latestError: Error?
        
        for request in requests {
            do {
                let response: PublishResponse = try await self.sendRequest(to: request)
                
                if !succeeded && response.publish {
                    succeeded = true
                }
            } catch {
                latestError = error
            }
        }
        
        if succeeded { return }
        
        if let latestError {
            throw latestError
        } else {
            throw KeetaApiError.notPublished
        }
    }
    
    public func pendingBlock(for account: Account, refreshReps: RepsRefresh = .replaceAll) async throws -> Block? {
        try await refreshRepresentatives(refreshReps)

        let requests = KeetaEndpoint.pendingBlock(for: account, from: .init(reps.map(\.apiUrl)))

        // Per-rep, fault-tolerant: catch each rep's outcome instead of throwing, so one flaky rep doesn't abort the lookup
        let perRep: [(block: Block?, error: Error?)] = try await TaskGroup.load(requests) { request in
            do {
                let response: PendingBlockResponse = try await self.sendRequest(to: request)
                guard account.publicKeyString == response.account else {
                    throw KeetaApiError.blockAccountMismatch
                }
                guard let blockData = response.block else { return (nil, nil) }
                let block = try Block.create(from: blockData.binary)
                guard block.hash == blockData.hash else {
                    throw KeetaApiError.blockHashMismatch
                }
                return (block, nil)
            } catch {
                return (nil, error)
            }
        }

        var hashCounts = [String: Int]()
        var blocksWithHashes = [String: Block]()
        for block in perRep.compactMap(\.block) {
            hashCounts[block.hash, default: 0] += 1
            blocksWithHashes[block.hash] = block
        }
        let errors = perRep.compactMap(\.error)

        guard !blocksWithHashes.isEmpty else {
            if errors.isEmpty {
                return nil // no pending block
            } else {
                throw KeetaApiError.noPendingBlock(errors: errors)
            }
        }
        
        // Return the block that is repeated on the most reps or the first block
        guard let mostCommonHash = hashCounts.max(by: { $0.value < $1.value })?.key else {
            throw KeetaApiError.noPendingBlock(errors: [NSError(domain: "Most common hash not found", code: 0)])
        }
        return blocksWithHashes[mostCommonHash]
    }
    
    public struct RecoverVotesResult {
        public struct RepFailure {
            public let rep: ClientRepresentative
            public let error: Error

            public init(rep: ClientRepresentative, error: Error) {
                self.rep = rep
                self.error = error
            }
        }

        public let votes: [Vote]
        public let errors: [RepFailure]

        public init(votes: [Vote], errors: [RepFailure]) {
            self.votes = votes
            self.errors = errors
        }
    }

    public func recoverVotes(for account: Account) async throws -> RecoverVotesResult {
        let repUrl = preferredRep.apiUrl
        let pendingBlockRequest = KeetaEndpoint.pendingBlock(for: account, baseUrl: repUrl)
        let pendingBlockResponse: PendingBlockResponse = try await sendRequest(to: pendingBlockRequest)
        
        guard account.publicKeyString == pendingBlockResponse.account else {
            throw KeetaApiError.blockAccountMismatch
        }
        
        guard let block = pendingBlockResponse.block else {
            return RecoverVotesResult(votes: [], errors: []) // no pending block to recover
        }
        return try await recoverVotes(for: block.hash)
    }

    public func recoverVotes(for blockHash: String) async throws -> RecoverVotesResult {
        // Iterate over `reps` directly (not pre-built request URLs) so each per-rep
        // outcome can be paired back to its `ClientRepresentative` for error reporting.
        // Per-rep failures are surfaced via `errors` rather than thrown — recovery should
        // be able to proceed with whatever reps responded. The voting-weight check happens
        // later when the staple is assembled.
        let perRep: [(rep: ClientRepresentative, votes: [Vote], error: Error?)] = try await TaskGroup.load(reps) { rep in
            let request = KeetaEndpoint.vote(for: blockHash, side: .side, baseUrl: rep.apiUrl)
            do {
                let response: BlockVoteResponse = try await self.sendRequest(to: request)
                let parsed = try response.votes?.map { try Vote.create(from: $0.binary) } ?? []
                return (rep: rep, votes: parsed, error: nil)
            } catch {
                return (rep: rep, votes: [], error: error)
            }
        }

        let votes = perRep.flatMap(\.votes)
        let errors: [RecoverVotesResult.RepFailure] = perRep.compactMap { entry in
            entry.error.map { RecoverVotesResult.RepFailure(rep: entry.rep, error: $0) }
        }
        return RecoverVotesResult(votes: votes, errors: errors)
    }

    /// Recovers a partially-published account by re-collecting votes for its pending (or `startBlockHash`) successor block.
    ///
    /// 1. Resolve the block to recover: the successor of `startBlockHash` (any rep) if given, else the account's pending block.
    /// 2. Gather each rep's OWN vote for it — **main** ledger first, then **side** only for reps that
    ///    had no main vote (main perm votes may exist but be insufficient after a weight change; side
    ///    holds fresh short votes). Prefer the longest-validity vote per rep.
    /// 3. Categorize into permanent / temporary / missing.
    /// 4. Reconstruct the full block set the votes refer to.
    /// 5. Fill gaps, per rep (fault-isolated — one failing rep never drops the others):
    ///    - Temp votes from reps with none, sending existing perm votes as proof (so reps accept an
    ///      expired block); a fee block if required and no perm votes yet;
    ///    - Permanent upgrade per short-voting rep, sending all votes as quorum proof.
    /// 6. Build the staple and (best-effort, per rep) transmit only to reps that lacked the main vote.
    public func recoverAccount(
        _ account: Account,
        feeAccount: Account? = nil,
        publish: Bool = true,
        startBlockHash: String? = nil
    ) async throws -> RecoverResult? {
        let successorBlock: Block?
        if let startBlockHash {
            successorBlock = try await successorBlockFromAnyRep(for: startBlockHash)
        } else {
            successorBlock = try await pendingBlock(for: account)
        }
        guard let successorBlock else { return nil }
        let successorHash = successorBlock.hash

        // Step 2: main-ledger own-votes first, side only for reps that had no main vote, merged per rep.
        let (mainVotes, mergedVotes) = try await mergedOwnVotes(for: successorHash)

        // Step 3: categorize.
        var permVotes: [Vote] = []
        var tempVotes: [Vote] = []
        var missingReps: [ClientRepresentative] = []
        for entry in mergedVotes {
            guard let vote = entry.vote else { missingReps.append(entry.rep); continue }
            if vote.permanent {
                permVotes.append(vote)
            } else {
                tempVotes.append(vote)
            }
        }

        // Step 4: reconstruct the block set (perm-preferred vote dictates it).
        let referenceBlockHashes = (permVotes.first ?? tempVotes.first)?.blocks ?? [successorHash]
        var votedOnBlocks: [Block] = try await loadRecoveryBlocks(referenceBlockHashes, includingPending: successorBlock)

        let totalReps = reps.count
        let resolvedFeeAccount = feeAccount ?? account

        // Step 5: fill gaps, per rep (fault-isolated).
        if permVotes.count < totalReps {
            // 5a. Temp votes from reps with none. Send existing perm votes as `permanentVotes` so reps
            //     skip the timestamp check and grant a vote on the (likely expired) block.
            if tempVotes.count < totalReps {
                let existing = permVotes.isEmpty ? nil : permVotes
                let allRepIds = Set(reps.map(\.address))
                for rep in missingReps {
                    let others = allRepIds.subtracting([rep.address])
                    if let got = try? await votes(for: votedOnBlocks, type: .temporary(permanentVotes: existing), excluding: others) {
                        tempVotes += got
                    }
                }
            }

            // 5b. Fee block if required and no perm votes yet (so the perm votes cover it).
            if tempVotes.requiresFees && permVotes.isEmpty {
                let stagedStaple = try VoteStaple.create(from: tempVotes, blocks: votedOnBlocks)
                let feeBlock = try await BlockBuilder.feeBlock(for: stagedStaple, account: resolvedFeeAccount, api: self)
                votedOnBlocks.append(feeBlock)
            }

            // 5c. Upgrade the short-voting reps to permanent, sending the existing permanent votes as
            //     the extra quorum proof they need. Best-effort: a failure leaves recovery to build
            //     from the perm votes already gathered.
            if !tempVotes.isEmpty,
               let got = try? await votes(for: votedOnBlocks, type: .permanent(temporaryVotes: tempVotes, permanentVotes: permVotes)) {
                permVotes += got
            }
        }

        // Step 6: build staple; transmit best-effort only to reps that lacked the main vote (others
        // already hold it). No client-side weight gate — the reps decide quorum.
        let staple = try VoteStaple.create(from: permVotes, blocks: votedOnBlocks)
        let (fees, feeBlockHash) = try Self.resolveAppendedFee(staple: staple, originalBlockCount: referenceBlockHashes.count)

        guard publish else {
            return .readyToPublish(RecoveredStaple(staple: staple, fees: fees, feeBlockHash: feeBlockHash))
        }

        // Transmit only to reps that lacked the main vote — the others already hold the staple.
        let missingMainReps = mainVotes.filter { $0.vote == nil }.map(\.rep)
        if mainVotes.contains(where: { $0.vote != nil }) {
            // Already on the network via ≥1 rep — push to the rest best-effort, ignoring per-rep errors.
            try? await self.publish(voteStaple: staple, to: missingMainReps)
        } else {
            // Not published: the staple must land on at least one rep or recovery failed.
            try await self.publish(voteStaple: staple, to: missingMainReps)
        }
        return .published(PublishResult(staple: staple, fees: fees, feeBlockHash: feeBlockHash))
    }

    /// Each rep's own vote for `blockHash` — main-ledger preferred, side as fallback for reps with no main vote.
    private func mergedOwnVotes(
        for blockHash: String
    ) async throws -> (main: [(rep: ClientRepresentative, vote: Vote?)], merged: [(rep: ClientRepresentative, vote: Vote?)]) {
        let mainVotes = try await repOwnVotes(for: blockHash, side: .main, reps: reps)
        let missingMainReps = mainVotes.filter { $0.vote == nil }.map(\.rep)
        let sideVotes = missingMainReps.isEmpty
            ? []
            : try await repOwnVotes(for: blockHash, side: .side, reps: missingMainReps)
        let merged: [(rep: ClientRepresentative, vote: Vote?)] = mainVotes.map { main in
            guard main.vote == nil else { return main }
            return sideVotes.first { $0.rep.address == main.rep.address } ?? main
        }
        return (mainVotes, merged)
    }

    /// Each rep's OWN vote for `blockHash` on the given ledger side (longest validity), or `nil`.
    /// Mirrors TS `getVote`: a rep may return votes issued by others, so we keep only its own.
    private func repOwnVotes(
        for blockHash: String, side: LedgerSide, reps: [ClientRepresentative]
    ) async throws -> [(rep: ClientRepresentative, vote: Vote?)] {
        try await TaskGroup.load(reps) { rep in
            do {
                let request = KeetaEndpoint.vote(for: blockHash, side: side, baseUrl: rep.apiUrl)
                let response: BlockVoteResponse = try await self.sendRequest(to: request)
                let votes = try (response.votes ?? []).map { try Vote.create(from: $0.binary) }
                let own = votes
                    .filter { $0.issuer.publicKeyString == rep.address }
                    .max { $0.validityTo < $1.validityTo }
                return (rep: rep, vote: own)
            } catch {
                return (rep: rep, vote: nil)
            }
        }
    }

    /// The successor of `hash` from the first rep that has it (mirrors TS `getSuccessorBlock(..., 'ANY')`).
    private func successorBlockFromAnyRep(for hash: String) async throws -> Block? {
        for rep in reps {
            if let block = try? await successorBlock(for: hash, rep: rep) {
                return block
            }
        }
        return nil
    }

    /// Queries the side ledger first (where unpublished/pending recovery blocks live), falling back to the main ledger if not found there.
    private func loadRecoveryBlocks(_ hashes: [String], includingPending pending: Block) async throws -> [Block] {
        var blocks: [Block] = []
        for hash in hashes {
            if hash.uppercased() == pending.hash {
                blocks.append(pending)
                continue
            }
            do {
                blocks.append(try await block(forAnyRep: hash, side: .side))
            } catch {
                blocks.append(try await block(forAnyRep: hash, side: .main))
            }
        }
        return blocks
    }

    private static func resolveAppendedFee(
        staple: VoteStaple,
        originalBlockCount: Int
    ) throws -> (fees: [PublishResult.PaidFee], feeBlockHash: String?) {
        // Anything appended beyond the originally-voted blocks is the fee block.
        guard staple.blocks.count > originalBlockCount, let feeBlock = staple.blocks.last else {
            return ([], nil)
        }
        let fees: [PublishResult.PaidFee] = try feeBlock.rawData.operations
            .compactMap { $0 as? SendOperation }
            .map {
                .init(
                    amount: $0.amount,
                    to: try Account.publicKeyString(from: $0.to),
                    token: try Account.publicKeyString(from: $0.token)
                )
            }
        return (fees, feeBlock.hash)
    }

    public struct AccountHeadInfo {
        public let block: Block
        public let height: BigInt

        public init(block: Block, height: BigInt) {
            self.block = block
            self.height = height
        }
    }
    
    public func accountHeadInfo(for account: Account, rep: ClientRepresentative) async throws -> AccountHeadInfo? {
        let endpoint = KeetaEndpoint.accountHead(for: account, baseUrl: rep.apiUrl)
        let response: AccountHeadInfoResponse = try await sendRequest(to: endpoint)
        guard let blockResponse = response.block, let heightString = response.height else { return nil }
        let block = try Block.create(from: blockResponse.binary)
        guard let height = BigInt(hex: heightString) else {
            throw KeetaApiError.invalidHeight(heightString)
        }
        return AccountHeadInfo(block: block, height: height)
    }
    
    public func successorBlock(for hash: String, rep: ClientRepresentative) async throws -> Block? {
        let endpoint = KeetaEndpoint.successorBlock(for: hash, baseUrl: rep.apiUrl)
        let response: SuccessorBlockResponse = try await sendRequest(to: endpoint)
        guard let successor = response.successorBlock else { return nil }
        return try Block.create(from: successor.binary)
    }
    
    public func voteStaple(for blockHash: String, side: LedgerSide = .main, rep: ClientRepresentative) async throws -> VoteStaple? {
        let voteEndpoint = KeetaEndpoint.vote(for: blockHash, side: side, baseUrl: rep.apiUrl)
        let voteResponse: BlockVoteResponse = try await sendRequest(to: voteEndpoint)
        guard let rawVotes = voteResponse.votes, !rawVotes.isEmpty else { return nil }
        let votes = try rawVotes.map { try Vote.create(from: $0.binary) }

        // All votes reference the same block set — pull each from the same rep.
        let referenced = votes[0].blocks
        var blocks: [Block] = []
        for hash in referenced {
            let blockEndpoint = KeetaEndpoint.block(for: hash, side: side, baseUrl: rep.apiUrl)
            let blockResponse: BlockResponse = try await sendRequest(to: blockEndpoint)
            blocks.append(try Block.create(from: blockResponse.block.binary))
        }
        return try VoteStaple.create(from: votes, blocks: blocks)
    }
    
    public func publish(voteStaple: VoteStaple, to reps: [ClientRepresentative]) async throws {
        let requests = KeetaEndpoint.publish(voteStaple: voteStaple, to: .init(reps.map(\.apiUrl)))
        var succeeded = false
        var latestError: Error?
        for request in requests {
            do {
                let response: PublishResponse = try await sendRequest(to: request)
                if !succeeded && response.publish { succeeded = true }
            } catch {
                latestError = error
            }
        }
        if succeeded { return }
        if let latestError {
            throw latestError
        } else {
            throw KeetaApiError.notPublished
        }
    }

    /// Reconciles the head-block height of `account` across all reps.
    ///
    /// 1. Query each rep for the account's current head info `(block, height)`.
    /// 2. Sort the responses by height; reps that have no head info for the account sort to the bottom (treated as height -1).
    /// 3. If the lowest and highest heights match, the network is in sync — return nil.
    /// 4. Otherwise: ask the highest rep for the successor of the lowest rep's head and pull its full vote staple from the same rep.
    /// 5. If `publish` is true: transmit that staple to every rep currently at the lowest height — if the lowest rep's height didn't move, self-heal via `recoverAccount(startBlockHash:)` from its head.
    ///
    /// Auto-sync (the request-retry trigger that calls back into this method) is disabled for the duration of this call so its own internal API requests cannot recurse into another `syncAccount`.
    public func syncAccount(_ account: Account, publish: Bool = true) async throws -> VoteStaple? {
        try await Self.$autoSyncEnabled.withValue(false) {
            try await self.syncAccountImpl(account, publish: publish)
        }
    }

    private func syncAccountImpl(_ account: Account, publish: Bool) async throws -> VoteStaple? {
        let allReps = self.reps

        // Step 1+2: per-rep head info. Failures are dropped; nil-info reps are kept and
        // sort to the bottom (matching the TS sentinel of -1).
        struct RepHead {
            let rep: ClientRepresentative
            let info: AccountHeadInfo?
        }
        let collected: [RepHead] = try await TaskGroup.load(allReps) { rep in
            let info = try? await self.accountHeadInfo(for: account, rep: rep)
            return RepHead(rep: rep, info: info)
        }
        guard !collected.isEmpty else { return nil }

        let sorted = collected.sorted { lhs, rhs in
            (lhs.info?.height ?? -1) < (rhs.info?.height ?? -1)
        }

        guard let lowest = sorted.first, let highest = sorted.last else { return nil }

        // Step 3: already in sync.
        if lowest.info?.height == highest.info?.height {
            return nil
        }

        // Step 4: missing block + staple from the highest-height rep.
        let lowestHead = lowest.info?.block.hash ?? account.publicKeyString
        guard let successorBlock = try await successorBlock(for: lowestHead, rep: highest.rep) else {
            return nil
        }
        guard let successorStaple = try await voteStaple(for: successorBlock.hash, side: .main, rep: highest.rep) else {
            return nil
        }

        if publish {
            // Step 5: push to every rep at the lowest height (might be a tie of laggy reps).
            let laggyReps = sorted
                .filter { $0.info?.height == lowest.info?.height }
                .map(\.rep)
            for rep in laggyReps {
                // Serial publish to avoid transaction conflicts; ignore per-rep errors
                // (e.g. `LEDGER_BLOCK_ALREADY_EXISTS`).
                try? await self.publish(voteStaple: successorStaple, to: [rep])
            }

            // Verify the lowest rep actually advanced. If it didn't, self-heal by recovering from its
            // head block instead of failing the sync (mirrors keetanet-client PR #1036).
            let updated = try? await accountHeadInfo(for: account, rep: lowest.rep)
            if updated?.height == lowest.info?.height {
                _ = try await recoverAccount(account, publish: true, startBlockHash: lowestHead)
            }
        }

        return successorStaple
    }

    public func certificate(for account: Account, hash: String) async throws -> Certificate {
        let request = KeetaEndpoint.certificate(for: account, hash: hash, baseUrl: preferredRep.apiUrl)
        let response: CertificateResponse = try await sendRequest(to: request)
        return try Certificate.create(from: response.certificate, intermediates: response.intermediates)
    }
    
    public func certificates(for account: Account, enforceCompleteness: Bool = false) async throws -> [Certificate] {
        let request = KeetaEndpoint.certificates(for: account, baseUrl: preferredRep.apiUrl)

        let response: CertificatesResponse = try await sendRequest(to: request)
        
        var certificates = [Certificate]()
        for cert in response.certificates {
            do {
                let certificate = try Certificate.create(from: cert.certificate, intermediates: cert.intermediates)
                certificates.append(certificate)
            } catch {
                if enforceCompleteness {
                    throw error
                }
            }
        }
        return certificates
    }
    
    @discardableResult
    public func publish(blocks: [Block], quotes: [VoteQuote]? = nil, signer: Account? = nil, feeAccount: Account) async throws -> PublishResult {
        try await publish(blocks: blocks, quotes: quotes) {
            try await BlockBuilder.feeBlock(for: $0, account: feeAccount, signer: signer, api: self)
        }
    }

    @discardableResult
    public func publish(
        blocks: [Block],
        quotes: [VoteQuote]? = nil,
        feeBlockBuilder: ((VoteStaple) async throws -> Block)?
    ) async throws -> PublishResult {
        let temporaryVotes = try await votes(for: blocks, type: .temporary(quotes: quotes))
        return try await publish(blocks: blocks, temporaryVotes: temporaryVotes, feeBlockBuilder: feeBlockBuilder)
    }

    /// Recovery-aware convenience publish (fee block is build using from `feeAccount`/`signer`)
    @discardableResult
    nonisolated public func publish(
        quotes: [VoteQuote]? = nil,
        signer: Account? = nil,
        feeAccount: Account,
        buildBlocks: () async throws -> [Block]
    ) async throws -> PublishResult {
        try await publish(quotes: quotes, feeAccount: feeAccount, feeBlockBuilder: {
            try await BlockBuilder.feeBlock(for: $0, account: feeAccount, signer: signer, api: self)
        }, buildBlocks: buildBlocks)
    }

    /// Builds blocks and publishes them, recovering a stuck prior successor on `LEDGER_SUCCESSOR_VOTE_EXISTS`
    ///
    /// `nonisolated` so `buildBlocks` runs in the caller's context; only `recoverAccount`/`publish` hop onto the actor.
    /// The account to recover is derived from the built blocks.
    @discardableResult
    nonisolated public func publish(
        quotes: [VoteQuote]? = nil,
        feeAccount: Account? = nil,
        feeBlockBuilder: ((VoteStaple) async throws -> Block)?,
        buildBlocks: () async throws -> [Block]
    ) async throws -> PublishResult {
        var blocks = try await buildBlocks()

        // Recover-first: if a prior successor is already stuck on this account's head
        if let account = blocks.last?.rawData.account,
           let pending = try await pendingBlock(for: account, refreshReps: .skip) {
            if let lockedReps = try await supersedablePendingVoters(pending) {
                // The stuck block only holds a minority of *permanent* votes. Publish our
                // fresh block voted by that majority excluding the locked reps so their permanent
                // rejection doesn't abort the publish.
                let temporaryVotes = try await votes(for: blocks, type: .temporary(quotes: quotes), excluding: lockedReps)
                return try await publish(blocks: blocks, temporaryVotes: temporaryVotes, feeBlockBuilder: feeBlockBuilder)
            }

            // Try to complete pending block
            let recovered = try await recoverAccount(account, feeAccount: feeAccount, publish: true)
            if let result = publishResult(from: recovered, matching: blocks) {
                return result
            }

            // A different op was recovered (head advanced) — rebuild on the fresh head before publishing.
            blocks = try await buildBlocks()
        }

        do {
            return try await publish(blocks: blocks, quotes: quotes, feeBlockBuilder: feeBlockBuilder)
        } catch {
            // Fallback for a conflict that appears between the pending check and this publish.
            guard error.keetaErrorCode == .successorVoteExists,
                  let account = blocks.last?.rawData.account else { throw error }

            let recovered = try await recoverAccount(account, feeAccount: feeAccount, publish: true)
            if let result = publishResult(from: recovered, matching: blocks) {
                return result
            }

            // Head advanced past a different op. Rebuild on the fresh head and publish once more. If
            // the rebuild still sits on the same parent (`previous`), the builder can't advance
            // (e.g. it closes over pre-built blocks) — hand the rebuild back to the caller. Compare
            // `previous`, NOT the hash: `seal()` stamps a fresh timestamp so the hash always changes.
            let rebuilt = try await buildBlocks()
            guard Set(rebuilt.map(\.rawData.previous)) != Set(blocks.map(\.rawData.previous)) else {
                throw KeetaApiError.rebuildRequired
            }
            return try await publish(blocks: rebuilt, quotes: quotes, feeBlockBuilder: feeBlockBuilder)
        }
    }

    /// Returns if the public results matches the account and operations of the provided blocks, required for account recovery to avoid re-publishing/double-execution
    nonisolated private func publishResult(from recovered: RecoverResult?, matching blocks: [Block]) -> PublishResult? {
        guard case .published(let result)? = recovered else { return nil }
        
        let realisesAll = blocks.allSatisfy { ours in
            result.staple.blocks.contains { $0.representsSameOperation(as: ours) }
        }
        return realisesAll ? result : nil
    }

    /// When the stuck `pending` block is *unrecoverable* — its permanent votes are at/below the reps'
    /// 1/4 temporary-vote floor, so reps refuse the gap-fill votes needed to complete it — returns the
    /// reps permanently committed to it (to exclude when voting a fresh successor). Otherwise `nil`.
    ///
    /// At/below 1/4 permanent weight, the free reps necessarily hold ≥ 3/4 (a super-majority) and can
    /// finalize a fresh block, orphaning the dead stuck block. *Above* 1/4 the stuck block is still
    /// completable via `recoverAccount` (its existing permanent votes are sent as `permanentVotes`), so we
    /// do not supersede.
    func supersedablePendingVoters(_ pending: Block) async throws -> Set<String>? {
        // Use the same main-then-side own-vote gathering as recovery: a permanent vote on the MAIN
        // ledger (e.g. after a partial publish) must count, otherwise a still-recoverable block looks
        // like an empty minority and gets wrongly superseded.
        let (_, merged) = try await mergedOwnVotes(for: pending.hash)
        let permanentVoters = Set(merged.compactMap { entry -> String? in
            guard let vote = entry.vote, vote.permanent else { return nil }
            return entry.rep.address
        })

        let totalWeight = reps.compactMap(\.weight).reduce(BigInt(0), +)
        guard totalWeight > 0 else { return nil }

        let permanentWeight = reps
            .filter { permanentVoters.contains($0.address) }
            .compactMap(\.weight)
            .reduce(BigInt(0), +)

        return Self.isUnrecoverableMinority(permanentWeight: permanentWeight, totalWeight: totalWeight)
            ? permanentVoters
            : nil
    }

    /// A stuck block is an unrecoverable minority when its permanent-vote weight is at/below the reps'
    /// 1/4 temporary-vote floor (`permanentWeight <= totalWeight / 4`, expressed without integer
    /// rounding). Below that the reps refuse the gap-fill votes needed to complete it, so it must be
    /// superseded rather than recovered.
    static func isUnrecoverableMinority(permanentWeight: BigInt, totalWeight: BigInt) -> Bool {
        totalWeight > 0 && permanentWeight * 4 <= totalWeight
    }

    public func validateVotingWeightThreshold(votes: [Vote]) throws {
        let votingIssuers = Set(votes.map { $0.issuer.publicKeyString })
        let totalWeight = reps.compactMap(\.weight).reduce(BigInt(0), +)
        let votingReps = reps.filter { votingIssuers.contains($0.address) }
        let votingWeight = votingReps.compactMap(\.weight).reduce(BigInt(0), +)
        
        let achieved = totalWeight > 0 ? Double(votingWeight) / Double(totalWeight) : 0
        
        // if not all reps are known, skip the local validation
        if votingIssuers.count == votingReps.count && achieved < minVotingWeight {
            throw KeetaApiError.insufficientVotingWeight(achieved: achieved, required: minVotingWeight)
        }
    }

    @discardableResult
    public func publish(
        blocks: [Block],
        temporaryVotes: [Vote],
        feeBlockBuilder: ((VoteStaple) async throws -> Block)?
    ) async throws -> PublishResult {
        try validateVotingWeightThreshold(votes: temporaryVotes)

        let blocksToPublish: [Block]
        let fees: [PublishResult.PaidFee]
        let feeBlockHash: String?
        if temporaryVotes.requiresFees {
            guard let feeBlockBuilder else {
                throw KeetaApiError.feesRequiredButFeeBuilderMissing
            }
            let tempStaple = try VoteStaple.create(from: temporaryVotes, blocks: blocks)
            let feeBlock = try await feeBlockBuilder(tempStaple)
            
            blocksToPublish = blocks + [feeBlock]
            fees = try feeBlock.rawData.operations
                .compactMap { $0 as? SendOperation }
                .map {
                    .init(
                        amount: $0.amount,
                        to: try Account.publicKeyString(from: $0.to),
                        token: try Account.publicKeyString(from: $0.token)
                    )
                }
            feeBlockHash = feeBlock.hash
        } else {
            blocksToPublish = blocks
            fees = []
            feeBlockHash = nil
        }
        
        let permanentVotes = try await votes(for: blocksToPublish, type: .permanent(temporaryVotes: temporaryVotes))
        let voteStaple = try VoteStaple.create(from: permanentVotes, blocks: blocksToPublish)
        try await publish(voteStaple: voteStaple)
        return .init(staple: voteStaple, fees: fees, feeBlockHash: feeBlockHash)
    }
    
    public func block(forAnyRep hash: String, side: LedgerSide? = nil) async throws -> Block {
        let perRep = try await TaskGroup.load(reps) { rep -> Result<Block, Error> in
            do {
                let endpoint = KeetaEndpoint.block(for: hash, side: side, baseUrl: rep.apiUrl)
                let response: BlockResponse = try await self.sendRequest(to: endpoint)
                let block = try Block.create(from: response.block.binary)
                if let expectedBlockHash = response.blockhash, expectedBlockHash.uppercased() != block.hash {
                    return .failure(KeetaApiError.blockHashMismatch)
                }
                return .success(block)
            } catch {
                return .failure(error)
            }
        }

        for result in perRep {
            if case .success(let block) = result { return block }
        }

        let errors: [Error] = perRep.compactMap {
            if case .failure(let error) = $0 { return error }
            return nil
        }
        throw KeetaApiError.blockNotFound(hash: hash, errors: errors)
    }

    public func block(for hash: String, side: LedgerSide? = nil) async throws -> Block {
        let repUrl = preferredRep.apiUrl
        let endpoint = KeetaEndpoint.block(for: hash, side: side, baseUrl: repUrl)
        let response: BlockResponse = try await sendRequest(to: endpoint)
        let block = try Block.create(from: response.block.binary)
        if let expectedBlockHash = response.blockhash, expectedBlockHash != block.hash {
            throw KeetaApiError.blockHashMismatch
        }
        return block
    }
    
    public func block(for account: Account, idempotent: String, side: LedgerSide = .main) async throws -> Block {
        let repUrl = preferredRep.apiUrl
        let endpoint = KeetaEndpoint.block(for: account, idempotent: idempotent, side: side, baseUrl: repUrl)
        let response: BlockResponse = try await sendRequest(to: endpoint)
        let block = try Block.create(from: response.block.binary)
        if let expectedBlockHash = response.blockhash, expectedBlockHash != block.hash {
            throw KeetaApiError.blockHashMismatch
        }
        return block
    }
    
    public func balance(for account: Account, refreshReps: RepsRefresh = .existingOnly) async throws -> AccountBalance {
        try await refreshRepresentatives(refreshReps)

        let repUrl = preferredRep.apiUrl
        let result: AccountStateResponse = try await sendRequest(to: KeetaEndpoint.accountInfo(of: account, baseUrl: repUrl))

        var rawBalances = [String: BigInt]()
        for result in result.balances {
            guard let balance = BigInt(hex: result.balance) else {
                throw KeetaApiError.invalidBalanceValue(result.balance)
            }
            rawBalances[result.token] = balance
        }
        
        return .init(account: result.account, rawBalances: rawBalances, currentHeadBlock: result.currentHeadBlock)
    }
    
    private func refreshRepresentatives(_ strategy: RepsRefresh) async throws {
        switch strategy {
        case .skip:
            return
        case .existingOnly:
            try await updateRepresentatives(replace: false)
        case .replaceAll:
            try await updateRepresentatives(replace: true)
        }
    }

    @discardableResult
    public func updateRepresentatives(replace: Bool = true) async throws -> [ClientRepresentative] {
        let endpoint = KeetaEndpoint.representatives(baseUrl: preferredRep.apiUrl)
        let response: RepresentativesResponse = try await sendRequest(to: endpoint)
        
        func rep(from rep: RepresentativeResponse) -> ClientRepresentative {
            .init(
                address: rep.representative,
                apiUrl: rep.endpoints.api,
                socketUrl: rep.endpoints.p2p,
                weight: BigInt(hex: rep.weight)
            )
        }
        
        if reps.isEmpty || replace {
            reps = response.representatives.map { rep(from: $0) }.filter { $0.hasWeight }
        } else {
            // only update known reps
            for (index, knownRep) in reps.enumerated() {
                if let update = response.representatives
                    .first(where: { $0.representative.lowercased() == knownRep.address.lowercased() }) {
                    let rep = rep(from: update)
                    if rep.hasWeight {
                        reps[index] = rep
                    }
                }
            }
        }
        
        if let preferredRep = reps.preferred {
            self.preferredRep = preferredRep
        }
        
        return reps
    }
    
    public func accountInfo(for account: Account) async throws -> AccountInfo {
        let repUrl = preferredRep.apiUrl
        let result: AccountStateResponse = try await sendRequest(to: KeetaEndpoint.accountInfo(of: account, baseUrl: repUrl))
        
        let supply: BigInt?
        
        if let supplyRaw = result.info.supply {
            guard let infoSupply = BigInt(hex: supplyRaw) else {
                throw KeetaApiError.invalidSupplyValue(supplyRaw)
            }
            supply = infoSupply
        } else {
            supply = nil
        }
        
        let defaultPermission: Permission?

        if let permissionRaw = result.info.defaultPermission {
            defaultPermission = try Permission.parse(permissionRaw)
        } else {
            defaultPermission = nil
        }

        return .init(name: result.info.name, description: result.info.description, metadata: result.info.metadata, supply: supply, defaultPermission: defaultPermission)
    }
    
    public func permissionsReceived(for account: Account, filter: [Account] = []) async throws -> [GrantedPermissions] {
        let request = KeetaEndpoint.permissionsReceived(for: account, filter: filter, baseUrl: preferredRep.apiUrl)
        let response: GrantedPermissionsResponse = try await sendRequest(to: request)
        
        return try response.permissions.map {
            GrantedPermissions(
                principal: try AccountBuilder.create(fromPublicKey: $0.principal),
                target: try $0.target.map { try AccountBuilder.create(fromPublicKey: $0) },
                permission: try Permission.parse($0.permissions)
            )
        }.filter { !$0.permission.isEmpty }
    }
    
    public func grantedPermissions(of account: Account) async throws -> [GrantedPermissions] {
        let request = KeetaEndpoint.grantedPermissions(for: account, baseUrl: preferredRep.apiUrl)
        let response: GrantedPermissionsResponse = try await sendRequest(to: request)
        
        return try response.permissions.map {
            GrantedPermissions(
                principal: try AccountBuilder.create(fromPublicKey: $0.principal),
                target: try $0.target.map { try AccountBuilder.create(fromPublicKey: $0) },
                permission: try Permission.parse($0.permissions)
            )
        }
        .filter { !$0.permission.isEmpty }
    }
    
    public func history(of account: Account, limit: Int = 50, startBlocksHash: String? = nil) async throws -> [VoteStaple] {
        let repUrl = preferredRep.apiUrl
        let request = KeetaEndpoint.history(for: account, limit: limit, startBlocksHash: startBlocksHash, baseUrl: repUrl)
        let response: HistoryResponse = try await sendRequest(to: request)
        return try response.history.map { try VoteStaple.create(from: $0.voteStaple.binary) }
    }
    
    // MARK: - Internal
    
    private func sendRequest<T: Decodable>(to endpoint: Endpoint) async throws -> T {
        do {
            return try await sendRequest(to: endpoint, error: KeetaErrorResponse.self, decoder: decoder)
        } catch let error as RequestError<KeetaErrorResponse> {
            guard Self.autoSyncEnabled,
                  case .error(_, let keetaError, _) = error,
                  keetaError.code == .ledgerNotOpening || keetaError.code == .ledgerNotSuccessor,
                  let accountKeys = keetaError.accounts, !accountKeys.isEmpty
            else {
                throw error
            }

            var didSyncAccount = false
            for accountKey in accountKeys {
                guard let account = try? AccountBuilder.create(fromPublicKey: accountKey) else { continue }
                if (try? await syncAccount(account, publish: true)) != nil {
                    didSyncAccount = true
                }
            }

            guard didSyncAccount else { throw error }

            // Retry once. The retry calls the protocol-extension method directly (not
            // this wrapper), so it bypasses auto-sync without needing a guard flag.
            return try await sendRequest(to: endpoint, error: KeetaErrorResponse.self, decoder: decoder)
        }
    }
}
