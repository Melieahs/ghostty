import AppKit
import Combine
import Foundation

/// A user-configured command shown in the Touch Bar shortcut popover.
///
/// This is deliberately a plain value type so it can be persisted as JSON and
/// edited from SwiftUI without any AppKit coupling.
struct ShortcutCommand: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var icon: String
    var command: String
    var workingDirectory: String?
    var requiresConfirmation: Bool

    init(
        id: UUID = UUID(),
        title: String,
        icon: String = "terminal",
        command: String = "",
        workingDirectory: String? = nil,
        requiresConfirmation: Bool = false
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.command = command
        self.workingDirectory = workingDirectory
        self.requiresConfirmation = requiresConfirmation
    }

    static func new() -> ShortcutCommand {
        ShortcutCommand(title: "New Command")
    }
}

/// Shared, persisted list of Touch Bar shortcut commands.
///
/// Commands live in their own JSON file under the app's Application Support
/// directory. Ghostty's own configuration file is never read or written here.
@MainActor
final class ShortcutCommandStore: ObservableObject {
    static let shared = ShortcutCommandStore()

    /// All commands in display order.
    @Published private(set) var commands: [ShortcutCommand] = []

    /// The JSON file backing this store.
    let fileURL: URL

    private var saveWorkItem: DispatchWorkItem?
    private var terminateObserver: NSObjectProtocol?

    private convenience init() {
        self.init(fileURL: Self.defaultFileURL())
    }

    /// Creates a store backed by an explicit file. Used by tests; the app
    /// always uses `shared`.
    init(fileURL: URL) {
        self.fileURL = fileURL
        load()

        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flush()
            }
        }
    }

    // MARK: Mutations

    @discardableResult
    func add() -> ShortcutCommand {
        let command = ShortcutCommand.new()
        commands.append(command)
        save()
        return command
    }

    func update(_ command: ShortcutCommand) {
        guard let index = commands.firstIndex(where: { $0.id == command.id }) else {
            return
        }
        guard commands[index] != command else { return }
        commands[index] = command
        save()
    }

    func delete(id: ShortcutCommand.ID) {
        commands.removeAll { $0.id == id }
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        // Implement the move locally instead of using SwiftUI's
        // `move(fromOffsets:toOffset:)` so this model stays UI-framework
        // independent.
        let moving = source.sorted().compactMap { index in
            commands.indices.contains(index) ? commands[index] : nil
        }
        guard !moving.isEmpty else { return }

        var result = commands
        for index in source.sorted(by: >) where result.indices.contains(index) {
            result.remove(at: index)
        }

        let removedBefore = source.filter { $0 < destination }.count
        let insertionIndex = max(0, min(result.count, destination - removedBefore))
        result.insert(contentsOf: moving, at: insertionIndex)
        commands = result
        save()
    }

    /// Replace the entire list. Used by tests and future import/export.
    func replaceAll(_ commands: [ShortcutCommand]) {
        self.commands = commands
        save()
    }

    // MARK: Persistence

    private static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support")

        let bundleID = Bundle.main.bundleIdentifier ?? "com.mitchellh.ghostty"
        return base
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("touchbar-commands.json")
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            commands = try JSONDecoder().decode([ShortcutCommand].self, from: data)
        } catch {
            Ghostty.logger.error("failed to load Touch Bar commands: \(error)")
        }
    }

    /// Coalesce rapid edits (typing in the settings window) into one write.
    private func save() {
        saveWorkItem?.cancel()

        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.writeToDisk()
            }
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// Write any pending changes immediately.
    func flush() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        writeToDisk()
    }

    private func writeToDisk() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(commands)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            Ghostty.logger.error("failed to save Touch Bar commands: \(error)")
        }
    }
}
