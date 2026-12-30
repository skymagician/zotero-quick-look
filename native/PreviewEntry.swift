// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

// The pipe carries either an absolute file path or a note reference.
// A note title that happens to look like a path can never open a file.
enum PreviewEntry: Decodable {
    case file(URL)
    case note(id: Int, title: String)

    private enum Keys: String, CodingKey { case noteID, title }

    init(from decoder: Decoder) throws {
        if let path = try? decoder.singleValueContainer().decode(String.self) {
            guard path.hasPrefix("/") else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Expected a local path"))
            }
            self = .file(URL(fileURLWithPath: path))
        } else {
            let values = try decoder.container(keyedBy: Keys.self)
            self = .note(id: try values.decode(Int.self, forKey: .noteID), title: try values.decode(String.self, forKey: .title))
        }
    }

    var url: URL? {
        if case let .file(url) = self { return url }
        return nil
    }

    var noteID: Int? {
        if case let .note(id, _) = self { return id }
        return nil
    }

    var name: String {
        switch self {
        case .file(let url): return url.lastPathComponent
        case .note(_, let title): return title
        }
    }
}
