public enum MetaDataError: Error {
    case invalidImage
    case invalidImageData
}

public struct MetaData: Codable {
    public let decimalPlaces: Int
    public let logoURI: String?
    
    public init(decimalPlaces: Int, icon: Icon?) throws {
        switch icon {
        case .remote(let url), .data(let url):
            self.init(decimalPlaces: decimalPlaces, logoURI: url.absoluteString)
            
        case .raw(let data):
            guard let image = KeetaImage(data: data) else {
                throw MetaDataError.invalidImageData
            }
            try self.init(decimalPlaces: decimalPlaces, image: image)
            
        case nil:
            self.init(decimalPlaces: decimalPlaces, logoURI: nil)
        }
    }
    
    public init(decimalPlaces: Int, image: KeetaImage?) throws {
        let logoURI: String?
        if let image {
            guard let data = image.jpegData(compressionQuality: 1) else {
                throw MetaDataError.invalidImage
            }
            logoURI = data.base64EncodedString()
        } else {
            logoURI = nil
        }
        
        self.init(decimalPlaces: decimalPlaces, logoURI: logoURI)
    }
    
    public init(decimalPlaces: Int, logoURI: String?) {
        self.decimalPlaces = decimalPlaces
        self.logoURI = logoURI
    }
}

extension MetaData {
    /// Fallback to 0 decimals and no logo if on-chain meta data is empty
    public static func create(fromTokenMetadata metadata: String) throws -> MetaData {
        guard !metadata.isEmpty else {
            return MetaData(decimalPlaces: 0, logoURI: nil)
        }
        return try create(from: metadata)
    }
}
