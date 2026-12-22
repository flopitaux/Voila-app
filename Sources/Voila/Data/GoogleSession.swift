import Foundation

/// The one URL session for everything sent to Google with the user's token.
///
/// `URLSession.shared` keeps a cache on disk (~/Library/Caches/<bundle id>/Cache.db) that holds
/// each request with its headers, the `Authorization: Bearer …` one included, and each response.
/// This session keeps nothing: no cache, no cookies, no credentials, in memory or on disk.
enum GoogleSession {
    static let shared: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()

    /// Called first thing at launch, before anything has opened the shared cache: deletes its
    /// files, where an earlier version left tokens and calendar data. Profile pictures (loaded
    /// by SwiftUI's `AsyncImage`, public addresses fetched without a token) are still cached
    /// there by the system between two launches.
    static func keepNothingOnDisk() {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let folder = caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.lopitaux.Voila")
        for name in ["Cache.db", "Cache.db-shm", "Cache.db-wal", "fsCachedData"] {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Called when signing out: empties the shared cache (the pictures of the account's
    /// colleagues) through the system, which has its files open; the files go at next launch.
    static func forgetCachedResponses() {
        URLCache.shared.removeAllCachedResponses()
    }
}
