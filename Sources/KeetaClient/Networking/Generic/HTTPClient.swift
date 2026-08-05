import Foundation

public protocol HTTPClient {
    func sendRequest<T: Decodable>(to endpoint: Endpoint, decoder: Decoder) async throws -> T
}

extension HTTPClient {
    
    public func sendRequest<R: Decodable, E: Decodable>(
        to endpoint: Endpoint,
        error errorType: E.Type,
        decoder: Decoder
    ) async throws -> R {
        do {
            return try await sendRequest(to: endpoint, decoder: decoder)
        } catch RequestError<Error>.invalidResponse(let statusCode, let response) {
            // Surface non-JSON bodies (typically gateway error pages like "upstream request timeout")
            // as invalidResponse so the raw body is visible without a wrapping DecodingError.
            guard let response, response.looksLikeJSON, let data = response.data(using: .utf8) else {
                throw RequestError<E>.invalidResponse(statusCode: statusCode, response)
            }
            
            let error: E
            do {
                error = try JSONDecoder().decode(E.self, from: data)
            } catch {
                throw RequestError<E>.unknownError(statusCode: statusCode, response: response, error: error)
            }
            throw RequestError<E>.error(statusCode: statusCode, error: error, body: data)
        } catch {
            throw error
        }
    }
    
    public func sendRequest<T: Decodable>(to endpoint: Endpoint, decoder: Decoder) async throws -> T {
        let data = try await sendRequest(to: endpoint)
        
        do {
            return try decoder.decode(T.self, from: data)
        } catch let error {
            #if DEBUG
            print("RESPONSE: \(String(describing: String(data: data, encoding: .utf8)))")
            #endif
            throw RequestError<Error>.decodingError(error: error, data: data)
        }
    }
    
    public func sendRequest(to endpoint: Endpoint) async throws -> Data {
        var components = URLComponents(url: try endpoint.url, resolvingAgainstBaseURL: false)!
        
        if !endpoint.query.isEmpty {
            // `URLQueryItem` leaves `+` and `/` unencoded in query values because they're
            // valid query chars per RFC 3986, but the server decodes query strings as
            // application/x-www-form-urlencoded, where `+` becomes a space — which corrupts
            // base64-encoded signatures. Encode strictly against the RFC 3986 unreserved set.
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
            let queryString = endpoint.query
                .map { key, value in
                    let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
                    let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
                    return "\(k)=\(v)"
                }
                .joined(separator: "&")
            components.percentEncodedQuery = queryString
        }
        
        guard let url = components.url else {
            throw RequestError<Error>.invalidURL
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = endpoint.method
        request.allHTTPHeaderFields = endpoint.header
        if let timeout = endpoint.timeoutInterval {
            request.timeoutInterval = timeout
        }

        if let body = endpoint.body {
            guard JSONSerialization.isValidJSONObject(body) else {
                throw RequestError<Error>.invalidJSON
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        }
        
        return try await sendRequest(request)
    }
    
    public func sendRequest(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
            
        guard let response = response as? HTTPURLResponse else {
            #if DEBUG
            print("REQUEST: \(request)")
            #endif
            throw RequestError<Error>.noResponse
        }
        
        switch response.statusCode {
        case 200...299:
            return data
        default:
            // Only log genuinely unexpected failures (5xx / non-HTTP).
            // 4xx responses are structured server outcomes the caller interprets
            #if DEBUG
            if !(400...499).contains(response.statusCode) {
                print("REQUEST: \(request)")
                print("RESPONSE \(response.statusCode): \(String(describing: String(data: data, encoding: .utf8)))")
            }
            #endif
            
            throw RequestError<Error>.invalidResponse(statusCode: response.statusCode, String(data: data, encoding: .utf8))
        }
    }
}

private extension String {
    var looksLikeJSON: Bool {
        let first = trimmingCharacters(in: .whitespacesAndNewlines).first
        return first == "{" || first == "["
    }
}
