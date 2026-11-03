import Foundation

/// Wire format and HTTP plumbing for the in-app feedback form. Submissions go
/// to the feedback relay (`services/feedback-worker`, a Cloudflare Worker),
/// which files each one as an issue in the public GitHub repo and returns its
/// link. The app holds no GitHub credentials and the user needs no GitHub
/// account.
enum FeedbackIssue {

    static let endpoint = URL(string: "https://feedback.seal-shot.com/v1/issues")!

    /// Mirrors the relay's limits (`LIMITS` in issue.js). Counted in Unicode
    /// scalars, as the relay counts code points, so a title the form accepts
    /// is never rejected server-side.
    static let titleLimit = 120
    static let descriptionLimit = 10_000

    struct Payload: Codable, Equatable {
        var title: String
        var description: String
        var version: String
        var edition: String
        var os: String
        var arch: String
    }

    /// Relay's 201 body: `{ok, number, url}`.
    private struct Created: Decodable {
        var url: String?
    }

    /// The new issue's page, if the relay returned a usable one. Only
    /// https://github.com/ links are accepted, so the app never opens
    /// anything else.
    static func issueURL(fromCreatedBody body: Data) -> URL? {
        guard let raw = (try? JSONDecoder().decode(Created.self, from: body))?.url,
              let url = URL(string: raw),
              url.scheme == "https", url.host == "github.com" else { return nil }
        return url
    }

    enum SubmitError: Error, Equatable {
        case offline
        case rateLimited
        case rejected(String)   // relay's own message, e.g. a length error
        case unavailable        // relay or GitHub down, or unreachable

        var message: String {
            switch self {
            case .offline:
                return "Sealshot couldn't reach the feedback server. Check your internet connection and try again."
            case .rateLimited:
                return "Too many submissions in a short time. Please wait a minute and try again."
            case .rejected(let reason):
                return reason
            case .unavailable:
                return "Feedback can't be sent right now. Please try again later or send it by email."
            }
        }
    }

    // MARK: Pure helpers

    static func trimmedTitle(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func canSubmit(title: String, description: String) -> Bool {
        let t = trimmedTitle(title)
        return !t.isEmpty
            && t.unicodeScalars.count <= titleLimit
            && description.trimmingCharacters(in: .whitespacesAndNewlines)
                .unicodeScalars.count <= descriptionLimit
    }

    static func payload(title: String,
                        description: String,
                        version: String = AppInfo.versionString,
                        edition: String = AppInfo.edition.label,
                        osVersion: String = ProcessInfo.processInfo.operatingSystemVersionString,
                        arch: String = FeedbackBody.currentArchitecture()) -> Payload {
        Payload(title: trimmedTitle(title),
                description: description.trimmingCharacters(in: .whitespacesAndNewlines),
                version: version, edition: edition, os: osVersion, arch: arch)
    }

    static func request(for payload: Payload, endpoint: URL = endpoint) throws -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(payload)
        return request
    }

    /// Maps the relay's HTTP response to an outcome. Success carries the new
    /// issue's link (nil if the relay didn't return one; still a success).
    static func outcome(status: Int, body: Data) -> Result<URL?, SubmitError> {
        switch status {
        case 200..<300:
            return .success(issueURL(fromCreatedBody: body))
        case 429:
            return .failure(.rateLimited)
        case 400, 413:
            let reason = (try? JSONDecoder().decode([String: String].self, from: body))?["error"]
            return .failure(.rejected(reason ?? "The feedback server didn't accept this submission."))
        default:
            return .failure(.unavailable)
        }
    }

    static func outcome(for error: Error) -> SubmitError {
        guard let urlError = error as? URLError else { return .unavailable }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
             .internationalRoamingOff, .timedOut:
            return .offline
        default:
            // Includes the MAS sandbox refusing outbound connections.
            return .unavailable
        }
    }

    // MARK: Network

    static func submit(_ payload: Payload,
                       session: URLSession = .shared) async -> Result<URL?, SubmitError> {
        do {
            let (data, response) = try await session.data(for: request(for: payload))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return outcome(status: status, body: data)
        } catch {
            return .failure(outcome(for: error))
        }
    }
}
