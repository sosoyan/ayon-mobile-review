import Foundation

/// Turns what the user typed in the login form into base URLs to try.
nonisolated enum ServerAddress {
    /// Returns HTTPS first, then HTTP, unless the host was typed with a scheme.
    static func candidates(host: String, port: String) -> [URL] {
        var text = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = port.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }

        var schemes = ["https", "http"]
        if let range = text.range(of: "://") {
            let scheme = text[..<range.lowerBound].lowercased()
            guard schemes.contains(scheme) else { return [] }
            schemes = [scheme]
            text = String(text[range.upperBound...])
        }

        guard let typed = URLComponents(string: "https://" + text),
              let name = typed.host, !name.isEmpty,
              typed.user == nil
        else { return [] }

        var portNumber = typed.port
        if !port.isEmpty {
            guard let number = Int(port), (1...65535).contains(number) else { return [] }
            portNumber = number
        }

        return schemes.compactMap { scheme in
            var components = URLComponents()
            components.scheme = scheme
            components.host = name
            components.port = portNumber
            return components.url
        }
    }

    /// The HTTPS address when the server forwards to it. Otherwise the password would first be sent without encryption,
    /// and the login would fail, because a forwarded request loses its content.
    static func encrypted(_ server: URL, answeredBy answer: URL?) -> URL {
        guard server.scheme == "http", let answer, answer.scheme == "https", answer.host() == server.host(),
              var components = URLComponents(url: server, resolvingAgainstBaseURL: false)
        else { return server }
        components.scheme = "https"
        components.port = answer.port
        return components.url ?? server
    }
}
