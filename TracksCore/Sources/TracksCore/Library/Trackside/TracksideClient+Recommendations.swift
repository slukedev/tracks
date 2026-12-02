import Foundation

extension TracksideClient {
    /// The most services one ask names.
    static let recommendationServiceLimit = 50

    /// The services' own rows of picks. The server waits up to five seconds for them; a
    /// service that didn't answer by then is listed as timed out.
    /// - Parameters:
    ///   - services: the ids to ask; every signed-in service that has picks when empty.
    ///   - limit: picks per row, 1 to 50.
    public func catalogRecommendations(services: [String] = [], limit: Int = 20) async throws -> TracksideCatalogRecommendations {
        var query = ["limit": String(min(50, max(1, limit)))]
        if !services.isEmpty {
            query["services"] = services.prefix(Self.recommendationServiceLimit).joined(separator: ",")
        }
        return try await get("catalog/recommendations", query)
    }
}
