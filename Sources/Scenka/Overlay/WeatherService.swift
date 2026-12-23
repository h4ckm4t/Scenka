import AppKit
import CoreLocation
import MapKit
import ScenkaCore

/// The weather for the overlay: the Mac's location (asked once, rounded to
/// about 1 km before it leaves the app), the current conditions from
/// Open-Meteo (free, no key, no account) and the town's name from Apple's maps.
/// Refreshed every 30 minutes while the weather overlay is on.
@MainActor
final class WeatherService: NSObject, CLLocationManagerDelegate {
    static let shared = WeatherService()
    /// Posted on the main thread when the state or the conditions change.
    nonisolated static let changed = Notification.Name("local.scenka.weather-changed")

    enum State: Equatable {
        case off
        case locating
        /// Location Services are off for Scenka (System Settings › Privacy & Security › Location Services).
        case denied
        case ready
        case failed(String)
    }

    struct Conditions: Equatable {
        var temperature: Double
        var code: Int
        var isDay: Bool
        var place: String?
        var updated: Date
    }

    private(set) var state: State = .off
    private(set) var conditions: Conditions?

    private lazy var manager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.delegate = self
        return manager
    }()
    private var enabled = false
    private var refreshTimer: Timer?
    private var fetching = false
    private var place: String?
    private var placeLocation: CLLocation?
    private var lastLocation: CLLocation?

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on {
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { _ in
                MainActor.assumeIsolated { WeatherService.shared.refresh() }
            }
            refresh()
        } else {
            refreshTimer?.invalidate()
            refreshTimer = nil
            set(.off)
        }
    }

    /// Asks for the location (and, the first time, for permission); the weather follows.
    func refresh() {
        guard enabled else { return }
        switch manager.authorizationStatus {
        case .notDetermined:
            set(.locating)
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            set(.denied)
        default:
            if conditions == nil { set(.locating) }
            manager.requestLocation()
        }
    }

    /// After waking up: fetch again if the conditions are old.
    func refreshIfStale() {
        guard enabled else { return }
        if let conditions, Date().timeIntervalSince(conditions.updated) < 30 * 60 { return }
        refresh()
    }

    // MARK: - CLLocationManagerDelegate (main thread: the manager was made there)

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { WeatherService.shared.refresh() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        MainActor.assumeIsolated {
            let service = WeatherService.shared
            service.lastLocation = location
            Task { await service.fetch(location) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let text = error.localizedDescription
        MainActor.assumeIsolated {
            let service = WeatherService.shared
            Log.app.error("Pogoda: lokalizacja niedostępna: \(text, privacy: .public)")
            // The last known place is good enough for the weather.
            if let last = service.lastLocation {
                Task { await service.fetch(last) }
            } else if service.manager.authorizationStatus == .denied {
                service.set(.denied)
            } else {
                service.set(.failed("brak lokalizacji"))
            }
        }
    }

    // MARK: - Open-Meteo

    private func fetch(_ location: CLLocation) async {
        guard enabled, !fetching else { return }
        fetching = true
        defer { fetching = false }
        // About 1 km is plenty for the weather; the exact position never leaves the Mac.
        let rounded = CLLocation(latitude: (location.coordinate.latitude * 100).rounded() / 100,
                                 longitude: (location.coordinate.longitude * 100).rounded() / 100)
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.2f", rounded.coordinate.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.2f", rounded.coordinate.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,is_day"),
            URLQueryItem(name: "timezone", value: "auto"),
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let current = json["current"] as? [String: Any],
                  let temperature = (current["temperature_2m"] as? NSNumber)?.doubleValue,
                  let code = (current["weather_code"] as? NSNumber)?.intValue else {
                throw URLError(.cannotParseResponse)
            }
            let isDay = (current["is_day"] as? NSNumber)?.intValue != 0
            if place == nil || (placeLocation?.distance(from: rounded) ?? .infinity) > 5000 {
                place = await Self.placeName(rounded)
                placeLocation = rounded
            }
            conditions = Conditions(temperature: temperature, code: code, isDay: isDay, place: place, updated: Date())
            Log.app.info("Pogoda: \(Int(temperature.rounded()), privacy: .public)°C, kod \(code, privacy: .public), \(self.place ?? "-", privacy: .private)")
            set(.ready)
        } catch {
            Log.app.error("Pogoda: \(error.localizedDescription, privacy: .public)")
            // Keep showing the last conditions; try again at the next refresh.
            if conditions == nil { set(.failed("brak połączenia z Open-Meteo")) }
        }
    }

    /// The town, in Polish, from Apple's maps (the same rounded position).
    private static func placeName(_ location: CLLocation) async -> String? {
        if #available(macOS 26.0, *) {
            guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
            request.preferredLocale = Locale(identifier: "pl_PL")
            let items = try? await request.mapItems
            return items?.first?.addressRepresentations?.cityName
        } else {
            let placemarks = try? await CLGeocoder().reverseGeocodeLocation(location, preferredLocale: Locale(identifier: "pl_PL"))
            return placemarks?.first?.locality
        }
    }

    private func set(_ state: State) {
        self.state = state
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    // MARK: - Words and symbols

    /// WMO weather code → Polish words and an SF Symbol.
    static func describe(code: Int, isDay: Bool) -> (text: String, symbol: String) {
        switch code {
        case 0: return ("bezchmurnie", isDay ? "sun.max.fill" : "moon.stars.fill")
        case 1: return (isDay ? "słonecznie" : "pogodnie", isDay ? "sun.max.fill" : "moon.fill")
        case 2: return ("częściowe zachmurzenie", isDay ? "cloud.sun.fill" : "cloud.moon.fill")
        case 3: return ("pochmurno", "cloud.fill")
        case 45, 48: return ("mgła", "cloud.fog.fill")
        case 51, 53, 55: return ("mżawka", "cloud.drizzle.fill")
        case 56, 57: return ("marznąca mżawka", "cloud.sleet.fill")
        case 61, 63: return ("deszcz", "cloud.rain.fill")
        case 65: return ("ulewa", "cloud.heavyrain.fill")
        case 66, 67: return ("marznący deszcz", "cloud.sleet.fill")
        case 71, 73, 75, 77: return ("śnieg", "cloud.snow.fill")
        case 80, 81: return ("przelotny deszcz", isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill")
        case 82: return ("ulewa", "cloud.heavyrain.fill")
        case 85, 86: return ("przelotny śnieg", "cloud.snow.fill")
        case 95: return ("burza", "cloud.bolt.rain.fill")
        case 96, 99: return ("burza z gradem", "cloud.bolt.rain.fill")
        default: return ("", "thermometer.medium")
        }
    }

    /// `3°C`, `−4°C` (a real minus sign).
    static func temperatureText(_ value: Double) -> String {
        let degrees = Int(value.rounded())
        return degrees < 0 ? "−\(-degrees)°C" : "\(degrees)°C"
    }

    /// One line for the menu.
    var menuStatus: String {
        switch state {
        case .off: return "wyłączona"
        case .locating: return "szukam lokalizacji…"
        case .denied: return "brak zgody na lokalizację"
        case .failed(let reason): return reason
        case .ready:
            guard let conditions else { return "" }
            let words = Self.describe(code: conditions.code, isDay: conditions.isDay).text
            return [Self.temperatureText(conditions.temperature), words, conditions.place]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }
}
