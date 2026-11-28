import Foundation

// MARK: - Shared update request failures

enum UpdateCheckFailure: LocalizedError, Equatable {

    case offline
    case timedOut
    case connectionLost
    case rateLimited(retryAt: Date)
    case releaseUnavailable(String)
    case httpStatus(Int)
    case invalidResponse(String)
    case other(String)

    // Short status displayed in Version Manager.
    var statusText: String {

        switch self {

        case .offline:
            return NSLocalizedString(
                "Offline",
                comment: ""
            )

        case .timedOut:
            return NSLocalizedString(
                "Connection timed out",
                comment: ""
            )

        case .connectionLost:
            return NSLocalizedString(
                "Connection lost",
                comment: ""
            )

        case .rateLimited:
            return NSLocalizedString(
                "API rate limit reached",
                comment: ""
            )

        case .releaseUnavailable:
            return NSLocalizedString(
                "Release unavailable",
                comment: ""
            )

        case .httpStatus(let code):

            if (500...599).contains(code) {

                return NSLocalizedString(
                    "Server unavailable",
                    comment: ""
                )
            }

            return "HTTP \(code)"

        case .invalidResponse:
            return NSLocalizedString(
                "Invalid server response",
                comment: ""
            )

        case .other:
            return NSLocalizedString(
                "Unable to check",
                comment: ""
            )
        }
    }

    // Detailed diagnostic information for tooltips and logs.
    var errorDescription: String? {

        switch self {

        case .offline:
            return "No internet connection is available."

        case .timedOut:
            return "The update server did not respond in time."

        case .connectionLost:
            return "The network connection was interrupted."

        case .rateLimited(let retryAt):

            let formatted = DateFormatter.localizedString(
                from: retryAt,
                dateStyle: .medium,
                timeStyle: .medium
            )

            return "GitHub's API rate limit has been reached. " +
                "Retry after \(formatted)."

        case .releaseUnavailable(let detail):
            return detail

        case .httpStatus(let code):
            return "The update server returned HTTP \(code)."

        case .invalidResponse(let detail):
            return detail

        case .other(let detail):
            return detail
        }
    }

    // Convert existing errors into shared update failures.
    static func classify(_ error: Error) -> UpdateCheckFailure {

        if let failure = error as? UpdateCheckFailure {
            return failure
        }

        if let networkError = error as? URLError {

            switch networkError.code {

            case .notConnectedToInternet:
                return .offline

            case .timedOut:
                return .timedOut

            case .networkConnectionLost:
                return .connectionLost

            default:
                return .other(
                    networkError.localizedDescription
                )
            }
        }

        if error is DecodingError {

            return .invalidResponse(
                error.localizedDescription
            )
        }

        let underlying = error as NSError

        if underlying.domain == "MacBox.UpdateCheck",
           (3...5).contains(underlying.code) {

            return .invalidResponse(
                underlying.localizedDescription
            )
        }

        return .other(error.localizedDescription)
    }
}

// MARK: - Shared GitHub rate-limit state

actor GitHubUpdateRateLimit {

    static let shared = GitHubUpdateRateLimit(
        persistenceKey: "MacBox.GitHubUpdateRetryAt"
    )

    private let persistenceKey: String?

    private var retryAt: Date?

    init(persistenceKey: String? = nil) {

        self.persistenceKey = persistenceKey

        if let key = persistenceKey {

            self.retryAt = UserDefaults.standard
                .object(forKey: key) as? Date

        } else {

            self.retryAt = nil
        }
    }

    // Never shorten an already recorded restriction.
    func record(until deadline: Date) {

        guard deadline.timeIntervalSince1970.isFinite else {
            return
        }

        if let existing = retryAt {

            retryAt = max(existing, deadline)

        } else {

            retryAt = deadline
        }

        if let key = persistenceKey {

            UserDefaults.standard.set(
                retryAt,
                forKey: key
            )
        }
    }

    // Return the active restriction, if any.
    // Automatically expire restrictions when appropriate.
    func retryDeadline(
        now: Date = Date()
    ) -> Date? {

        guard let deadline = retryAt else {
            return nil
        }

        guard deadline > now else {

            retryAt = nil

            if let key = persistenceKey {

                UserDefaults.standard.removeObject(
                    forKey: key
                )
            }

            return nil
        }

        return deadline
    }
}

