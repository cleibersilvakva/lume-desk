import Foundation
import Testing
@testable import LumeDesk

@Suite("Weather Tests")
struct WeatherTests {

    @Test("Open-Meteo fixture produces exact 7 protocol lines including noite and Noite limpa")
    func openMeteoFixtureParsing() throws {
        guard let url = Bundle.module.url(forResource: "openmeteo", withExtension: "json", subdirectory: "Fixtures") else {
            Issue.record("Missing fixture Fixtures/openmeteo.json")
            return
        }
        let data = try Data(contentsOf: url)
        let forecast = try WeatherParser.parse(data)

        // Note banker's rounding (.toNearestOrEven):
        // 22.5 -> 22, 30.5 -> 30, 17.5 -> 18, 21.5 -> 22, 18.5 -> 18
        let expected: [String] = [
            "W\tBRASÍLIA\t22°\tnoite\tNoite limpa\tmáx 30° · mín 18° · chuva 40%",
            "H\t0\t20h\tnoite\t22°",
            "H\t1\t21h\tnoite\t20°",
            "H\t2\t22h\tnublado\t20°",
            "H\t3\t23h\tchuva\t18°",
            "H\t4\t0h\tchuva\t18°",
            "H\t5\t1h\ttempestade\t17°"
        ]

        #expect(forecast.lines == expected)
        #expect(forecast.temperature == 22)
        #expect(forecast.conditionText == "Noite limpa")
    }

    @Test("WMO codes map day and night icons and text accurately")
    func wmoCodeMappings() {
        #expect(WeatherParser.kindAndText(code: 0, isDay: 1) == ("sol", "Céu limpo"))
        #expect(WeatherParser.kindAndText(code: 0, isDay: 0) == ("noite", "Noite limpa"))
        #expect(WeatherParser.kindAndText(code: 2, isDay: 1) == ("parcial", "Parcialmente nublado"))
        #expect(WeatherParser.kindAndText(code: 2, isDay: 0) == ("noite", "Parcialmente nublado"))
        #expect(WeatherParser.kindAndText(code: 63, isDay: 0) == ("chuva", "Chuva"))
        #expect(WeatherParser.kindAndText(code: 99, isDay: 1) == ("tempestade", "Trovoadas com granizo"))
        #expect(WeatherParser.kindAndText(code: 999, isDay: 1) == ("nublado", "Nublado"))
    }
}
