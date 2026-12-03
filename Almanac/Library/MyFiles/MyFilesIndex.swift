import Foundation

/// My files as one more source beside the Library's archives, under the reserved archive id
/// `myfiles`, with paths like `<fileID>#p12` (see `MyFilePath`).
struct MyFilesIndex: Sendable {
    static let archiveID = "myfiles"
    static let name = "My files"

    static func owns(_ archiveID: String) -> Bool { archiveID == Self.archiveID }

    /// A file's start: its first page, or its first passage.
    static func ref(for file: MyFile) -> ArticleRef {
        let path = MyFilePath(fileID: file.id, anchor: file.kind == .pdf ? .page(1) : .section(0))
        return ArticleRef(archiveID: archiveID, path: path.text, title: file.title)
    }
}
