import Foundation

public struct AnchorError: Error, Decodable {

    public let name: String
    public let error: String
    public let fields: [ValidationField]?
    public let certificateRequiredKind: AnchorCertificateRequiredKind?
    public let acceptedIssuers: [[AnchorIssuerDistinguishedName]]?

    public struct ValidationField: Decodable {
        public let path: String?
        public let message: String
        public let expected: String?
        public let receivedValue: AnyReceivedValue?
        public let allowedValues: [String]?
    }

    /// Type-erased Decodable to handle `receivedValue: unknown` from the server.
    public struct AnyReceivedValue: Decodable, CustomStringConvertible {
        public let value: Any

        public init(from decoder: Swift.Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let string = try? container.decode(String.self) {
                value = string
            } else if let int = try? container.decode(Int.self) {
                value = int
            } else if let double = try? container.decode(Double.self) {
                value = double
            } else if let bool = try? container.decode(Bool.self) {
                value = bool
            } else {
                value = try container.decode(String.self)
            }
        }

        public var description: String { "\(value)" }
    }

    enum CodingKeys: String, CodingKey {
        case name, error, data
    }

    enum DataKeys: String, CodingKey {
        case fields, acceptedIssuers, kind
    }

    public init(from decoder: Swift.Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Unknown"
        error = try container.decodeIfPresent(String.self, forKey: .error) ?? "Unknown error"

        if let dataContainer = try? container.nestedContainer(keyedBy: DataKeys.self, forKey: .data) {
            fields = try dataContainer.decodeIfPresent([ValidationField].self, forKey: .fields)
            certificateRequiredKind = try dataContainer.decodeIfPresent(AnchorCertificateRequiredKind.self, forKey: .kind)
            acceptedIssuers = try dataContainer.decodeIfPresent([[AnchorIssuerDistinguishedName]].self, forKey: .acceptedIssuers)
        } else {
            fields = nil
            certificateRequiredKind = nil
            acceptedIssuers = nil
        }
    }
}

extension AnchorError: LocalizedError {
    public var errorDescription: String? { error }
}

extension AnchorError {

    enum ServerError: String {
        case certificateRequired = "KeetaAnchorCertificateRequiredError"
    }

    /// View of this error as a typed `AnchorCertificateRequiredError`, or `nil`
    /// when the payload is not a cert-chain gate failure.
    public var asCertificateRequiredError: AnchorCertificateRequiredError? {
        guard
            name == ServerError.certificateRequired.rawValue,
            let kind = certificateRequiredKind,
            let issuers = acceptedIssuers
        else { return nil }
        return AnchorCertificateRequiredError(kind: kind, acceptedIssuers: issuers, message: error)
    }
}

// MARK: - Certificate Required

/// Mirrors `KeetaAnchorCertificateRequiredKind` in the TS anchor lib.
public enum AnchorCertificateRequiredKind: String, Decodable, Equatable {
    /// Account has no on-chain certificates published at all.
    case missing
    /// Account has certificates but none chain to an accepted issuer.
    case untrusted
}

/// Component of a distinguished name, mirroring the TS `{ name, value }` pairs.
public struct AnchorIssuerDistinguishedName: Decodable, Equatable {
    public let name: String
    public let value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// Thrown when an anchor operation is rejected because the calling account
/// does not satisfy the server's `requireCertificateChain` gate.
///
/// Outer array of `acceptedIssuers` is OR (any-of), inner array is AND (all-of).
public struct AnchorCertificateRequiredError: Error, LocalizedError, Equatable {
    public let kind: AnchorCertificateRequiredKind
    public let acceptedIssuers: [[AnchorIssuerDistinguishedName]]
    public let message: String

    public init(
        kind: AnchorCertificateRequiredKind,
        acceptedIssuers: [[AnchorIssuerDistinguishedName]],
        message: String
    ) {
        self.kind = kind
        self.acceptedIssuers = acceptedIssuers
        self.message = message
    }

    public var errorDescription: String? { message }
}

// MARK: - Classification helpers

public extension AnchorIssuerDistinguishedName {

    /// Parse the `acceptedIssuerDNs` field as it appears in service metadata.
    /// Returns `nil` when the field is missing; throws when it is malformed.
    static func parseList(_ raw: Any?) throws -> [[AnchorIssuerDistinguishedName]]? {
        guard let raw else { return nil }
        guard let outer = raw as? [Any] else {
            throw AnchorIssuerDistinguishedNameError.invalidShape
        }
        return try outer.map { inner in
            guard let pairs = inner as? [Any] else {
                throw AnchorIssuerDistinguishedNameError.invalidShape
            }
            return try pairs.map { pair in
                guard
                    let dict = pair as? [String: Any],
                    let name = dict["name"] as? String,
                    let value = dict["value"] as? String
                else {
                    throw AnchorIssuerDistinguishedNameError.invalidShape
                }
                return AnchorIssuerDistinguishedName(name: name, value: value)
            }
        }
    }
}

public enum AnchorIssuerDistinguishedNameError: Error, Equatable {
    case invalidShape
}

public extension AnchorCertificateRequiredError {

    /// Returns an `AnchorCertificateRequiredError` when the underlying `RequestError`
    /// payload matches the cert-required envelope. Otherwise returns `error` unchanged,
    /// so callers can use it directly: `throw AnchorCertificateRequiredError.promote(error)`.
    static func promote(_ error: Error) -> Error {
        // Typed flow: sendRequest(to:error: AnchorError.self ...)
        if let typed = error as? RequestError<AnchorError>,
           case .error(_, let anchorError, _) = typed,
           let cert = anchorError.asCertificateRequiredError {
            return cert
        }
        // Untyped flow: raw URLRequest paths (StorageAnchor put/get/delete/...)
        if let untyped = error as? RequestError<Error>,
           case .invalidResponse(_, let body) = untyped,
           let bodyData = body?.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(AnchorError.self, from: bodyData),
           let cert = decoded.asCertificateRequiredError {
            return cert
        }
        return error
    }
}