// MARK: - Conditional update metadata cache

actor UpdateMetadataCache {

    static let shared = UpdateMetadataCache()

    struct Key: Hashable {

        let url: URL
        let headers: [String]

        init?(request: URLRequest) {

            guard let url = request.url,
                  url.scheme == "https",
                  let host = url.host?.lowercased(),
                  ["api.github.com", "ci.86box.net"].contains(host),
                  (request.httpMethod ?? "GET") == "GET",
                  request.value(
                    forHTTPHeaderField: "Authorization"
                  ) == nil,
                  request.value(
                    forHTTPHeaderField: "Cookie"
                  ) == nil,
                  request.value(
                    forHTTPHeaderField: "If-None-Match"
                  ) == nil,
                  request.value(
                    forHTTPHeaderField: "If-Modified-Since"
                  ) == nil else {

                return nil
            }

            self.url = url

            // Different request representations must
            // not share the same cached response.
            self.headers = (request.allHTTPHeaderFields ?? [:])
                .map { "\($0.key.lowercased()):\($0.value)" }
                .sorted()
        }
    }

    struct Entry {

        let etag: String
        let data: Data
    }

    private var entries: [Key: Entry] = [:]

    // Oldest entries appear first.
    private var accessOrder: [Key] = []

    private let maximumEntries = 16
    private let maximumEntrySize = 2 * 1024 * 1024

    func entry(for key: Key) -> Entry? {

        guard let entry = entries[key] else {
            return nil
        }

        accessOrder.removeAll { $0 == key }
        accessOrder.append(key)

        return entry
    }

    func store(
        _ entry: Entry,
        for key: Key
    ) {

        guard !entry.data.isEmpty,
              entry.data.count <= maximumEntrySize,
              !entry.etag.isEmpty,
              entry.etag.utf8.count <= 1024,
              !entry.etag.contains("\r"),
              !entry.etag.contains("\n") else {

            remove(key)
            return
        }

        remove(key)

        entries[key] = entry
        accessOrder.append(key)

        while entries.count > maximumEntries {

            guard let oldest = accessOrder.first else {
                break
            }

            remove(oldest)
        }
    }

    func remove(_ key: Key) {

        entries.removeValue(forKey: key)
        accessOrder.removeAll { $0 == key }
    }
}

// MARK: - Shared update metadata requests

enum UpdateCheckHTTP {

    // Use our explicit metadata cache rather than
    // relying on URLSession's automatic HTTP caching.
    static let metadataSession: URLSession = {

        let configuration =
            URLSessionConfiguration.ephemeral

        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false

        configuration.requestCachePolicy =
            .reloadIgnoringLocalCacheData

        return URLSession(
            configuration: configuration
        )
    }()

