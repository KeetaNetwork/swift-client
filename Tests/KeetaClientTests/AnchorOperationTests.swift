import Foundation
import Testing
@testable import KeetaClient

struct AnchorOperationTests {

    @Test func urlWithNoParameters_returnsTemplateAsURL() throws {
        let op = AnchorOperation(url: "https://example.com/quote", parameters: [], options: [])

        let resolved = try op.url(with: [:])

        #expect(resolved == URL(string: "https://example.com/quote"))
    }

    @Test func urlWithSingleParameter_substitutesValue() throws {
        let op = AnchorOperation(url: "https://example.com/status/{id}", parameters: ["id"], options: [])

        let resolved = try op.url(with: ["id": "abc123"])

        #expect(resolved == URL(string: "https://example.com/status/abc123"))
    }

    @Test func urlWithMultipleParameters_substitutesAllValues() throws {
        let op = AnchorOperation(
            url: "https://example.com/{kind}/{id}",
            parameters: ["kind", "id"],
            options: []
        )

        let resolved = try op.url(with: ["kind": "status", "id": "abc123"])

        #expect(resolved == URL(string: "https://example.com/status/abc123"))
    }

    @Test func urlWithPercentEncodedBraces_decodesAndSubstitutes() throws {
        let op = AnchorOperation(
            url: "https://example.com/status/%7Bid%7D",
            parameters: ["id"],
            options: []
        )

        let resolved = try op.url(with: ["id": "abc123"])

        #expect(resolved == URL(string: "https://example.com/status/abc123"))
    }

    @Test func urlWithFullyPercentEncodedTemplate_decodesAndSubstitutes() throws {
        let op = AnchorOperation(
            url: "https%3A%2F%2Fexample.com%2Fstatus%2F%7Bid%7D",
            parameters: ["id"],
            options: []
        )

        let resolved = try op.url(with: ["id": "abc123"])

        #expect(resolved == URL(string: "https://example.com/status/abc123"))
    }

    @Test func urlMissingRequiredParameter_throwsMissingUrlParameters() {
        let op = AnchorOperation(url: "https://example.com/status/{id}", parameters: ["id"], options: [])

        #expect {
            try op.url(with: [:])
        } throws: { error in
            guard case let AnchorOperationError.missingUrlParameters(missing) = error else {
                return false
            }
            return missing == ["id"]
        }
    }

    @Test func urlWithExtraParameter_ignoresUnknownKey() throws {
        let op = AnchorOperation(url: "https://example.com/quote", parameters: [], options: [])

        let resolved = try op.url(with: ["unused": "value"])

        #expect(resolved == URL(string: "https://example.com/quote"))
    }

    @Test func urlThatResolvesToInvalidString_throwsInvalidUrl() {
        let op = AnchorOperation(url: "{id}", parameters: ["id"], options: [])

        #expect {
            try op.url(with: ["id": ""])
        } throws: { error in
            if case AnchorOperationError.invalidUrl = error {
                return true
            }
            return false
        }
    }
}
