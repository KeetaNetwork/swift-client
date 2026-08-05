import Foundation

/// A recovered vote staple ready to be published (returned by `recoverAccount(publish: false)`).
public struct RecoveredStaple {
    public let staple: VoteStaple
    public let fees: [PublishResult.PaidFee]
    public let feeBlockHash: String?

    public init(staple: VoteStaple, fees: [PublishResult.PaidFee], feeBlockHash: String?) {
        self.staple = staple
        self.fees = fees
        self.feeBlockHash = feeBlockHash
    }
}

/// Outcome of `recoverAccount`
public enum RecoverResult {
    case published(PublishResult)
    case readyToPublish(RecoveredStaple)
}
