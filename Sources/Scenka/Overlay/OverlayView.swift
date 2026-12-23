import AppKit
import ScenkaCore

/// How the overlay looks on a scene: like the Matrix rain (its colour,
/// monospaced, glowing) or like the lock screen clock (white, soft shadow).
struct OverlayLook: Equatable {
    enum Kind: Equatable { case matrix, system }

    var kind: Kind
    /// Matrix: the colour of the rain's trails.
    var color: NSColor

    static let matrixGreen = NSColor(srgbRed: 0x2b / 255, green: 1, blue: 0x6a / 255, alpha: 1)
    static let system = OverlayLook(kind: .system, color: .white)

    /// What the scene suggests: Matrix scenes (tag `matrix`) in their colour.
    static func suggested(by pkg: ScenePackage, values: [String: ParamValue]) -> OverlayLook {
        guard (pkg.manifest.tags ?? []).contains(where: { $0.lowercased() == "matrix" }) else { return .system }
        let color = values["color"].flatMap { color(hex: $0.queryString) } ?? matrixGreen
        return OverlayLook(kind: .matrix, color: color)
    }

    /// The look after the user's choice in the menu (by scene, always Matrix, always system).
    func styled(_ style: OverlaySettings.Style) -> OverlayLook {
        switch style {
        case .scene: return self
        case .matrix: return kind == .matrix ? self : OverlayLook(kind: .matrix, color: Self.matrixGreen)
        case .system: return .system
        }
    }

    private static func color(hex text: String) -> NSColor? {
        var hex = text.trimmingCharacters(in: .whitespaces)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
                       blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
}

/// A soft dark glow behind the text, so the rain or a bright film behind it
/// does not get in the way of reading.
private final class BackdropView: NSView {
    override func makeBackingLayer() -> CALayer {
        let layer = CAGradientLayer()
        layer.type = .radial
        layer.startPoint = CGPoint(x: 0.5, y: 0.5)
        layer.endPoint = CGPoint(x: 1, y: 1)
        return layer
    }

    var strength: CGFloat = 0.5 {
        didSet {
            (layer as? CAGradientLayer)?.colors = [NSColor.black.withAlphaComponent(strength).cgColor,
                                                   NSColor.black.withAlphaComponent(strength * 0.6).cgColor,
                                                   NSColor.black.withAlphaComponent(0).cgColor]
            (layer as? CAGradientLayer)?.locations = [0, 0.55, 1]
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Clock, date and weather over the wallpaper of one display. It sits in the
/// desktop window above the scene, so it stays under the desktop icons and
/// every window, and it never takes clicks. It changes once a minute; between
/// changes it costs nothing.
final class OverlayView: NSView {
    private let stack = NSStackView()
    private let backdrop = BackdropView()
    private let timeLabel = NSTextField(labelWithString: "")
    private let dateLabel = NSTextField(labelWithString: "")
    private let weatherRow = NSStackView()
    private let weatherIcon = NSImageView()
    private let weatherLabel = NSTextField(labelWithString: "")
    private var placement: [NSLayoutConstraint] = []

    private var screenFrame: NSRect
    private var visibleFrame: NSRect
    private var settings = OverlaySettings()
    private var sceneLook = OverlayLook.system
    private var weather: WeatherService.Conditions?

    private static let timeFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "pl_PL")
        formatter.dateFormat = "H:mm"
        return formatter
    }()

    private static let dateFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "pl_PL")
        formatter.dateFormat = "EEEE, d MMMM"
        return formatter
    }()

