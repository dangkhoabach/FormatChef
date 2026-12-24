import Testing
@testable import FormatChefCore

struct TimecodeTests {
    @Test(arguments: [(0.0, "00:00.00"), (72.4, "01:12.40"), (3760, "1:02:40.00"), (59.996, "01:00.00"), (-3, "00:00.00")])
    func writes(_ seconds: Double, _ text: String) { #expect(Timecode.text(seconds) == text) }

    @Test func aRoughOneIsCutOff() {
        #expect(Timecode.text(59.99, isRough: true) == "00:59" && Timecode.text(3661, isRough: true) == "1:01:01")
    }

    @Test(arguments: [("90", 90.0), ("1:30", 90), ("1:02:40,5", 3760.5), (" 01:12.40 ", 72.4), ("0", 0)])
    func reads(_ text: String, _ seconds: Double) { #expect(Timecode.seconds(text) == seconds) }

    @Test(arguments: ["", "a", "1:", ":30", "1:75", "1.5:20", "1:2:3:4", "-3", "1..2", "٣"])
    func refuses(_ text: String) { #expect(Timecode.seconds(text) == nil) }
}
