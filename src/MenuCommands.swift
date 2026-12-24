import AppKit

/// Runs the menus' own items from the palette.
///
/// Reading the menus, rather than listing every action a second time, means a
/// command does the same thing, says the same thing and is available at the
/// same moments wherever it is chosen.
@MainActor
enum MenuCommands {
    static func actions(in menu: NSMenu) -> [PaletteCommandID: PaletteAction] {
        var actions: [PaletteCommandID: PaletteAction] = [:]
        collect(from: menu, into: &actions)
        return actions
    }

    private static func collect(from menu: NSMenu, into actions: inout [PaletteCommandID: PaletteAction]) {
        // Validates every item, which is what enables and retitles them.
        menu.update()
        for item in menu.items where !item.isSeparatorItem && !item.isHidden {
            if let submenu = item.submenu {
                // Filled in as they open, with notes and backups, not commands.
                if submenu.delegate == nil { collect(from: submenu, into: &actions) }
                continue
            }
            guard let action = item.action,
                  let command = PaletteCommand.all.first(where: { $0.isCalled(item.title) }),
                  actions[command.id] == nil
            else { continue }
            actions[command.id] = PaletteAction(
                title: command.menuTitles.count > 1 ? item.title : nil,
                isAvailable: item.isEnabled,
                run: { NSApp.sendAction(action, to: item.target, from: item) }
            )
        }
    }
}
