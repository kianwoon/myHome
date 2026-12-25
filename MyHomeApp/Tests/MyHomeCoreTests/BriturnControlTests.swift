import HomeReach
import XCTest
@testable import BriturnCloud

final class BriturnControlTests: XCTestCase {
    private func state(r: Int = 0, g: Int = 0, b: Int = 0, w: Int = 0, cool: Int = 0) -> BriturnState {
        BriturnState(on: true, rawPower: 0x23, mode: 0x61, r: r, g: g, b: b, w: w, cool: cool, firmware: 10)
    }

    func testRangesMatchPacketClamp() throws {
        XCTAssertEqual(BriturnControlRange.percent, 0...100)
        let packets = try BriturnCloudPackets.commands(state: state(w: 10), functions: ["CCT"], on: nil,
                                                       color: nil, brightness: 500, white: true, cct: -5)
        // 0x3B 0xB1 0 0 0 cct level ...
        XCTAssertEqual(packets[0][5], UInt8(BriturnControlRange.cct.lowerBound))
        XCTAssertEqual(packets[0][6], UInt8(BriturnControlRange.percent.upperBound))
    }

    func testBrightnessPercentFromPeakChannelOrWhite() {
        XCTAssertEqual(state(r: 255, g: 10).brightnessPercent, 100)
        XCTAssertEqual(state(r: 0, g: 128).brightnessPercent, 50)
        XCTAssertEqual(state(w: 100, cool: 28).brightnessPercent, 50)
        XCTAssertNil(state().brightnessPercent, "power alone was reported, not a level of 0%")
    }

    /// Live 2026-12-25: a study light off the network was heard over Bluetooth, which carries its
    /// power alone, next to three lights at 80%.
    func testLightWithoutALevelDoesNotLowerTheBarAverage() {
        let states = [state(r: 204), state(w: 204), state(cool: 204), state()]
        let bar = LitBrightness(states.enumerated().map { index, state in
            LitLight(id: "\(index)", isOn: state.on, percent: state.brightnessPercent)
        })
        XCTAssertEqual(bar?.average, 80)
        XCTAssertEqual(bar?.ids.count, 4, "it is still on, so the bar still sets it")
    }

    func testCCTFromWarmAndCoolChannels() {
        XCTAssertNil(state().cctPercent)
        XCTAssertEqual(state(w: 200).cctPercent, 0)
        XCTAssertEqual(state(cool: 200).cctPercent, 100)
        XCTAssertEqual(state(w: 100, cool: 100).cctPercent, 50)
    }

    func testHueSaturationToRGBPrimariesAndCentre() {
        XCTAssertTrue(BriturnColour.rgb(hue: 0, saturation: 1) == (255, 0, 0))
        XCTAssertTrue(BriturnColour.rgb(hue: 1.0 / 3, saturation: 1) == (0, 255, 0))
        XCTAssertTrue(BriturnColour.rgb(hue: 2.0 / 3, saturation: 1) == (0, 0, 255))
        XCTAssertTrue(BriturnColour.rgb(hue: 0.25, saturation: 0) == (255, 255, 255))
        XCTAssertTrue(BriturnColour.rgb(hue: 1.0, saturation: 1) == (255, 0, 0))
    }

    func testRGBRoundTripsThroughHueSaturation() {
        for rgb in [(255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 128, 0), (40, 255, 200), (255, 255, 0)] {
            let hs = BriturnColour.hueSaturation(red: rgb.0, green: rgb.1, blue: rgb.2)
            let back = BriturnColour.rgb(hue: hs.hue, saturation: hs.saturation)
            XCTAssertTrue(abs(back.red - rgb.0) <= 1 && abs(back.green - rgb.1) <= 1 && abs(back.blue - rgb.2) <= 1,
                          "\(rgb) -> \(back)")
        }
        let grey = BriturnColour.hueSaturation(red: 90, green: 90, blue: 90)
        XCTAssertEqual(grey.saturation, 0)
    }

    func testTouchPointToHueSaturation() {
        // Right of centre: hue 0 (red); below centre: a quarter turn clockwise.
        let right = BriturnColour.hueSaturation(dx: 50, dy: 0, radius: 100)
        XCTAssertEqual(right.hue, 0, accuracy: 1e-9)
        XCTAssertEqual(right.saturation, 0.5, accuracy: 1e-9)
        XCTAssertEqual(BriturnColour.hueSaturation(dx: 0, dy: 80, radius: 100).hue, 0.25, accuracy: 1e-9)
        XCTAssertEqual(BriturnColour.hueSaturation(dx: -300, dy: 0, radius: 100).saturation, 1)
        XCTAssertEqual(BriturnColour.hueSaturation(dx: 0, dy: -10, radius: 100).hue, 0.75, accuracy: 1e-9)
    }
}
