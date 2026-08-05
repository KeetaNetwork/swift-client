import Foundation
import Testing
import KeetaClient

@Suite(.serialized) struct UsernameAnchorTests {

    private func anchor() async throws -> UsernameAnchor {
        let anchors = try await AnchorResolver.usernameAnchors(for: .test)
        let anchor = try #require(anchors.first)
        return anchor
    }
    
    @Test func searchInvalidUsername() async throws {
        let anchor = try await anchor()

        do {
            _ = try await anchor.search(query: "invalid-username")
            Issue.record("Expected search for invalid username to fail")
        } catch RequestError<AnchorError>.error(_, _, _) {
            // expected
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func searchUnclaimedUsername() async throws {
        let anchor = try await anchor()
        let username = randomUsername()

        let results = try await anchor.search(query: username)
        #expect(results.isEmpty)
    }

    @Test func claimProviderIdMismatch() async throws {
        let anchor = try await anchor()
        let account = try AccountBuilder.new()
        let username = randomUsername()

        do {
            try await anchor.claim(for: account, username: "\(username)$keeta")
            Issue.record("Expected providerIdMismatch error")
        } catch UsernameAnchorError.providerIdMismatch {
            // expected
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func claimAndResolve() async throws {
        let anchor = try await anchor()
        let account = try AccountBuilder.new()
        let username = randomUsername()

        let claimed = try await anchor.claim(for: account, username: username)
        #expect(claimed)

        let resolution = try #require(try await anchor.resolve(account: account))
        #expect(resolution.username == username)
        #expect(resolution.account == account.publicKeyString)
        #expect(resolution.providerID == "usernames.test.keeta.com")
    }

    @Test func searchClaimedUsername() async throws {
        let anchor = try await anchor()
        let account = try AccountBuilder.new()
        let username = randomUsername()

        try await anchor.claim(for: account, username: username)

        let results = try await anchor.search(query: username)

        #expect(results.count == 1)
        #expect(results.first?.account == account.publicKeyString)
        #expect(results.first?.username == username)
    }

    @Test func claimAlreadyTakenUsername() async throws {
        let anchor = try await anchor()
        let account = try AccountBuilder.new()
        let anotherAccount = try AccountBuilder.new()
        let username = randomUsername()

        try await anchor.claim(for: account, username: username)

        do {
            try await anchor.claim(for: anotherAccount, username: username)
            Issue.record("Expected error when claiming already taken username")
        } catch UsernameAnchorError.usernameAlreadyTaken {
            // expected
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func transferUsername() async throws {
        let anchor = try await anchor()
        let account = try AccountBuilder.new()
        let anotherAccount = try AccountBuilder.new()
        let username = randomUsername()

        try await anchor.claim(for: account, username: username)

        do {
            try await anchor.claim(for: anotherAccount, username: username, transfer: .fromSigner(account))
        } catch {
            Issue.record("Expected transfer to succeed: \(error)")
            return
        }

        let resolution = try #require(try await anchor.resolve(account: anotherAccount))
        #expect(resolution.username == username)
        #expect(resolution.account == anotherAccount.publicKeyString)

        let oldResolution = try await anchor.resolve(account: account)
        #expect(oldResolution == nil)
    }

    @Test func releaseUsername() async throws {
        let anchor = try await anchor()
        let account = try AccountBuilder.new()
        let username = randomUsername()

        try await anchor.claim(for: account, username: username)

        let released = try await anchor.release(for: account)
        #expect(released)

        let results = try await anchor.search(query: username)
        #expect(results.isEmpty)
    }

    @Test func resolveUnclaimedUsername() async throws {
        let anchor = try await anchor()
        let account = try AccountBuilder.new()

        let resolution = try await anchor.resolve(account: account)
        #expect(resolution == nil)
    }

    @Test func searchMultipleResults() async throws {
        let anchor = try await anchor()
        let prefix = randomUsername()

        let account1 = try AccountBuilder.new()
        let account2 = try AccountBuilder.new()

        let username1 = "\(prefix)_a"
        let username2 = "\(prefix)_b"

        try await anchor.claim(for: account1, username: username1)
        try await anchor.claim(for: account2, username: username2)

        let results = try await anchor.search(query: prefix)

        #expect(results.count >= 2)

        let usernames = Set(results.map(\.username))
        #expect(usernames.contains(username1))
        #expect(usernames.contains(username2))
    }

    // MARK: - Helpers

    private func randomUsername() -> String {
        "test_swift_\(Int.random(in: 1..<9999999))"
    }
}
