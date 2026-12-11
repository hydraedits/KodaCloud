import Foundation

/// The website's account index and channel identity, not a credential.
/// A secondary channel needs both the Google account and delegated page id.
public struct YouTubeAccountSelection: Codable, Hashable, Sendable {
    public let authUser: Int
    public let datasyncId: String

    public init?(authUser: Int, datasyncId: String) {
        let parts = datasyncId.components(separatedBy: "||")
        guard (0...99).contains(authUser), parts.count == 2,
              !parts[0].isEmpty, parts.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return nil }
        self.authUser = authUser
        self.datasyncId = datasyncId
    }

    public var pageID: String? {
        let parts = datasyncId.components(separatedBy: "||")
        return parts.count == 2 && !parts[1].isEmpty ? parts[0] : nil
    }
}

/// A channel offered by YouTube's own account switcher. Never contains sign-in tokens.
public struct YouTubeAccountChoice: Identifiable, Hashable, Sendable {
    public var selection: YouTubeAccountSelection
    public var name: String
    public var handle: String?
    public var googleAccount: String?
    public var photo: Artwork?
    public var isSelected: Bool
    public var isDisabled: Bool
    public var id: String { "\(selection.authUser):\(selection.datasyncId)" }

    public init(selection: YouTubeAccountSelection, name: String, handle: String? = nil,
                googleAccount: String? = nil, photo: Artwork? = nil, isSelected: Bool = false, isDisabled: Bool = false) {
        self.selection = selection; self.name = name; self.handle = handle
        self.googleAccount = googleAccount; self.photo = photo
        self.isSelected = isSelected; self.isDisabled = isDisabled
    }
}
