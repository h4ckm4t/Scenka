import Foundation

/// The "Scenka" section in System Settings › Wallpaper (desktop and screen saver).
enum SettingsModels {
    static func build() -> AnyObject? {
        let bundleID = Bundle.main.bundleIdentifier ?? "local.scenka.app.wallpaper"
        let provider = ChoiceProviderID(rawValue: bundleID)
        var items: [SettingsItem] = []
        for (index, entry) in WallpaperLibrary.shared.items.enumerated() {
            guard let thumbnail = WallpaperLibrary.shared.settingsThumbnail(for: entry), let video = entry.videoURL else { continue }
            let choiceID = ChoiceID(
                id: entry.id,
                descriptor: ChoiceIDDescriptor(provider: provider, identifier: entry.id, files: [video],
                                               configuration: Data(entry.id.utf8))
            )
            let descriptor = ChoiceDescriptor(
                id: choiceID, provider: provider, identifier: entry.id, name: entry.title,
                localizedDescription: "Scenka", thumbnail: .image(url: thumbnail),
                isDownloaded: true, options: []
            )
            items.append(SettingsItem(
                id: choiceID, localizedName: entry.title, thumbnail: .image(url: thumbnail), choice: descriptor,
                contentBadge: .video, showInTopLevel: true, sortOrder: index, disposability: .none, contextMenu: nil
            ))
        }
        let group = SettingsGroup(
            id: GroupID(id: "scenka"),
            items: items,
            localizedName: "Scenka",
            disposability: .none,
            sortOrder: -100,
            sortID: GroupSortID(id: "com.apple.wallpaper.aerials"),
            allChoiceID: nil,
            shouldHideItemLabels: false,
            contextMenu: nil,
            thumbnail: nil
        )
        let model = SettingsViewModel(groups: items.isEmpty ? [] : [group], refreshPolicy: .default, isModificationDisabled: false)
        return remap(SettingsViewModels(desktop: model, screenSaver: model))
    }

    static func empty() -> AnyObject? {
        remap(SettingsViewModels(
            desktop: SettingsViewModel(groups: [], refreshPolicy: .default, isModificationDisabled: false),
            screenSaver: nil
        ))
    }

    /// Archives our Codable shim and unarchives it as Apple's private
    /// WallpaperSettingsViewModelsXPC (technique from Phosphene, MIT).
    private static func remap(_ models: SettingsViewModels) -> AnyObject? {
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: ShimViewModelsXPC(value: models), requiringSecureCoding: false),
              let realClass = objc_getClass("WallpaperSettingsViewModelsXPC") as? AnyClass,
              let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else {
            extLog("Ustawienia: nie da się zbudować modelu")
            return nil
        }
        unarchiver.requiresSecureCoding = false
        unarchiver.decodingFailurePolicy = .setErrorAndReturn
        unarchiver.setClass(realClass, forClassName: "ShimViewModelsXPC")
        let result = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey)
        if let error = unarchiver.error { extLog("Ustawienia: \(error)") }
        unarchiver.finishDecoding()
        return result as AnyObject?
    }
}
