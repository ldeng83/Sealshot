import XCTest
@testable import Sealshot

final class FeedbackIssueTests: XCTestCase {

    // MARK: Submit gating

    func test_canSubmit_requiresNonBlankTitle() {
        XCTAssertFalse(FeedbackIssue.canSubmit(title: "", description: "x"))
        XCTAssertFalse(FeedbackIssue.canSubmit(title: "  \n ", description: "x"))
        XCTAssertTrue(FeedbackIssue.canSubmit(title: "Crash", description: ""))
    }

    func test_canSubmit_matchesRelayLimits_inUnicodeScalars() {
        XCTAssertTrue(FeedbackIssue.canSubmit(title: String(repeating: "a", count: 120), description: ""))
        XCTAssertFalse(FeedbackIssue.canSubmit(title: String(repeating: "a", count: 121), description: ""))
        // A flag is one Character but two scalars; the relay counts scalars.
        XCTAssertFalse(FeedbackIssue.canSubmit(title: String(repeating: "🇺🇸", count: 61), description: ""))
        XCTAssertFalse(FeedbackIssue.canSubmit(title: "t",
                                               description: String(repeating: "a", count: 10_001)))
    }

    // MARK: Request

    func test_request_postsJSONPayload() throws {
        let payload = FeedbackIssue.payload(title: "  Crash on save ", description: " Steps \n",
                                            version: "0.8.3 (26)", edition: "Direct",
                                            osVersion: "Version 26.1", arch: "arm64")
        let request = try FeedbackIssue.request(for: payload)
        XCTAssertEqual(request.url, FeedbackIssue.endpoint)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")

        let sent = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
        XCTAssertEqual(sent, [
            "title": "Crash on save", "description": "Steps",
            "version": "0.8.3 (26)", "edition": "Direct", "os": "Version 26.1", "arch": "arm64",
        ])
    }

    func test_endpoint_isHTTPS() {
        XCTAssertEqual(FeedbackIssue.endpoint.scheme, "https")
    }

    // MARK: Response mapping

    func test_outcome_success_carriesIssueLink() throws {
        let body = Data(#"{"ok":true,"number":7,"url":"https://github.com/ldeng83/Sealshot/issues/7"}"#.utf8)
        XCTAssertEqual(try FeedbackIssue.outcome(status: 201, body: body).get(),
                       URL(string: "https://github.com/ldeng83/Sealshot/issues/7"))
    }

    func test_outcome_success_withoutLinkIsStillSuccess() throws {
        XCTAssertNil(try FeedbackIssue.outcome(status: 201, body: Data(#"{"ok":true}"#.utf8)).get())
        XCTAssertNil(try FeedbackIssue.outcome(status: 201, body: Data()).get())
    }

    func test_issueURL_acceptsOnlyGitHubHTTPS() {
        func link(_ s: String) -> URL? {
            FeedbackIssue.issueURL(fromCreatedBody: Data(#"{"url":"\#(s)"}"#.utf8))
        }
        XCTAssertNotNil(link("https://github.com/ldeng83/Sealshot/issues/1"))
        XCTAssertNil(link("http://github.com/ldeng83/Sealshot/issues/1"))
        XCTAssertNil(link("https://github.com.evil.example/x"))
        XCTAssertNil(link("https://evil.example/github.com"))
        XCTAssertNil(link("file:///etc/passwd"))
    }

    func test_outcome_rateLimited() {
        XCTAssertEqual(failure(429), .rateLimited)
    }

    func test_outcome_rejected_carriesRelayMessage() {
        let body = Data(#"{"error":"The title is longer than 120 characters."}"#.utf8)
        XCTAssertEqual(failure(400, body), .rejected("The title is longer than 120 characters."))
        if case .rejected = failure(413) {} else { XCTFail("413 without a body is still a rejection") }
    }

    func test_outcome_serverErrorsAreUnavailable() {
        XCTAssertEqual(failure(502), .unavailable)
        XCTAssertEqual(failure(0), .unavailable)
    }

    func test_outcome_forNetworkErrors() {
        XCTAssertEqual(FeedbackIssue.outcome(for: URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(FeedbackIssue.outcome(for: URLError(.timedOut)), .offline)
        XCTAssertEqual(FeedbackIssue.outcome(for: URLError(.cannotFindHost)), .unavailable)
        XCTAssertEqual(FeedbackIssue.outcome(for: CocoaError(.fileNoSuchFile)), .unavailable)
    }

    private func failure(_ status: Int, _ body: Data = Data()) -> FeedbackIssue.SubmitError? {
        if case .failure(let error) = FeedbackIssue.outcome(status: status, body: body) { return error }
        return nil
    }
}
