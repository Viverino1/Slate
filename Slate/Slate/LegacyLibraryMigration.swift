import Foundation

struct LegacyLibraryMigration {
    private struct LegacyIndex: Decodable {
        var items: [LegacyItem]
        var selectedNoteID: UUID?
    }

    private struct LegacyItem: Decodable {
        enum Kind: String, Codable { case folder, note }

        let id: UUID
        let kind: Kind
        let title: String
        let parentID: UUID?
    }

    private struct Entry: Codable {
        let id: UUID
        let kind: LegacyItem.Kind
        let path: [String]
    }

    private struct Plan: Codable {
        let entries: [Entry]
        let selectedNoteID: UUID?
        var completed = false
    }

    let legacyDirectory: URL
    let documentsDirectory: URL

    init(legacyDirectory: URL = URL.applicationSupportDirectory.appending(path: "Slate"),
         documentsDirectory: URL = URL.documentsDirectory) {
        self.legacyDirectory = legacyDirectory
        self.documentsDirectory = documentsDirectory
    }

    func migrate() throws -> URL? {
        let files = FileManager.default
        let source = legacyDirectory.appending(path: "Files.json")
        guard files.fileExists(atPath: source.path) else { return nil }
        let receipt = legacyDirectory.appending(path: "Document Migration.json")
        var plan: Plan
        if files.fileExists(atPath: receipt.path) {
            plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: receipt))
            guard !plan.completed else { return nil }
        } else {
            let index = try JSONDecoder().decode(LegacyIndex.self, from: Data(contentsOf: source))
            plan = try makePlan(for: index)
            try JSONEncoder().encode(plan).write(to: receipt, options: .atomic)
        }

        for entry in plan.entries {
            let destination = url(for: entry.path)
            if entry.kind == .folder {
                try files.createDirectory(at: destination, withIntermediateDirectories: true)
            } else if !files.fileExists(atPath: destination.path) {
                let drawing = legacyDirectory.appending(path: "Drawings").appending(path: entry.id.uuidString + ".json")
                do {
                    var snapshot = try JSONDecoder().decode(DrawingSnapshot.self, from: Data(contentsOf: drawing))
                    if !snapshot.hasValidViewport {
                        snapshot.viewport = CanvasViewport()
                    }
                    try SlateNoteDocument.writeNew(JSONEncoder().encode(snapshot), to: destination)
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                    try SlateNoteDocument.createBlank(at: destination)
                } catch is DecodingError {
                    try SlateNoteDocument.createBlank(at: destination)
                }
            }
        }

        // Keep the old library as a backup, and never import it again after this receipt is committed.
        plan.completed = true
        try JSONEncoder().encode(plan).write(to: receipt, options: .atomic)
        return plan.entries.first { $0.id == plan.selectedNoteID && $0.kind == .note }.map { url(for: $0.path) }
    }

    private func makePlan(for index: LegacyIndex) throws -> Plan {
        let children = Dictionary(grouping: index.items, by: \.parentID)
        var entries: [Entry] = []
        var visited: Set<UUID> = []

        func visit(_ parentID: UUID?, in directory: [String]) throws {
            var reserved = Set<String>()
            for item in children[parentID, default: []] {
                guard visited.insert(item.id).inserted else { throw CocoaError(.fileReadCorruptFile) }
                let title = safeName(item.title)
                let suffix = item.kind == .note ? "." + SlateNoteDocument.filenameExtension : ""
                var name = title + suffix
                var number = 2
                while reserved.contains(name.lowercased()) || FileManager.default.fileExists(atPath: url(for: directory + [name]).path) {
                    name = "\(title) \(number)\(suffix)"
                    number += 1
                }
                reserved.insert(name.lowercased())
                let path = directory + [name]
                entries.append(Entry(id: item.id, kind: item.kind, path: path))
                if item.kind == .folder {
                    try visit(item.id, in: path)
                }
            }
        }

        try visit(nil, in: [])
        guard entries.count == index.items.count else { throw CocoaError(.fileReadCorruptFile) }
        return Plan(entries: entries, selectedNoteID: index.selectedNoteID)
    }

    private func safeName(_ title: String) -> String {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))
        let allowed = title.components(separatedBy: .controlCharacters.union(CharacterSet(charactersIn: "/:"))).joined(separator: " ")
        var name = allowed.trimmingCharacters(in: trimSet)
        while name.utf8.count > 220 { name.removeLast() }
        name = name.trimmingCharacters(in: trimSet)
        return name.isEmpty ? "Untitled" : name
    }

    private func url(for components: [String]) -> URL {
        components.reduce(documentsDirectory) { $0.appending(path: $1) }
    }
}
