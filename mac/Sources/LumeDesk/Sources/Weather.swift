import Foundation

public struct WeatherForecast: Equatable {
    public let lines: [String]
    public let temperature: Int
    public let conditionText: String
    public let fetchedAt: Date

    public var menuSummary: String {
        let hhmm = Clock.hhmm(for: fetchedAt)
        return "Tempo: \(temperature)° \(conditionText) (\(hhmm))"
    }

    public var logSummary: String {
        guard let first = lines.first else { return "" }
        let parts = first.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return first }
        return parts[2].replacingOccurrences(of: "\t", with: " | ")
    }
}

public enum WeatherParser {
    public static let city = "BRASÍLIA"
    public static let forecastURL = URL(
        string: "https://api.open-meteo.com/v1/forecast?latitude=-15.79&longitude=-47.88&current=temperature_2m,weather_code,is_day&hourly=temperature_2m,weather_code,is_day&daily=temperature_2m_max,temperature_2m_min,precipitation_probability_max&timezone=America%2FSao_Paulo&forecast_days=2"
    )!

    private struct Response: Decodable {
        struct Current: Decodable {
            let time: String
            let temperature_2m: Double
            let weather_code: Int
            let is_day: Int
        }
        struct Hourly: Decodable {
            let time: [String]
            let temperature_2m: [Double]
            let weather_code: [Int]
            let is_day: [Int]
        }
        struct Daily: Decodable {
            let temperature_2m_max: [Double]
            let temperature_2m_min: [Double]
            let precipitation_probability_max: [Int]
        }

        let current: Current
        let hourly: Hourly
        let daily: Daily
    }

    public enum ParseError: Error, LocalizedError {
        case invalidTimestamp(String)
        case insufficientData

        public var errorDescription: String? {
            switch self {
            case .invalidTimestamp(let s): return "horário inválido: \(s)"
            case .insufficientData: return "resposta incompleta do Open-Meteo"
            }
        }
    }

    public static func kindAndText(code: Int, isDay: Int) -> (kind: String, text: String) {
        let base: (String, String)
        switch code {
        case 0: base = ("sol", "Céu limpo")
        case 1: base = ("parcial", "Poucas nuvens")
        case 2: base = ("parcial", "Parcialmente nublado")
        case 3: base = ("nublado", "Nublado")
        case 45, 48: base = ("nublado", "Neblina")
        case 51: base = ("chuva", "Garoa fraca")
        case 53: base = ("chuva", "Garoa")
        case 55: base = ("chuva", "Garoa forte")
        case 56, 57: base = ("chuva", "Garoa congelante")
        case 61: base = ("chuva", "Chuva fraca")
        case 63: base = ("chuva", "Chuva")
        case 65: base = ("chuva", "Chuva forte")
        case 66, 67: base = ("chuva", "Chuva congelante")
        case 71: base = ("neve", "Neve fraca")
        case 73: base = ("neve", "Neve")
        case 75: base = ("neve", "Neve forte")
        case 77: base = ("neve", "Granizo fino")
        case 80, 81: base = ("chuva", "Pancadas de chuva")
        case 82: base = ("chuva", "Pancadas fortes")
        case 85, 86: base = ("neve", "Pancadas de neve")
        case 95: base = ("tempestade", "Trovoadas")
        case 96, 99: base = ("tempestade", "Trovoadas com granizo")
        default: base = ("nublado", "Nublado")
        }

        var kind = base.0
        var text = base.1
        if isDay == 0 && (kind == "sol" || kind == "parcial") {
            kind = "noite"
            if code == 0 {
                text = "Noite limpa"
            }
        }
        return (kind, text)
    }

