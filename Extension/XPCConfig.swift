import ExtensionFoundation
import Foundation

/// Accepts the XPC connection from WallpaperAgent and allows the private
/// classes it sends. Based on Phosphene (MIT, (c) 2026 kageroumado).
struct XPCConfig: AppExtensionConfiguration {
    func accept(connection: NSXPCConnection) -> Bool {
        extLog("XPC: połączenie od pid \(connection.processIdentifier)")
        let exported = NSXPCInterface(with: (any WallpaperExtensionXPCProtocol).self)

        let typeNames = [
            "WallpaperIDXPC", "WallpaperCreationRequestXPC", "WallpaperUpdateRequestXPC",
            "WallpaperRemoteContextXPC", "WallpaperSnapshotXPC", "WallpaperContentTypeSetXPC",
            "WallpaperChoiceIDXPC", "WallpaperChoiceIDsXPC", "WallpaperExtensionChoiceRequestXPC",
            "WallpaperChoiceRequestAdditionResultXPC", "WallpaperDebugRequestXPC", "WallpaperDebugResponseXPC",
            "WallpaperMigrationVersionXPC", "WallpaperSettingsViewModelsXPC", "AuditTokenXPC",
        ]
        let allTypes = NSMutableSet()
        for name in typeNames {
            if let cls = objc_getClass(name) { allTypes.add(cls) } else { extLog("XPC: brak typu \(name)") }
        }
        for cls: AnyClass in [NSString.self, NSNumber.self, NSData.self, NSArray.self, NSDictionary.self, NSURL.self, NSError.self] {
            allTypes.add(cls)
        }
        let classes = Set(allTypes.compactMap { $0 as? AnyHashable })

        let selectors: [(Selector, Int, Bool)] = [
            (#selector(XPCHandler.acquire(withId:request:reply:)), 0, false),
            (#selector(XPCHandler.acquire(withId:request:reply:)), 1, false),
            (#selector(XPCHandler.acquire(withId:request:reply:)), 0, true),
            (#selector(XPCHandler.update(withId:request:reply:)), 0, false),
            (#selector(XPCHandler.update(withId:request:reply:)), 1, false),
            (#selector(XPCHandler.invalidate(withId:reply:)), 0, false),
            (#selector(XPCHandler.snapshot(withId:reply:)), 0, false),
            (#selector(XPCHandler.snapshot(withId:reply:)), 0, true),
            (#selector(XPCHandler.provideSettingsViewModels(withContentTypes:reply:)), 0, false),
            (#selector(XPCHandler.provideSettingsViewModels(withContentTypes:reply:)), 0, true),
            (#selector(XPCHandler.addChoiceRequest(withChoiceRequest:onBehalfOfProcess:reply:)), 0, false),
            (#selector(XPCHandler.addChoiceRequest(withChoiceRequest:onBehalfOfProcess:reply:)), 1, false),
            (#selector(XPCHandler.addChoiceRequest(withChoiceRequest:onBehalfOfProcess:reply:)), 0, true),
            (#selector(XPCHandler.removeChoiceRequest(withChoiceRequest:reply:)), 0, false),
            (#selector(XPCHandler.selectedChoicesDidChange(for:reply:)), 0, false),
            (#selector(XPCHandler.invokeContextMenuAction(withMenuItemID:groupItemID:reply:)), 0, false),
            (#selector(XPCHandler.invokeContextMenuAction(withMenuItemID:groupItemID:reply:)), 1, false),
            (#selector(XPCHandler.isChoiceDownloaded(with:reply:)), 0, false),
            (#selector(XPCHandler.download(withChoiceID:reply:)), 0, false),
            (#selector(XPCHandler.pauseDownload(for:reply:)), 0, false),
            (#selector(XPCHandler.cancelDownload(for:reply:)), 0, false),
            (#selector(XPCHandler.resumeDownload(for:reply:)), 0, false),
            (#selector(XPCHandler.removeDownload(for:reply:)), 0, false),
            (#selector(XPCHandler.migrateSelectedChoice(for:reply:)), 0, false),
            (#selector(XPCHandler.migrateSelectedChoice(for:reply:)), 0, true),
            (#selector(XPCHandler.migrate(from:to:reply:)), 0, false),
            (#selector(XPCHandler.migrate(from:to:reply:)), 1, false),
            (#selector(XPCHandler.skipShuffledContent(withId:reply:)), 0, false),
            (#selector(XPCHandler.canSkipShuffledContent(withId:reply:)), 0, false),
            (#selector(XPCHandler.handleDebugRequest(for:reply:)), 0, false),
            (#selector(XPCHandler.handleDebugRequest(for:reply:)), 0, true),
            (#selector(XPCHandler.handleNotification(withNamed:reply:)), 0, false),
        ]
        for (selector, index, isReply) in selectors {
            exported.setClasses(classes, for: selector, argumentIndex: index, ofReply: isReply)
        }

        connection.exportedInterface = exported
        connection.remoteObjectInterface = NSXPCInterface(with: (any WallpaperExtensionProxyXPCProtocol).self)
        let handler = XPCHandler()
        connection.exportedObject = handler
        connection.interruptionHandler = { extLog("XPC: przerwane") }
        connection.invalidationHandler = { [weak handler] in
            extLog("XPC: zamknięte")
            if let handler { SettingsPush.unregister(handler) }
        }
        handler.agentProxy = connection.remoteObjectProxy as? (any WallpaperExtensionProxyXPCProtocol)
        SettingsPush.register(handler)
        connection.resume()
        // WallpaperAgent keeps the list from the extension's previous run, so
        // whatever changed in Scenka meanwhile (new imports, recorded Matrix
        // loops) reaches System Settings only when pushed.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
            WallpaperLibrary.shared.reload()
            SettingsPush.push()
            extLog("Ustawienia: wysłano listę (\(WallpaperLibrary.shared.items.count) tapet)")
        }
        return true
    }
}
