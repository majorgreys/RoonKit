import Foundation

public actor ImageService {
    private let httpEndpoint: URL  // e.g. http://192.0.2.10:9100

    public init(httpEndpoint: URL) {
        self.httpEndpoint = httpEndpoint
    }

    public func get(_ key: ImageKey, scale: ImageScale = .medium) async throws -> Data {
        let dim: Int
        switch scale {
        case .small: dim = 120
        case .medium: dim = 240
        case .large: dim = 480
        }
        let scaleParam = (scale == .small) ? "fit" : "fill"

        // Roon's HTTP image endpoint is /api/image/<image_key>?scale=...&width=...&height=...
        // — the image_key goes in the PATH, not as a query parameter.
        let path = "api/image/\(key.rawValue)"
        guard var comps = URLComponents(url: httpEndpoint.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        comps.queryItems = [
            URLQueryItem(name: "scale", value: scaleParam),
            URLQueryItem(name: "width", value: String(dim)),
            URLQueryItem(name: "height", value: String(dim)),
        ]
        guard let url = comps.url else {
            throw URLError(.badURL)
        }
        let (data, _) = try await URLSession.shared.data(from: url)
        return data
    }
}
