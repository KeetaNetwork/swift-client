import Foundation

public struct TokenInfo: Codable, Hashable, Identifiable {
    public let address: String
    public let name: String
    public let description: String?
    public let supply: Double
    public let decimalPlaces: Int
    public let icon: Icon?
    
    public init(address: String, name: String, description: String?, supply: Double, decimalPlaces: Int, icon: Icon? = nil) {
        self.address = address
        self.name = name
        self.description = description
        self.supply = supply
        self.decimalPlaces = decimalPlaces
        self.icon = icon
    }
    
    public var id: String { address }
}

public enum Icon: Codable, Hashable {
    case remote(URL)
    case data(URL)
    case raw(Data)
    
    public static func create(from uri: String?) -> Icon? {
        guard let uri else { return nil }
        
        if let url = URL(string: uri) {
            switch url.scheme {
            case "https", "http": return .remote(url)
            case "data": return .data(url)
            default: break
            }
        }
        
        if let data = Data(base64Encoded: uri) {
            return .raw(data)
        }
        
        return nil
    }
}
