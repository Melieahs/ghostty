import AppKit
import SwiftUI

/// Resolves a user-entered SF Symbol name, falling back to a generic terminal
/// symbol so the UI never shows an empty icon slot.
private func resolvedSymbolName(_ name: String) -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let candidate = trimmed.isEmpty ? "terminal" : trimmed
    if NSImage(systemSymbolName: candidate, accessibilityDescription: nil) != nil {
        return candidate
    }
    return "terminal"
}

/// Management UI for the Touch Bar shortcut commands.
///
/// This follows the macOS settings conventions used by the rest of the app:
/// a plain SwiftUI window with a list on the left and an editor on the right,
/// native controls only, and no custom chrome.
struct ShortcutCommandsSettingsView: View {
    @ObservedObject var store: ShortcutCommandStore

    @State private var selection: ShortcutCommand.ID?

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 220, idealWidth: 240, maxWidth: 320)

            detail
                .frame(minWidth: 460)
        }
        .frame(minWidth: 760, minHeight: 460)
        .onAppear {
            if selection == nil {
                selection = store.commands.first?.id
            }
        }
        .onChange(of: store.commands) { commands in
            if let selection, !commands.contains(where: { $0.id == selection }) {
                self.selection = commands.first?.id
            }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(store.commands) { command in
                    Label {
                        Text(displayTitle(for: command))
                    } icon: {
                        Image(systemName: iconName(for: command))
                    }
                    .tag(command.id)
                }
                .onMove { source, destination in
                    store.move(from: source, to: destination)
                }
            }
            .listStyle(.sidebar)

            Divider()

            HStack(spacing: 10) {
                Button {
                    let command = store.add()
                    selection = command.id
                } label: {
                    Image(systemName: "plus")
                }
                .help("Add Command")

                Button {
                    guard let selection else { return }
                    store.delete(id: selection)
                    self.selection = store.commands.first?.id
                } label: {
                    Image(systemName: "minus")
                }
                .disabled(selection == nil)
                .help("Delete Command")

                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if let selection, let binding = binding(for: selection) {
            ShortcutCommandEditor(
                command: binding,
                onDelete: {
                    store.delete(id: selection)
                    self.selection = store.commands.first?.id
                }
            )
        } else {
            VStack(spacing: 10) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 28))
                    .foregroundColor(.secondary)
                Text("Select a command to edit it, or add a new one.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func binding(for id: ShortcutCommand.ID) -> Binding<ShortcutCommand>? {
        guard store.commands.contains(where: { $0.id == id }) else { return nil }
        return Binding(
            get: {
                store.commands.first(where: { $0.id == id })
                    ?? ShortcutCommand(title: "New Command")
            },
            set: { store.update($0) }
        )
    }

    private func displayTitle(for command: ShortcutCommand) -> String {
        let title = command.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "Untitled" : title
    }

    private func iconName(for command: ShortcutCommand) -> String {
        resolvedSymbolName(command.icon)
    }
}

/// Editor for a single shortcut command.
private struct ShortcutCommandEditor: View {
    @Binding var command: ShortcutCommand
    var onDelete: () -> Void

    private static let commonIcons: [String] = [
        "terminal", "bolt.fill", "hammer.fill", "wrench.and.screwdriver",
        "git.branch", "arrow.down.circle", "arrow.triangle.2.circlepath",
        "play.fill", "shippingbox.fill", "server.rack", "gauge",
        "list.bullet.rectangle", "network", "folder", "doc.text.magnifyingglass",
        "trash", "power", "flask", "cpu", "gearshape",
    ]

    var body: some View {
        Form {
            Section("Command") {
                TextField("Name", text: $command.title)

                HStack(spacing: 8) {
                    TextField("SF Symbol", text: $command.icon)
                        .textFieldStyle(.roundedBorder)

                    Image(systemName: iconName)
                        .frame(width: 20)

                    Menu {
                        ForEach(Self.commonIcons, id: \.self) { icon in
                            Button {
                                command.icon = icon
                            } label: {
                                Label(icon, systemImage: icon)
                            }
                        }
                    } label: {
                        Image(systemName: "square.grid.2x2")
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 28)
                    .help("Choose a common SF Symbol")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Shell Command")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    TextEditor(text: $command.command)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 96)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                        )
                }
            }

            Section("Options") {
                HStack(spacing: 8) {
                    TextField(
                        "Working directory (optional)",
                        text: Binding(
                            get: { command.workingDirectory ?? "" },
                            set: { command.workingDirectory = $0.isEmpty ? nil : $0 }
                        )
                    )
                    .textFieldStyle(.roundedBorder)

                    Button("Choose…") {
                        chooseWorkingDirectory()
                    }
                }

                Toggle(
                    "Require confirmation before running",
                    isOn: $command.requiresConfirmation
                )
            }

            Section {
                HStack {
                    Spacer()
                    Button("Delete Command", role: .destructive, action: onDelete)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var iconName: String {
        resolvedSymbolName(command.icon)
    }

    private func chooseWorkingDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let url = panel.url {
            command.workingDirectory = url.path
        }
    }
}