    // Interpret GitHub's primary and secondary rate limits.
    // This function performs no network requests.
    static func githubRateLimit(
        for response: HTTPURLResponse,
        data: Data,
        now: Date = Date()
    ) -> (
        retryAt: Date,
        rejected: Bool
    )? {

        // Never apply GitHub restrictions to Jenkins
        // or any other update server.
        guard response.url?.scheme == "https",
              response.url?.host?.lowercased()
                == "api.github.com" else {

            return nil
        }

        let remaining = response.value(
            forHTTPHeaderField: "X-RateLimit-Remaining"
        ).flatMap {
            Int($0.trimmingCharacters(
                in: .whitespacesAndNewlines
            ))
        }

        let primaryExhausted = remaining == 0

        let resetSeconds = response.value(
            forHTTPHeaderField: "X-RateLimit-Reset"
        ).flatMap {
            TimeInterval($0.trimmingCharacters(
                in: .whitespacesAndNewlines
            ))
        }

        let retrySeconds = response.value(
            forHTTPHeaderField: "Retry-After"
        ).flatMap {
            TimeInterval($0.trimmingCharacters(
                in: .whitespacesAndNewlines
            ))
        }

        let validRetryAfter = retrySeconds.map {
            $0.isFinite && $0 >= 0
        } ?? false

        // GitHub can return HTTP 403 for reasons other
        // than rate limiting. Inspect its error message.
        var message = ""

        if response.statusCode == 403 ||
            response.statusCode == 429 {

            if let object = (
                try? JSONSerialization.jsonObject(
                    with: data
                )
            ) as? [String: Any] {

                message = (
                    object["message"] as? String ?? ""
                ).lowercased()
            }
        }

        let rateLimitMessage =
            message.contains("rate limit exceeded") ||
            message.contains("secondary rate limit") ||
            message.contains("api rate limit")

        let rejected =
            response.statusCode == 429 ||
            (
                response.statusCode == 403 &&
                (
                    primaryExhausted ||
                    rateLimitMessage ||
                    validRetryAfter
                )
            )

        // A successful request may have consumed the
        // final available API request.
        guard rejected || primaryExhausted else {
            return nil
        }

        var deadlines: [Date] = []

        // Primary limit reset time is expressed as
        // seconds since the Unix epoch.
        if primaryExhausted,
           let seconds = resetSeconds,
           seconds.isFinite,
           seconds > now.timeIntervalSince1970 {

            deadlines.append(
                Date(timeIntervalSince1970: seconds)
            )
        }

        // Retry-After is expressed in seconds.
        if let seconds = retrySeconds,
           validRetryAfter {

            deadlines.append(
                now.addingTimeInterval(
                    max(1, seconds)
                )
            )
        }

        // Respect the later restriction when both
        // timing headers are available.
        let deadline = deadlines.max()
            ?? now.addingTimeInterval(60)

        return (
            retryAt: deadline,
            rejected: rejected
        )
    }

    static func data(
        for request: URLRequest,
        session: URLSession = UpdateCheckHTTP.metadataSession,
        rateLimit: GitHubUpdateRateLimit = .shared,
        cache: UpdateMetadataCache = .shared
    ) async throws -> Data {

        guard let url = request.url,
              url.scheme == "https" else {

            throw UpdateCheckFailure.other(
                "Invalid update endpoint."
            )
        }

        // Suppress GitHub metadata requests while an
        // active rate-limit restriction is recorded.
        if url.host?.lowercased() == "api.github.com",

           let deadline = await rateLimit.retryDeadline() {

            let failure =
                UpdateCheckFailure.rateLimited(
                    retryAt: deadline
                )

            NSLog(
                "MacBox: GitHub request suppressed. %@",
                failure.localizedDescription
            )

            throw failure
        }

        let cacheKey = UpdateMetadataCache.Key(
            request: request
        )

        let cachedEntry: UpdateMetadataCache.Entry?

        if let key = cacheKey {

            cachedEntry = await cache.entry(for: key)

        } else {

            cachedEntry = nil
        }

        var outgoingRequest = request

        outgoingRequest.cachePolicy =
            .reloadIgnoringLocalCacheData

        if let cached = cachedEntry {

            outgoingRequest.setValue(
                cached.etag,
                forHTTPHeaderField: "If-None-Match"
            )

            NSLog(
                "MacBox: Conditional metadata request: %@",
                url.absoluteString
            )
        }

        let data: Data
        let response: URLResponse

        do {

            (data, response) =
                try await session.data(
                    for: outgoingRequest
                )

        } catch {

            throw UpdateCheckFailure.classify(error)
        }

        guard let http = response as? HTTPURLResponse else {

            throw UpdateCheckFailure.invalidResponse(
                "The update server did not return an HTTP response."
            )
        }

        // Track GitHub's API allowance across every
        // component using the shared metadata layer.
        if url.host?.lowercased() == "api.github.com",

           let observation = githubRateLimit(
                for: http,
                data: data
           ) {

            await rateLimit.record(
                until: observation.retryAt
            )

            if observation.rejected {

                let deadline =
                    await rateLimit.retryDeadline()
                    ?? observation.retryAt

                let failure =
                    UpdateCheckFailure.rateLimited(
                        retryAt: deadline
                    )

                NSLog(
                    "MacBox: %@",
                    failure.localizedDescription
                )

                throw failure
            }

            NSLog(
                "MacBox: GitHub API allowance exhausted. Reset: %@",
                observation.retryAt.description
            )
        }

        // Do not associate a redirected response with
        // the original endpoint's cached representation.
        let matchingEndpoint = http.url == url

        let cacheControl = http.value(
            forHTTPHeaderField: "Cache-Control"
        ) ?? ""

        let noStore = cacheControl
            .split(separator: ",")
            .contains {
                $0.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ).lowercased() == "no-store"
            }

