import Foundation

public extension Error {

    /// The Keeta ledger/API error `code` this error carries, when it is a decoded server error
    /// (`RequestError<KeetaErrorResponse>.error`); `nil` for any other error.
    var keetaErrorCode: ErrorCode? {
        guard let requestError = self as? RequestError<KeetaErrorResponse>,
              case .error(_, let response, _) = requestError else { return nil }
        return response.code
    }
}
