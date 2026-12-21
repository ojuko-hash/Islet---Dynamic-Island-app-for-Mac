import Foundation
import CoreLocation
import AppKit

/// Current weather from Open-Meteo (free, no account or API key).
///
/// Privacy: with "use my location", coordinates are rounded to 2 decimals (~1 km) before they
/// leave the Mac. With a city set in Settings, only the city name is sent (for the lookup).
final class WeatherService: NSObject, ObservableObject, CLLocationManagerDelegate {
    struct Conditions: Equatable {
        var temperature: Double
        var high: Double
        var low: Double
        var code: Int
        var isDay: Bool
        var place: String
        var unit: String            // "°C" / "°F"

        var symbol: String { WeatherService.symbol(code: code, isDay: isDay) }
        var summary: String { WeatherService.summary(code: code) }
        var temperatureText: String { "\(Int(temperature.rounded()))°" }
        var rangeText: String { "H \(Int(high.rounded()))°  L \(Int(low.rounded()))°" }
    }

    @Published private(set) var conditions: Conditions?
    /// Why there's no weather (permission, offline…), for the UI.
    @Published private(set) var problem: String?

    private let manager = CLLocationManager()
    private var timer: Timer?
    private var lastFetch = Date.distantPast
    private var settings: AppSettings { .shared }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 5 * 60
    }

    func stop() {
        timer?.invalidate(); timer = nil
        conditions = nil
    }

    /// Refresh, but not more than once every 10 minutes unless forced.
    func refresh(force: Bool = false) {
        guard settings.weatherEnabled else { return }
        guard force || Date().timeIntervalSince(lastFetch) > 10 * 60 || conditions == nil else { return }
        let city = settings.weatherCity.trimmingCharacters(in: .whitespaces)
        if !city.isEmpty {
            lookUp(city: city)
        } else {
            switch manager.authorizationStatus {
            case .notDetermined:
                NSApp.activate(ignoringOtherApps: true)
                manager.requestWhenInUseAuthorization()
            case .denied, .restricted:
                problem = "Location is off — set a city in Settings"
            default:
                manager.requestLocation()
            }
        }
    }

    // MARK: Location

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard settings.weatherCity.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        switch manager.authorizationStatus {
        case .authorized, .authorizedAlways: manager.requestLocation()
        case .denied, .restricted: problem = "Location is off — set a city in Settings"
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        let lat = (loc.coordinate.latitude * 100).rounded() / 100
        let lon = (loc.coordinate.longitude * 100).rounded() / 100
        CLGeocoder().reverseGeocodeLocation(loc) { [weak self] marks, _ in
            let place = marks?.first?.locality ?? marks?.first?.name ?? ""
            self?.fetch(latitude: lat, longitude: lon, place: place)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        DispatchQueue.main.async { self.problem = "Couldn't get your location — set a city in Settings" }
    }

    // MARK: Network

    private func lookUp(city: String) {
        var c = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        c.queryItems = [.init(name: "name", value: city), .init(name: "count", value: "1")]
        URLSession.shared.dataTask(with: c.url!) { [weak self] data, _, _ in
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let first = (json["results"] as? [[String: Any]])?.first,
                  let lat = first["latitude"] as? Double, let lon = first["longitude"] as? Double else {
                DispatchQueue.main.async { self?.problem = "Couldn't find \"\(city)\"" }
                return
            }
            self?.fetch(latitude: lat, longitude: lon, place: first["name"] as? String ?? city)
        }.resume()
    }

    var useFahrenheit: Bool {
        switch settings.weatherUnit {
        case "f": true
        case "c": false
        default: Locale.current.measurementSystem == .us
        }
    }

    static func forecastURL(latitude: Double, longitude: Double, fahrenheit: Bool) -> URL {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            .init(name: "latitude", value: String(format: "%.2f", latitude)),
            .init(name: "longitude", value: String(format: "%.2f", longitude)),
            .init(name: "current", value: "temperature_2m,weather_code,is_day"),
            .init(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            .init(name: "forecast_days", value: "1"),
            .init(name: "timezone", value: "auto"),
            .init(name: "temperature_unit", value: fahrenheit ? "fahrenheit" : "celsius"),
        ]
        return c.url!
    }

    private func fetch(latitude: Double, longitude: Double, place: String) {
        let fahrenheit = useFahrenheit
        URLSession.shared.dataTask(with: Self.forecastURL(latitude: latitude, longitude: longitude, fahrenheit: fahrenheit)) { [weak self] data, _, _ in
            let parsed = data.flatMap { Self.parse($0, place: place, fahrenheit: fahrenheit) }
            DispatchQueue.main.async {
                guard let self else { return }
                if let parsed {
                    self.conditions = parsed
                    self.problem = nil
                    self.lastFetch = Date()
                } else if self.conditions == nil {
                    self.problem = "Weather unavailable right now"
                }
            }
        }.resume()
    }

    static func parse(_ data: Data, place: String, fahrenheit: Bool) -> Conditions? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let current = json["current"] as? [String: Any],
              let temp = (current["temperature_2m"] as? NSNumber)?.doubleValue,
              let code = (current["weather_code"] as? NSNumber)?.intValue else { return nil }
        let daily = json["daily"] as? [String: Any]
        let high = ((daily?["temperature_2m_max"] as? [NSNumber])?.first?.doubleValue) ?? temp
        let low = ((daily?["temperature_2m_min"] as? [NSNumber])?.first?.doubleValue) ?? temp
        let isDay = ((current["is_day"] as? NSNumber)?.intValue ?? 1) == 1
        return Conditions(temperature: temp, high: high, low: low, code: code, isDay: isDay,
                          place: place, unit: fahrenheit ? "°F" : "°C")
    }

    /// Snapshot rendering only.
    func preview(_ c: Conditions) { conditions = c }

    // MARK: WMO weather codes

    static func symbol(code: Int, isDay: Bool) -> String {
        switch code {
        case 0: isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: "cloud.fill"
        case 45, 48: "cloud.fog.fill"
        case 51...57: "cloud.drizzle.fill"
        case 61, 63, 66: "cloud.rain.fill"
        case 65, 67: "cloud.heavyrain.fill"
        case 71...77, 85, 86: "cloud.snow.fill"
        case 80...82: isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill"
        case 95...99: "cloud.bolt.rain.fill"
        default: "cloud.fill"
        }
    }

    static func summary(code: Int) -> String {
        switch code {
        case 0: "Clear"
        case 1: "Mostly clear"
        case 2: "Partly cloudy"
        case 3: "Overcast"
        case 45, 48: "Fog"
        case 51...57: "Drizzle"
        case 61, 63: "Rain"
        case 65: "Heavy rain"
        case 66, 67: "Freezing rain"
        case 71...77: "Snow"
        case 80...82: "Showers"
        case 85, 86: "Snow showers"
        case 95...99: "Thunderstorm"
        default: "Cloudy"
        }
    }
}
