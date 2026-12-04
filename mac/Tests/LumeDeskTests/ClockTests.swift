import Foundation
import Testing
@testable import LumeDesk

@Suite("Clock Tests")
struct ClockTests {

    @Test("Fixed date Wednesday 2 Dec 2026 09:05 matches spec vector")
    func fixedWednesdayVector() {
        let tz = TimeZone(identifier: "America/Sao_Paulo")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let date = cal.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 9, minute: 5))!

        let line = Clock.line(for: date, timeZone: tz)
        #expect(line == "T\t09:05\tqua, 2 dez\tTer 1|Qua 2|Qui 3")
        #expect(LineCodec.crc8(line.utf8) == 0x9a)
    }

    @Test("Month and year rollover 1 Jan 2027 Friday matches spec vector")
    func yearRolloverVector() {
        let tz = TimeZone(identifier: "America/Sao_Paulo")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let date = cal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 0, minute: 0))!

        let line = Clock.line(for: date, timeZone: tz)
        #expect(line == "T\t00:00\tsex, 1 jan\tQui 31|Sex 1|Sáb 2")
    }
}
