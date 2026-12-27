import Foundation

/// What a note is tied to: opening Jot while using that app, website or
/// folder shows this note. Kept to three plain strings so it reads the same
/// in the notes folder's index whatever wrote it.
struct NoteContext: Codable, Equatable, Hashable {
    enum Kind: String, Codable {
        case app, website, folder
    }

    var kind: Kind
    /// A bundle identifier, a host without `www.`, or a folder's path.
    var value: String
    /// What to call it on screen: "Safari", "github.com", "Invoices".
    var label: String
}
