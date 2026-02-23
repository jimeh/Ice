//
//  MenuBarSnapshotBuilder+LiveCapture.swift
//  Ice
//

import Cocoa

/// Raw snapshot inputs captured from the current active menu bar.
struct MenuBarSnapshotLiveCapture {
    /// Raw menu bar items in fetched order.
    let rawItems: [MenuBarItem]

    /// Raw window IDs used by legacy cache skip logic.
    let rawWindowIDOrdering: [CGWindowID]

    /// Screen context captured alongside the raw items.
    let screenContext: MenuBarScreenContext
}

extension MenuBarSnapshotBuilder {
    /// Captures raw items and screen context for the active menu bar.
    func captureActiveMenuBarInput(
        currentItemWindowIDs: [CGWindowID]? = nil
    ) async -> MenuBarSnapshotLiveCapture {
        let displayID = Bridging.getActiveMenuBarDisplayID()
        let rawItems = await MenuBarItem.getMenuBarItems(option: .activeSpace)
        let rawWindowIDOrdering = currentItemWindowIDs ?? rawItems.reversed().map(\.windowID)

        let activeMenuBarScreen = displayID.flatMap { displayID in
            NSScreen.screens.first { $0.displayID == displayID }
        }
        let screenContext = MenuBarScreenContext(
            displayID: displayID,
            screenFrame: activeMenuBarScreen?.frame,
            frameOfNotch: activeMenuBarScreen?.frameOfNotch,
            applicationMenuFrame: activeMenuBarScreen?.getApplicationMenuFrame()
        )

        return MenuBarSnapshotLiveCapture(
            rawItems: rawItems,
            rawWindowIDOrdering: rawWindowIDOrdering,
            screenContext: screenContext
        )
    }
}