        let vary = http.value(
            forHTTPHeaderField: "Vary"
        ) ?? ""

        let varyAll = vary
            .split(separator: ",")
            .contains {
                $0.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ) == "*"
            }

        switch http.statusCode {

        case 200:

            guard !data.isEmpty else {

                if let key = cacheKey {
                    await cache.remove(key)
                }

                throw UpdateCheckFailure.invalidResponse(
                    "The update server returned an empty response."
                )
            }

            // Metadata must contain valid JSON before
            // it can be retained in the shared cache.
            do {

                _ = try JSONSerialization.jsonObject(
                    with: data
                )

            } catch {

                if let key = cacheKey {
                    await cache.remove(key)
                }

                throw UpdateCheckFailure.invalidResponse(
                    error.localizedDescription
                )
            }

            if let key = cacheKey {

                if matchingEndpoint,
                   !noStore,
                   !varyAll,
                   let etag = http.value(
                    forHTTPHeaderField: "ETag"
                   ),
                   !etag.isEmpty {

                    await cache.store(
                        UpdateMetadataCache.Entry(
                            etag: etag,
                            data: data
                        ),
                        for: key
                    )

                    NSLog(
                        "MacBox: Metadata cached: %@",
                        url.absoluteString
                    )

                } else {

                    // A new response without a usable
                    // validator supersedes the old entry.
                    await cache.remove(key)
                }
            }

            return data

        case 304:

            guard matchingEndpoint,
                  let key = cacheKey,
                  let cached = cachedEntry else {

                if let key = cacheKey {
                    await cache.remove(key)
                }

                throw UpdateCheckFailure.invalidResponse(
                    "HTTP 304 received without matching cached metadata."
                )
            }

            // A 304 should confirm the validator that
            // was supplied with the conditional request.
            if let returnedETag = http.value(
                forHTTPHeaderField: "ETag"
            ) {

                func weakTag(_ tag: String) -> String {

                    tag.hasPrefix("W/")
                        ? String(tag.dropFirst(2))
                        : tag
                }

                guard weakTag(returnedETag) ==
                        weakTag(cached.etag) else {

                    await cache.remove(key)

                    throw UpdateCheckFailure.invalidResponse(
                        "The server returned a mismatched metadata ETag."
                    )
                }
            }

            if noStore || varyAll {

                await cache.remove(key)
            }

            NSLog(
                "MacBox: Metadata unchanged (HTTP 304): %@",
                url.absoluteString
            )

            return cached.data

        case 404:

            if let key = cacheKey {
                await cache.remove(key)
            }

            throw UpdateCheckFailure.releaseUnavailable(
                "The requested update metadata was not found (HTTP 404)."
            )

        default:

            throw UpdateCheckFailure.httpStatus(
                http.statusCode
            )
        }
    }
}

struct AssetsRelease: Equatable {

    enum Channel: Equatable {
        case experimental
        case stable(version: String)
    }

    let sha: String
    let date: Date
    let message: String
    let reference: String

