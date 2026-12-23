import Foundation

enum PropertyList {
    static func dictionary(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// The readable XML property list inside a signed blob, such as a provisioning profile.
    static func embedded(in blob: Data) -> [String: Any]? {
        guard let start = blob.range(of: Data("<?xml".utf8)),
              let end = blob.range(of: Data("</plist>".utf8), in: start.lowerBound..<blob.endIndex)
        else { return nil }
        return dictionary(blob.subdata(in: start.lowerBound..<end.upperBound))
    }
}