    init(screen: NSScreen) {
        screenFrame = screen.frame
        visibleFrame = screen.visibleFrame
        super.init(frame: NSRect(origin: .zero, size: screen.frame.size))
        wantsLayer = true
        autoresizingMask = [.width, .height]

        for label in [timeLabel, dateLabel, weatherLabel] {
            label.isBezeled = false
            label.drawsBackground = false
            label.isEditable = false
            label.isSelectable = false
            label.lineBreakMode = .byClipping
        }
        weatherIcon.imageScaling = .scaleProportionallyUpOrDown
        weatherRow.orientation = .horizontal
        weatherRow.spacing = 8
        weatherRow.alignment = .centerY
        weatherRow.addArrangedSubview(weatherIcon)
        weatherRow.addArrangedSubview(weatherLabel)

        stack.orientation = .vertical
        stack.spacing = 2
        stack.wantsLayer = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(timeLabel)
        stack.addArrangedSubview(dateLabel)
        stack.setCustomSpacing(10, after: dateLabel)
        stack.addArrangedSubview(weatherRow)
        backdrop.wantsLayer = true
        addSubview(backdrop)
        addSubview(stack)
        restyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Never in the way of clicks (the desktop window ignores the mouse anyway).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The dark glow follows the text, a little larger than it.
    override func layout() {
        super.layout()
        let frame = stack.frame
        backdrop.frame = frame.insetBy(dx: -frame.height * 0.55, dy: -frame.height * 0.45)
    }

    func update(screen: NSScreen) {
        guard screen.frame != screenFrame || screen.visibleFrame != visibleFrame else { return }
        screenFrame = screen.frame
        visibleFrame = screen.visibleFrame
        restyle()
    }

    func apply(settings: OverlaySettings) {
        guard settings != self.settings else { return }
        self.settings = settings
        restyle()
    }

    func apply(sceneLook: OverlayLook) {
        guard sceneLook != self.sceneLook else { return }
        self.sceneLook = sceneLook
        restyle()
    }

    func apply(weather: WeatherService.Conditions?) {
        self.weather = weather
        fillWeather()
        refreshVisibility()
    }

    func updateTime(_ now: Date) {
        timeLabel.stringValue = Self.timeFormat.string(from: now)
        dateLabel.stringValue = Self.dateFormat.string(from: now)
    }

    // MARK: - Look and place

    private func restyle() {
        let look = sceneLook.styled(settings.style)
        // Sizes follow the screen: on a 1620 pt tall display the clock is about 80 pt.
        let clockSize = min(110, max(44, screenFrame.height * 0.05))
        let lineSize = (clockSize * 0.31).rounded()

        let textColor: NSColor
        let shadow = NSShadow()
        switch look.kind {
        case .matrix:
            timeLabel.font = .monospacedSystemFont(ofSize: clockSize, weight: .medium)
            dateLabel.font = .monospacedSystemFont(ofSize: lineSize, weight: .regular)
            weatherLabel.font = .monospacedSystemFont(ofSize: lineSize, weight: .regular)
            // The text like the bright head of a drop, the glow like its trail.
            textColor = look.color.blended(withFraction: 0.45, of: .white) ?? look.color
            shadow.shadowColor = look.color.withAlphaComponent(0.95)
            shadow.shadowBlurRadius = clockSize * 0.16
            shadow.shadowOffset = .zero
        case .system:
            timeLabel.font = .systemFont(ofSize: clockSize, weight: .semibold)
            dateLabel.font = .systemFont(ofSize: lineSize, weight: .medium)
            weatherLabel.font = .systemFont(ofSize: lineSize, weight: .medium)
            textColor = NSColor.white.withAlphaComponent(0.95)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
            shadow.shadowBlurRadius = 8
            shadow.shadowOffset = NSSize(width: 0, height: -1)
        }
        for label in [timeLabel, dateLabel, weatherLabel] { label.textColor = textColor }
        weatherIcon.contentTintColor = textColor
        weatherIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: lineSize, weight: .medium)
        // One shadow for the whole group: the layer's shadow follows all the text.
        stack.shadow = shadow
        weatherRow.spacing = (lineSize * 0.4).rounded()

        // Matrix: the rain behind the text is hidden more; a film is only darkened a little.
        backdrop.strength = look.kind == .matrix ? 0.7 : 0.3
        place(margin: (clockSize * 0.9).rounded())
        fillWeather()
        refreshVisibility()
    }

