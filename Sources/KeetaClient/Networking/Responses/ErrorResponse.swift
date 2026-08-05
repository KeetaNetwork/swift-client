public struct KeetaErrorResponse: Decodable {
    public let error: Bool
    public let code: ErrorCode
    public let type: ErrorType
    public let message: String
    /// Set when the rep returns a `LEDGER_NOT_OPENING` / `LEDGER_NOT_SUCCESSOR` error,
    /// listing the public-key strings of accounts that need a `syncAccount` before the request can be re-tried.
    public let accounts: [String]?
}

public struct ErrorType: RawRepresentable, Decodable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(from decoder: Swift.Decoder) throws {
        self.rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public static let account = ErrorType(rawValue: "ACCOUNT")
    public static let api = ErrorType(rawValue: "API")
    public static let block = ErrorType(rawValue: "BLOCK")
    public static let certificate = ErrorType(rawValue: "CERTIFICATE")
    public static let client = ErrorType(rawValue: "CLIENT")
    public static let kv = ErrorType(rawValue: "KV")
    public static let ledger = ErrorType(rawValue: "LEDGER")
    public static let permissions = ErrorType(rawValue: "PERMISSIONS")
    public static let vote = ErrorType(rawValue: "VOTE")
}

public struct ErrorCode: RawRepresentable, Decodable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(from decoder: Swift.Decoder) throws {
        self.rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    // LEDGER
    public static let ledgerNotSuccessor = ErrorCode(rawValue: "LEDGER_NOT_SUCCESSOR")
    public static let successorVoteExists = ErrorCode(rawValue: "LEDGER_SUCCESSOR_VOTE_EXISTS")
    public static let ledgerInvalidChain = ErrorCode(rawValue: "LEDGER_INVALID_CHAIN")
    public static let ledgerReceiveNotMet = ErrorCode(rawValue: "LEDGER_RECEIVE_NOT_MET")
    public static let ledgerInvalidBalance = ErrorCode(rawValue: "LEDGER_INVALID_BALANCE")
    public static let ledgerInvalidPermissions = ErrorCode(rawValue: "LEDGER_INVALID_PERMISSIONS")
    public static let ledgerPreviousAlreadyUsed = ErrorCode(rawValue: "LEDGER_PREVIOUS_ALREADY_USED")
    public static let ledgerNotEmpty = ErrorCode(rawValue: "LEDGER_NOT_EMPTY")
    public static let ledgerNotOpening = ErrorCode(rawValue: "LEDGER_NOT_OPENING")
    public static let ledgerOther = ErrorCode(rawValue: "LEDGER_OTHER")
    public static let ledgerInsufficientVotingWeight = ErrorCode(rawValue: "LEDGER_INSUFFICIENT_VOTING_WEIGHT")
    public static let missingRequiredFeeBlock = ErrorCode(rawValue: "LEDGER_MISSING_REQUIRED_FEE_BLOCK")
    public static let quotesMismatch = ErrorCode(rawValue: "LEDGER_QUOTE_MISMATCH")
    public static let ledgerIdempotentKeyAlreadyExists = ErrorCode(rawValue: "LEDGER_IDEMPOTENT_KEY_EXISTS")
    public static let ledgerBlocksDifferFromVotedOn = ErrorCode(rawValue: "LEDGER_BLOCKS_DIFFER_FROM_VOTED_ON")
    // BLOCK
    public static let blockOnlyTokenOperation = ErrorCode(rawValue: "BLOCK_ONLY_TOKEN_OP")
    public static let blockCertificateSubjectMismatch = ErrorCode(rawValue: "BLOCK_CERTIFICATE_SUBJECT_MISMATCH")
    public static let blockIntermediateCertificateOnlyAdd = ErrorCode(rawValue: "BLOCK_INTERMEDIATE_CERTIFICATES_ONLY_ADD")
    public static let blockNoTokenOperation = ErrorCode(rawValue: "BLOCK_NO_TOKEN_OP")
    public static let blockFieldInvalid = ErrorCode(rawValue: "BLOCK_GENERAL_FIELD_INVALID")
    public static let blockInvalidIdentifier = ErrorCode(rawValue: "BLOCK_IDENTIFIER_INVALID")
    public static let blockPermissionsInvalidPrincipal = ErrorCode(rawValue: "BLOCK_PERMISSIONS_INVALID_PRINCIPAL")
    // PERMISSIONS
    public static let permissionFlagsAndTypesCannotMix = ErrorCode(rawValue: "PERMISSIONS_CANNOT_MIX_FLAGS_AND_TYPES")
    // ANCHOR
    public static let assetMovementAnchorKYCShareNeeded = ErrorCode(rawValue: "KEETA_ANCHOR_ASSET_MOVEMENT_KYC_SHARE_NEEDED")
}
