import XCTest
@testable import DeepCleanCore

/// CPU, nhiệt độ và quạt cho widget trên thanh menu.
final class SensorsTests: XCTestCase {
    func testCPUUsageFromTickDelta() {
        let a = CPUTicks(user: 100, system: 50, idle: 800, nice: 0)
        let b = CPUTicks(user: 160, system: 70, idle: 900, nice: 20)
        // bận 60 + 20 + 20 = 100, rảnh 100
        XCTAssertEqual(CPUTicks.usage(from: a, to: b)!, 0.5, accuracy: 0.0001)
    }

    func testCPUUsageIgnoresCounterResetAndNoChange() {
        let a = CPUTicks(user: 100, system: 50, idle: 800, nice: 0)
        XCTAssertNil(CPUTicks.usage(from: a, to: a))
        XCTAssertNil(CPUTicks.usage(from: a, to: CPUTicks(user: 10, system: 60, idle: 900, nice: 0)))
    }

    func testAppleSiliconTemperatureAveragesCoreSensors() {
        let values = ["Tp09": 60, "Tp2a": 70, "Te05": 50, "TB0T": 35, "TC0P": 99, "Ts0P": 30.0]
        XCTAssertEqual(CPUTemperature.from(values)!, 60, accuracy: 0.0001)
    }

    func testIntelTemperatureFallsBackToKnownKeys() {
        XCTAssertEqual(CPUTemperature.from(["TC0D": 72, "TB0T": 35]), 72)
        XCTAssertEqual(CPUTemperature.from(["TC0P": 65, "TC0D": 72]), 65)
    }

    func testImplausibleTemperaturesAreDropped() {
        XCTAssertNil(CPUTemperature.from(["Tp09": 0, "Te05": -40, "TC0P": 200]))
        XCTAssertEqual(CPUTemperature.from(["Tp09": 0, "Tp0T": 64]), 64)
    }

    func testCoreKeyMatching() {
        XCTAssertTrue(CPUTemperature.isAppleSiliconCoreKey("Tp2a"))
        XCTAssertTrue(CPUTemperature.isAppleSiliconCoreKey("Te0T"))
        XCTAssertFalse(CPUTemperature.isAppleSiliconCoreKey("TPMP"))
        XCTAssertFalse(CPUTemperature.isAppleSiliconCoreKey("Ts0P"))
        XCTAssertFalse(CPUTemperature.isAppleSiliconCoreKey("Tp"))
    }

    func testFanFraction() {
        XCTAssertEqual(Fan(rpm: 3600, min: 1200, max: 7200).fraction, 0.5, accuracy: 0.0001)
        XCTAssertEqual(Fan(rpm: 9000, min: 1200, max: 7200).fraction, 1)
        XCTAssertEqual(Fan(rpm: 1000, min: 0, max: 0).fraction, 0)
    }

    func testSMCDecoding() {
        XCTAssertEqual(SMC.decode(type: "fpe2", bytes: [0x1b, 0x58]), 1750)
        XCTAssertEqual(SMC.decode(type: "sp78", bytes: [0x3e, 0x80]), 62.5)
        XCTAssertEqual(SMC.decode(type: "ui8 ", bytes: [2]), 2)
        XCTAssertEqual(SMC.decode(type: "ui32", bytes: [0, 0, 6, 228]), 1764)
        let f = Float(3449.5).bitPattern
        XCTAssertEqual(SMC.decode(type: "flt ", bytes: [0, 8, 16, 24].map { UInt8((f >> $0) & 0xff) }), 3449.5)
        XCTAssertNil(SMC.decode(type: "ch8*", bytes: [65]))
        XCTAssertEqual(SMC.code("FNum"), 0x464E_756D)
        XCTAssertEqual(SMC.name(0x464E_756D), "FNum")
    }

    func testReaderOnThisMac() {
        let reader = SensorReader()
        _ = reader.read()
        let s = reader.read()
        if let usage = s.cpuUsage { XCTAssertTrue((0...1).contains(usage)) }
        if let t = s.cpuTemperature { XCTAssertTrue((1...130).contains(t)) }
        for fan in s.fans { XCTAssertGreaterThanOrEqual(fan.rpm, 0) }
    }
}
