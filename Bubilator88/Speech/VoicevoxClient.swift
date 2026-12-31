import Foundation

/// The HTTP API of a VOICEVOX engine running on this Mac.
nonisolated struct VoicevoxClient: Sendable {
  struct Speaker: Decodable, Equatable, Identifiable, Sendable {
    struct Style: Decodable, Equatable, Identifiable, Sendable {
      let id: Int
      let name: String
    }

    let name: String
    let styles: [Style]
    var id: String { name }
  }

  /// The port the VOICEVOX app gives its engine.
  var baseURL = URL(string: "http://127.0.0.1:50021")!
  var session = URLSession.shared

  /// The voices that speak. The engine lists the singing ones elsewhere.
  func speakers() async throws -> [Speaker] {
    var request = URLRequest(url: baseURL.appending(path: "speakers"))
    request.timeoutInterval = 3
    return try JSONDecoder().decode([Speaker].self, from: await send(request)).filter { !$0.styles.isEmpty }
  }

  /// A WAV file of `text` in the voice `style`.
  func synthesize(_ text: String, style: Int) async throws -> Data {
    let query = try await send(post("audio_query", [
      URLQueryItem(name: "text", value: text), URLQueryItem(name: "speaker", value: "\(style)")
    ]))
    var synthesis = post("synthesis", [URLQueryItem(name: "speaker", value: "\(style)")])
    synthesis.httpBody = query
    synthesis.setValue("application/json", forHTTPHeaderField: "Content-Type")
    return try await send(synthesis)
  }

  private func post(_ path: String, _ query: [URLQueryItem]) -> URLRequest {
    var url = URLComponents(url: baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
    url.queryItems = query
    // Left as it is by `URLComponents`, and a space to the engine.
    url.percentEncodedQuery = url.percentEncodedQuery?.replacing("+", with: "%2B")
    var request = URLRequest(url: url.url!)
    request.httpMethod = "POST"
    request.timeoutInterval = 30
    return request
  }

  private func send(_ request: URLRequest) async throws -> Data {
    let (data, response) = try await session.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    return data
  }
}
