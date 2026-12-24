import Foundation

public extension Block {

    /// Whether `self` and `other` are the *same logical operation*: same account, same parent
    /// (`previous`), and a byte-identical operation set — ignoring block-level nonce, timestamp and
    /// signature (which differ between two attempts of the same intent).
    func representsSameOperation(as other: Block) -> Bool {
        guard rawData.account.publicKeyString == other.rawData.account.publicKeyString else { return false }
        // Parsed blocks carry a lowercase `previous`, built blocks an uppercase one
        guard rawData.previous.lowercased() == other.rawData.previous.lowercased() else { return false }

        guard let lhs = try? rawData.operations.map({ try $0.tagged() }),
              let rhs = try? other.rawData.operations.map({ try $0.tagged() }) else {
            return false
        }
        return lhs == rhs
    }
}
