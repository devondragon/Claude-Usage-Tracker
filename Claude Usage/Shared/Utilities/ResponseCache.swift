//
//  ResponseCache.swift
//  Claude Usage
//

import Foundation

/// The app polls the same endpoints all day and never reads a response twice, but
/// `URLSession.shared` stores every response in the on-disk `URLCache` by default. With
/// large Console cost responses that wrote several GB a day, and the cache keeps the
/// request headers, session cookies included, in cleartext in `Cache.db`.
enum ResponseCache {
    /// Empties `existing` and replaces the shared cache with one that stores nothing.
    /// Call it at launch before the first request, because `URLSession.shared` can keep
    /// using the cache it started with. Cookies are separate (`HTTPCookieStorage`) and
    /// stay: the Cloudflare clearance cookies are read from there.
    ///
    /// The purge comes first. Replacing the cache alone leaves what earlier versions
    /// wrote on disk.
    static func disable(purging existing: URLCache = .shared) {
        existing.removeAllCachedResponses()
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
    }
}
