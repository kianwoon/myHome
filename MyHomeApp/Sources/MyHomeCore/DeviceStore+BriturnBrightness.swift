// Displayed Briturn brightness, consistent across transports. An OFF light's
// channel bytes depend on where the reading came from: the cloud frame of an
// off light can carry zeroed (or white-only) channels, while a Bluetooth
// power-only update keeps the last colour bytes. Deriving brightness from the
// raw channels made one off light show 0 and its group mate 57. While off,
// every card shows the last brightness the light had while ON instead.

import Foundation

extension DeviceStore.BriturnState {
    /// Brightness percent the channels encode, regardless of power: the peak
    /// colour channel, or the combined white level when rgb is all zero.
    /// For an ON light this equals the cards' original derivation.
    public var channelBrightnessPercent: Double {
        let peak = max(r, g, b)
        let level = peak > 0 ? peak : whiteLevel
        return Double(level) * Double(DeviceStore.briturnPercentMax) / Double(DeviceStore.briturnChannelMax)
    }
}

extension DeviceStore {
    /// Brightness percent a card should show: live channels while ON; while
    /// OFF the last ON level (falling back to the channels when never seen on).
    /// An ON light with every channel zero reported its power alone (a Bluetooth
    /// advert): its last ON level, or nil when it never reported one, not 0.
    public func briturnDisplayBrightness(_ id: String) -> Double? {
        guard let state = briturnStatus[id] else { return nil }
        if state.on {
            let level = state.channelBrightnessPercent
            return level > 0 ? level : lastOnBrightness[id]
        }
        return lastOnBrightness[id] ?? state.channelBrightnessPercent
    }

    /// What a details panel mirrors for `ids`. `source` is the light whose colour it shows: a
    /// colour before a white, and among those a lit light that reports its level first. `level` is
    /// the brightness to show and send, from the lit lights while any is on; nil when none of them
    /// has a known one, so no 0 is made up from a reading that carried power alone.
    public func briturnPanelReading(_ ids: [String]) -> (source: BriturnState?, coloured: Bool, level: Double?) {
        let states = ids.compactMap { id in briturnStatus[id].map { (id: id, state: $0) } }
        func preferred(_ matches: [(id: String, state: BriturnState)]) -> (id: String, state: BriturnState)? {
            matches.first { $0.state.on && $0.state.channelBrightnessPercent > 0 } ?? matches.first
        }
        let coloured = preferred(states.filter { $0.state.r > 0 || $0.state.g > 0 || $0.state.b > 0 })
        let source = coloured ?? preferred(states.filter { $0.state.isWhiteMode || $0.state.w > 0 })
        let lit = states.filter { $0.state.on }
        let pool = (lit.isEmpty ? states : lit).map(\.id)
        let ordered = pool.filter { $0 == source?.id } + pool.filter { $0 != source?.id }
        let level = ordered.lazy.compactMap { self.briturnDisplayBrightness($0) }.first { $0 > 0 }
        return (source?.state, coloured != nil, level)
    }

    /// Records each ON light's non-zero level; called on every status change.
    func rememberOnBrightness() {
        for (id, state) in briturnStatus where state.on {
            let level = state.channelBrightnessPercent
            if level > 0, lastOnBrightness[id] != level { lastOnBrightness[id] = level }
        }
    }
}