    /// Anchors the group to a corner (or the top middle) of the usable part of
    /// the screen, clear of the menu bar and the Dock.
    private func place(margin: CGFloat) {
        NSLayoutConstraint.deactivate(placement)
        let left = visibleFrame.minX - screenFrame.minX + margin
        let right = screenFrame.maxX - visibleFrame.maxX + margin
        let bottom = visibleFrame.minY - screenFrame.minY + margin
        let top = screenFrame.maxY - visibleFrame.maxY + margin
        switch settings.position {
        case .bottomLeft:
            stack.alignment = .leading
            placement = [stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: left),
                         stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -bottom)]
        case .topLeft:
            stack.alignment = .leading
            placement = [stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: left),
                         stack.topAnchor.constraint(equalTo: topAnchor, constant: top)]
        case .topCenter:
            stack.alignment = .centerX
            placement = [stack.centerXAnchor.constraint(equalTo: centerXAnchor),
                         stack.topAnchor.constraint(equalTo: topAnchor, constant: top)]
        case .topRight:
            stack.alignment = .trailing
            placement = [stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -right),
                         stack.topAnchor.constraint(equalTo: topAnchor, constant: top)]
        case .bottomRight:
            stack.alignment = .trailing
            placement = [stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -right),
                         stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -bottom)]
        }
        NSLayoutConstraint.activate(placement)
    }

    private func fillWeather() {
        guard let weather else {
            weatherLabel.stringValue = ""
            weatherIcon.image = nil
            return
        }
        let words = WeatherService.describe(code: weather.code, isDay: weather.isDay)
        weatherIcon.image = NSImage(systemSymbolName: words.symbol, accessibilityDescription: words.text)
        weatherLabel.stringValue = [WeatherService.temperatureText(weather.temperature), words.text, weather.place]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func refreshVisibility() {
        timeLabel.isHidden = !settings.clock
        dateLabel.isHidden = !settings.clock
        weatherRow.isHidden = !settings.weather || weather == nil
        isHidden = !settings.clock && weatherRow.isHidden
        needsLayout = true
    }
}

/// Keeps every display's overlay in step: the settings, the minute tick and the weather.
@MainActor
final class OverlayCenter {
    static let shared = OverlayCenter()

    private(set) var settings = OverlaySettings()
    private var views: [WeakOverlay] = []
    private var minuteTimer: Timer?
    private var tokens: [NSObjectProtocol] = []

    private struct WeakOverlay { weak var view: OverlayView? }

    private init() {
        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: WeatherService.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { OverlayCenter.shared.weatherChanged() }
        })
        // A new day, another time zone, the clock set by hand: show the right time at once.
        for name in [NSNotification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange, .NSCalendarDayChanged] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { OverlayCenter.shared.restartClock() }
            })
        }
        tokens.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                OverlayCenter.shared.restartClock()
                WeatherService.shared.refreshIfStale()
            }
        })
    }

    func register(_ view: OverlayView) {
        views.removeAll { $0.view == nil }
        views.append(WeakOverlay(view: view))
        view.apply(settings: settings)
        view.apply(weather: settings.weather ? WeatherService.shared.conditions : nil)
        view.updateTime(Date())
    }

    func apply(_ settings: OverlaySettings) {
        self.settings = settings
        for view in liveViews { view.apply(settings: settings) }
        WeatherService.shared.setEnabled(settings.weather)
        weatherChanged()
        restartClock()
    }

    private var liveViews: [OverlayView] { views.compactMap(\.view) }

    private func weatherChanged() {
        let conditions = settings.weather ? WeatherService.shared.conditions : nil
        for view in liveViews { view.apply(weather: conditions) }
    }

    /// Ticks at the start of every minute (only while the clock is shown).
    private func restartClock() {
        minuteTimer?.invalidate()
        minuteTimer = nil
        let now = Date()
        for view in liveViews { view.updateTime(now) }
        guard settings.clock else { return }
        let next = Calendar.current.nextDate(after: now, matching: DateComponents(second: 0), matchingPolicy: .nextTime) ?? now.addingTimeInterval(60)
        let timer = Timer(fire: next.addingTimeInterval(0.05), interval: 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                let now = Date()
                for view in OverlayCenter.shared.liveViews { view.updateTime(now) }
            }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        minuteTimer = timer
    }
}