    private struct CommitResponse: Decodable {

        struct Commit: Decodable {

            struct Committer: Decodable {
                let date: Date
            }

            let committer: Committer
            let message: String
        }

        let sha: String
        let commit: Commit
    }

    private static func failure(
        _ message: String
    ) -> NSError {

        NSError(
            domain: "MacBox.AssetsUpdater",
            code: 1,
            userInfo: [
                NSLocalizedDescriptionKey: message
            ]
        )
    }

    static func validSHA(_ sha: String) -> Bool {

        sha.utf8.count == 40 &&
        sha.utf8.allSatisfy {

            ($0 >= 48 && $0 <= 57) ||
            ($0 >= 97 && $0 <= 102)
        }
    }

    static func references(
        for channel: Channel
    ) throws -> [String] {

        switch channel {

        case .experimental:

            return ["main"]

        case .stable(let version):

            let parts = version.split(
                separator: ".",
                omittingEmptySubsequences: false
            )

            guard parts.count == 2 ||
                    parts.count == 3,
                  parts.allSatisfy({

                      !$0.isEmpty &&
                      $0.utf8.allSatisfy {
                          $0 >= 48 && $0 <= 57
                      } &&
                      UInt64($0) != nil

                  }) else {

                throw failure(
                    "Invalid stable 86Box version."
                )
            }

            var candidates = ["v" + version]

            // Accommodate versions reported as 6.0.0
            // when the corresponding tag is v6.0.
            if parts.count == 3 &&
                parts[2] == "0" {

                candidates.append(
                    "v" + parts.prefix(2)
                        .joined(separator: ".")
                )
            }

            return candidates
        }
    }

    static func decode(
        _ data: Data,
        reference: String
    ) throws -> AssetsRelease {

        let decoder = JSONDecoder()

        decoder.dateDecodingStrategy = .iso8601

        let response = try decoder.decode(
            CommitResponse.self,
            from: data
        )

        guard validSHA(response.sha) else {

            throw failure(
                "GitHub returned an invalid assets revision."
            )
        }

        return AssetsRelease(
            sha: response.sha,
            date: response.commit.committer.date,
            message: response.commit.message,
            reference: reference
        )
    }

    func archiveURL() throws -> URL {

        guard Self.validSHA(sha),
              let url = URL(
                string:
                    "https://codeload.github.com/" +
                    "86Box/assets/zip/" + sha
              ) else {

            throw Self.failure(
                "Invalid assets download revision."
            )
        }

        return url
    }

    static func fetch(
        channel: Channel,
        session: URLSession = UpdateCheckHTTP.metadataSession
    ) async throws -> AssetsRelease {

        let candidates = try references(
            for: channel
        )

        for reference in candidates {

            guard let url = URL(
                string:
                    "https://api.github.com/repos/" +
                    "86Box/assets/commits/" + reference
            ) else {

                throw failure(
                    "Invalid assets metadata URL."
                )
            }

            var request = URLRequest(url: url)

            request.timeoutInterval = 30
            request.cachePolicy =
                .reloadIgnoringLocalCacheData

            request.setValue(
                "application/vnd.github+json",
                forHTTPHeaderField: "Accept"
            )

            request.setValue(
                "MacBox",
                forHTTPHeaderField: "User-Agent"
            )

            let data: Data

            do {

                data = try await UpdateCheckHTTP.data(
                    for: request,
                    session: session
                )

            } catch let failure as UpdateCheckFailure {

                // Preserve the existing stable-tag fallback.
                if case .releaseUnavailable = failure,
                   case .stable = channel {

                    continue
                }

                throw failure
            }

            do {

                return try decode(
                    data,
                    reference: reference
                )

            } catch {

                throw UpdateCheckFailure.invalidResponse(
                    error.localizedDescription
                )
            }
        }

        throw UpdateCheckFailure.releaseUnavailable(
            "No matching asset revision exists " +
            "for this stable 86Box version."
        )
    }
}
