import XCTest
@testable import SnapBar

/// Every key below is fake. Prefixes are split so secret scanners don't flag this file.
final class PrivateInfoTests: XCTestCase {
    /// The shipped default; phone is opt-in because it flags any long digit run.
    private let defaultKinds: Set<PrivateKind> = [.email, .key, .card]

    private func found(_ text: String, _ kinds: Set<PrivateKind>? = nil) -> [(PrivateKind, String)] {
        PrivateInfo.scan(text, kinds: kinds ?? defaultKinds).map { ($0.0, String(text[$0.1])) }
    }

    private func assertFinds(_ kind: PrivateKind, _ secret: String, file: StaticString = #filePath, line: UInt = #line) {
        let hits = found("before \(secret) after")
        XCTAssertEqual(hits.count, 1, "\(secret)", file: file, line: line)
        XCTAssertEqual(hits.first?.0, kind, file: file, line: line)
        XCTAssertEqual(hits.first?.1, secret, file: file, line: line)
    }

    private func assertClean(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(found(text).isEmpty, "\(text) -> \(found(text))", file: file, line: line)
    }

    private let fake16 = "FAKE0000FAKE0000"

    // MARK: - Email

    func testEmail() {
        assertFinds(.email, "jane.doe+test@example.com")
        assertClean("icon@2x.png and @mention and name at example dot com")
    }

    // MARK: - Keys

    func testStripeKeys() {
        assertFinds(.key, "sk_" + "live_" + fake16)
        assertFinds(.key, "sk_" + "test_" + fake16)
        assertFinds(.key, "rk_" + "live_" + fake16)
        // How text recognition reads "live" in a monospaced font.
        assertFinds(.key, "sk_" + "1ive_" + fake16)
        assertClean("sk_" + "live_short")
    }

    func testOpenAIAndAnthropicKeys() {
        assertFinds(.key, "sk-" + "proj-" + "FAKEfake0000FAKEfake0000")
        assertFinds(.key, "sk-" + "ant-" + "api03-FAKEfake0000FAKEfake0000")
        assertClean("desk-organizer-and-chair-set-for-the-office")
        assertClean("task-sk-" + "FAKEFAKEFAKEFAKEFAKEFAKE")
    }

    func testGitHubTokens() {
        assertFinds(.key, "gh" + "p_" + String(repeating: "F4KE", count: 9))
        assertFinds(.key, "github" + "_pat_" + String(repeating: "F4KE_", count: 9))
        assertClean("gh" + "p_" + String(repeating: "F4KE", count: 8))
    }

    func testAWSKeys() {
        assertFinds(.key, "AK" + "IA" + "FAKEFAKEFAKE0000")
        assertClean("AK" + "IA" + "FAKE")
        assertClean("AK" + "IA" + "FAKEFAKEFAKE00000000")
    }

    func testSlackGoogleJWTAndPEM() {
        assertFinds(.key, "xo" + "xb-" + "0000-FAKEFAKEFAKE")
        assertFinds(.key, "AI" + "za" + String(repeating: "F", count: 35))
        assertFinds(.key, "ey" + "JhbGciOiJIUzI1.eyJzdWIiOiJmYWtl.FAKEsignature00")
        assertFinds(.key, "-----BEGIN " + "RSA PRIVATE KEY-----")
        assertClean("-----BEGIN PUBLIC KEY-----")
        assertClean("xo" + "xb-short")
    }

    func testNoGenericRandomStringRule() {
        assertClean("commit 3f5e2a9c1b7d4e6f8a0b2c4d6e8f0a1b3c5d7e9f")
        assertClean("id 123e4567-e89b-12d3-a456-426614174000")
    }

    // MARK: - Cards

    func testCardLuhn() {
        assertFinds(.card, "4242 4242 4242 4242")
        assertFinds(.card, "4242-4242-4242-4242")
        assertFinds(.card, "4242424242424242")
        assertClean("4242 4242 4242 4241")
    }

    func testCardFollowedByExpiryOrCVC() {
        XCTAssertEqual(found("4242 4242 4242 4242 12/28").map(\.1), ["4242 4242 4242 4242"])
        XCTAssertEqual(found("Card 4242 4242 4242 4242 123").map(\.1), ["4242 4242 4242 4242"])
    }

    func testCardFalsePositives() {
        // Luhn-valid but starts with 1: timestamps and order numbers.
        assertClean("1000000000009")
        assertClean("build 2026-12-02 10.15.30")
        assertClean("12 digits 424242424242")
    }

    // MARK: - Phone

    func testPhoneIsOptIn() {
        let text = "Call (415) 555-0132 today"
        XCTAssertTrue(found(text).isEmpty)
        XCTAssertEqual(found(text, [.phone]).first?.0, .phone)
        XCTAssertTrue(found("version 2.0.1", [.phone]).isEmpty)
    }

    // MARK: - Masking

    func testMaskKeepsLengthAndHidesSecret() {
        let secret = "sk_" + "live_" + fake16
        let text = "mail jane@example.com key \(secret)."
        let hits = PrivateInfo.scan(text, kinds: defaultKinds)
        XCTAssertEqual(hits.map(\.0), [.email, .key])
        let masked = PrivateInfo.mask(text, hits.map(\.1))
        XCTAssertEqual(masked.count, text.count)
        XCTAssertFalse(masked.contains("jane@example.com"))
        XCTAssertFalse(masked.contains(secret))
        XCTAssertTrue(masked.hasPrefix("mail •"))
        XCTAssertTrue(masked.hasSuffix("•."))
    }
}