    /// Parses Open-Meteo JSON into 1 `W` line and 6 `H` lines matching `host/weather.py`.
    public static func parse(_ data: Data, fetchedAt: Date = Date()) throws -> WeatherForecast {
        let resp = try JSONDecoder().decode(Response.self, from: data)
        guard let maxT = resp.daily.temperature_2m_max.first,
              let minT = resp.daily.temperature_2m_min.first,
              let rainProb = resp.daily.precipitation_probability_max.first else {
            throw ParseError.insufficientData
        }

        let (curKind, curText) = kindAndText(code: resp.current.weather_code, isDay: resp.current.is_day)
        let curTemp = bankerRound(resp.current.temperature_2m)
        let detail = "máx \(bankerRound(maxT))° · mín \(bankerRound(minT))° · chuva \(rainProb)%"

        var lines: [String] = [
            Messages.weather(city: city, temp: curTemp, kind: curKind, condition: curText, detail: detail)
        ]

        let tz = TimeZone(identifier: "America/Sao_Paulo") ?? TimeZone(secondsFromGMT: -3 * 3600)!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz

        guard let curDate = parseLocalISO(resp.current.time, timeZone: tz) else {
            throw ParseError.invalidTimestamp(resp.current.time)
        }
        var curHourComps = cal.dateComponents([.year, .month, .day, .hour], from: curDate)
        curHourComps.minute = 0
        curHourComps.second = 0
        guard let curHourFloor = cal.date(from: curHourComps) else {
            throw ParseError.invalidTimestamp(resp.current.time)
        }

        let hourlyCount = min(
            resp.hourly.time.count,
            min(resp.hourly.temperature_2m.count, min(resp.hourly.weather_code.count, resp.hourly.is_day.count))
        )

        var parsedTimes: [Date] = []
        parsedTimes.reserveCapacity(hourlyCount)
        for i in 0..<hourlyCount {
            guard let d = parseLocalISO(resp.hourly.time[i], timeZone: tz) else {
                throw ParseError.invalidTimestamp(resp.hourly.time[i])
            }
            parsedTimes.append(d)
        }

        guard let startIdx = parsedTimes.firstIndex(where: { $0 > curHourFloor }),
              startIdx + 6 <= hourlyCount else {
            throw ParseError.insufficientData
        }

        for col in 0..<6 {
            let idx = startIdx + col
            let hour = cal.component(.hour, from: parsedTimes[idx])
            let (hKind, _) = kindAndText(code: resp.hourly.weather_code[idx], isDay: resp.hourly.is_day[idx])
            let hTemp = bankerRound(resp.hourly.temperature_2m[idx])
            lines.append(Messages.hourly(index: col, hour: hour, kind: hKind, temp: hTemp))
        }

        return WeatherForecast(
            lines: lines,
            temperature: curTemp,
            conditionText: curText,
            fetchedAt: fetchedAt
        )
    }

    private static func bankerRound(_ value: Double) -> Int {
        Int(value.rounded(.toNearestOrEven))
    }

    private static func parseLocalISO(_ raw: String, timeZone: TimeZone) -> Date? {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = timeZone
        df.dateFormat = "yyyy-MM-dd'T'HH:mm"
        if let d = df.date(from: raw) {
            return d
        }
        df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return df.date(from: raw)
    }
}

/// Fetches Open-Meteo every 30 min (5 min after failure), keeping the last successful forecast.
public final class WeatherClient {
    private static let refreshInterval: TimeInterval = 30 * 60
    private static let retryInterval: TimeInterval = 5 * 60

    private let session: URLSession
    private let queue = DispatchQueue(label: "com.lumedesk.mac.weather", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var isRunning = false

    public private(set) var latestForecast: WeatherForecast?

    /// Invoked on the main thread when a fresh forecast arrives.
    public var onForecast: ((WeatherForecast) -> Void)?

    public init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 15
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        stop()
    }

    public func start() {
        queue.async { [weak self] in
            guard let self, !self.isRunning else { return }
            self.isRunning = true
            self.fetchNow()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isRunning = false
            self.timer?.cancel()
            self.timer = nil
        }
    }

    private func scheduleNext(after interval: TimeInterval) {
        guard isRunning else { return }
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + interval)
        t.setEventHandler { [weak self] in
            self?.fetchNow()
        }
        t.resume()
        timer = t
    }

    private func fetchNow() {
        guard isRunning else { return }
        let task = session.dataTask(with: WeatherParser.forecastURL) { [weak self] data, response, error in
            guard let self else { return }
            self.queue.async {
                guard self.isRunning else { return }
                if let error {
                    Log.shared.warning("tempo: falhou: \(error.localizedDescription)", category: "weather")
                    self.scheduleNext(after: Self.retryInterval)
                    return
                }
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    Log.shared.warning("tempo: falhou: HTTP \(http.statusCode)", category: "weather")
                    self.scheduleNext(after: Self.retryInterval)
                    return
                }
                guard let data else {
                    Log.shared.warning("tempo: falhou: resposta vazia", category: "weather")
                    self.scheduleNext(after: Self.retryInterval)
                    return
                }
                do {
                    let forecast = try WeatherParser.parse(data)
                    Log.shared.info("tempo: \(forecast.logSummary)", category: "weather")
                    DispatchQueue.main.async {
                        self.latestForecast = forecast
                        self.onForecast?(forecast)
                    }
                    self.scheduleNext(after: Self.refreshInterval)
                } catch {
                    Log.shared.warning("tempo: falhou: \(error.localizedDescription)", category: "weather")
                    self.scheduleNext(after: Self.retryInterval)
                }
            }
        }
        task.resume()
    }
}
