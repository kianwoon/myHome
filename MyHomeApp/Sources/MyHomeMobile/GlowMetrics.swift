import Foundation

extension GlowTheme {
    /// Every size, radius, gap, opacity, blur, shadow, duration and bucket of the Glow look, decoded
    /// from the bundled `GlowTheme.plist` (the mockup's numbers). Foundation only, so a scratch
    /// script can decode the real file.
    struct Metrics: Decodable {
        let screen: Screen
        let halo: Halo
        let header: Header
        let greeting: Greeting
        let allOff: AllOff
        let empty: Empty
        let onNowList: OnNowList
        let hint: Hint
        let scene: Scene
        let tile: Tile
        let tabBar: TabBar
        let colourNames: ColourNames
        let controls: Controls
        let rooms: Rooms
        let light: Light
        let voice: Voice
        let pad: Pad

        struct Screen: Decodable {
            let sidePadding: Double
            let sectionSpacing: Double
            let contentSpacing: Double
            /// Space under the status bar before the header (the mockup's 58 minus the status bar).
            let headerTopPadding: Double
            let stateAnimationSeconds: Double
            let sectionTitleSize: Double
        }

        struct Halo: Decodable {
            let width: Double, height: Double
            let offsetX: Double, offsetY: Double
            let blur: Double, opacity: Double
        }

        struct Header: Decodable {
            let eyebrowSize: Double
            /// In em.
            let eyebrowTracking: Double
            let greetingSize: Double
            let textSpacing: Double
            let summarySize: Double
            let summarySpacing: Double
            let dotSize: Double
            let dotGlowBlur: Double
            let dotGlowOpacity: Double
            let accountsSize: Double
            let accountsGlyph: Double
            let accountsBorder: Double
        }

        /// Hours (0...23) at which each part of the day starts; the evening runs until the morning.
        struct Greeting: Decodable {
            let morningStartHour: Int
            let afternoonStartHour: Int
            let eveningStartHour: Int
        }

        struct AllOff: Decodable {
            let height: Double
            let horizontalPadding: Double
            let textSize: Double
            let glyphSize: Double
            let spacing: Double
            /// Opacity of the pill while nothing is on to turn off.
            let disabledOpacity: Double
        }

        struct Empty: Decodable {
            let height: Double
            let radius: Double
            let textSize: Double
            let lineWidth: Double
            let dash: [Double]
        }

        /// One line of an "On now" list (icon, name, switch), shared by the iPhone list and the iPad card.
        struct OnNowRow: Decodable {
            let rowHeight: Double
            let rowSpacing: Double
            let icon: Double
            let glyph: Double
            let glowBlur: Double
            let glowOpacity: Double
            let nameSize: Double
            let detailSize: Double
            let switchWidth: Double
            let switchHeight: Double
            let knob: Double
            let knobInset: Double
        }

        /// The iPhone's "On now" card: every item that is on, grouped by room (Main.dc.html).
        struct OnNowList: Decodable {
            let radius: Double
            let borderWidth: Double
            let horizontalPadding: Double
            let topPadding: Double
            let bottomPadding: Double
            let groupSize: Double
            let groupTracking: Double
            let groupTopPadding: Double
            let groupBottomPadding: Double
            let row: OnNowRow
        }

        /// The dashed card that stands in for Favorites until something is pinned (its dashes are `empty`'s).
        struct Hint: Decodable {
            let radius: Double
            let horizontalPadding: Double
            let verticalPadding: Double
            let spacing: Double
            let iconSize: Double
            let glyphSize: Double
            let textSize: Double
        }

        struct Scene: Decodable {
            let width: Double, height: Double
            let radius: Double
            let horizontalPadding: Double
            let verticalPadding: Double
            let spacing: Double
            let borderWidth: Double
            let runningBorderWidth: Double
            let iconSize: Double
            let nameSize: Double
            let stripHeight: Double
            let stripSpacing: Double
            let stripRadius: Double
            let stripTopSpacing: Double
            let segmentMinOpacity: Double
            let pillSize: Double
            let pillHorizontalPadding: Double
            let pillVerticalPadding: Double
            let pillRadius: Double
            /// SF Symbol of a scene with no icon of its own, and of the "New scene" card.
            let defaultIcon: String
            let newIcon: String
            /// SF Symbols the scene editor offers.
            let icons: [String]
            let pickerIconSize: Double
            let pickerGlyphSize: Double
        }

        struct Tile: Decodable {
            let columns: Int
            let spacing: Double
            let height: Double
            let radius: Double
            let padding: Double
            let borderWidth: Double
            let iconSize: Double
            let glyphSize: Double
            let badgeSize: Double
            let nameSize: Double
            let stateSize: Double
            let textSpacing: Double
            let litSubtitleOpacity: Double
            let litIconOpacity: Double
            let onIconOpacity: Double
            let trackOpacity: Double
            let fillOpacity: Double
            let barHeight: Double
            let barRadius: Double
            let glowOffsetY: Double
            let glowBlur: Double
            /// Negative pulls the glow in under the tile, as the mockup's CSS spread does.
            let glowSpread: Double
            let glowOpacity: Double
            let gradientCenterX: Double
            let gradientCenterY: Double
            let gradientRadiusX: Double
            let gradientRadiusY: Double
            let gradientMiddle: Double
            let lightMix: Double
            let darkMix: Double
            let pillHeight: Double
            let pillHorizontalPadding: Double
            let pillSize: Double
            let pillGlyphSize: Double
            let pillSpacing: Double
        }

        struct TabBar: Decodable {
            let sideMargin: Double
            let bottomMargin: Double
            let height: Double
            let radius: Double
            let padding: Double
            let itemRadius: Double
            let iconSize: Double
            let labelSize: Double
            let itemSpacing: Double
            let fillOpacity: Double
            let borderOpacity: Double
            let borderWidth: Double
            let selectedOpacity: Double
            let shadowOffsetY: Double
            let shadowBlur: Double
            let shadowOpacity: Double
        }

        /// A bucket of a 0...N scale: the first whose `upTo` is above the value. `name` is a
        /// `Localizable.xcstrings` key.
        struct Bucket: Decodable {
            let upTo: Double
            let name: String
        }

        struct ColourNames: Decodable {
            /// Buckets of the white-temperature percent (0 warm ... 100 cool).
            let whites: [Bucket]
            /// Buckets of the hue in degrees (0..<360).
            let hues: [Bucket]
        }

        /// The controls the Rooms, Light and Voice screens share: the round header button, the
        /// search field, the title and the two-way segmented control.
        struct Controls: Decodable {
            let roundSize: Double
            let roundGlyph: Double
            let roundBorder: Double
            let buttonSpacing: Double
            let disabledOpacity: Double
            let titleSize: Double
            let titleSpacing: Double
            let searchHeight: Double
            let searchRadius: Double
            let searchPadding: Double
            let searchSpacing: Double
            let searchGlyph: Double
            let searchTextSize: Double
            let borderWidth: Double
            let segmentHeight: Double
            let segmentRadius: Double
            let segmentPadding: Double
            let segmentItemRadius: Double
            let segmentTextSize: Double
            let segmentSelectedOpacity: Double
        }

        /// The Rooms tab's cards. `halo*` place the blurred light-colour ellipse inside a card.
        struct Rooms: Decodable {
            let spacing: Double
            let gridTopSpacing: Double
            let cardHeight: Double
            let cardRadius: Double
            let cardPadding: Double
            let borderWidth: Double
            /// Diameter of a device's glyph circle, the glyph inside it, and the most rows of them a card shows.
            let dotSize: Double
            let dotGlyphSize: Double
            let maxDotRows: Int
            let dotSpacing: Double
            let dotsMaxWidth: Double
            let dotGlowBlur: Double
            let nameSize: Double
            /// The "2 lights" line, and how many types it names before "+N more".
            let contentsSize: Double
            let contentsMaxTypes: Int
            let summarySize: Double
            let haloWidth: Double, haloHeight: Double
            let haloOffsetX: Double, haloOffsetY: Double
            let haloBlur: Double
            let haloOpacity: Double
        }

        /// A light colour swatch: hue as a turn (0..<1, the colour wheel's) and saturation 0...1.
        struct ColourSwatch: Decodable {
            /// A `Localizable.xcstrings` key.
            let name: String
            let hue: Double
            let saturation: Double
        }

        /// The light page: halo, header, level, lamp, slider and swatches.
        struct Light: Decodable {
            /// Widest the page's column grows (the mockup's frame), so an iPad sheet keeps its proportions.
            let columnWidth: Double
            let haloSize: Double
            let haloTop: Double
            let haloBlur: Double
            let haloBaseOpacity: Double
            let haloLevelOpacity: Double
            let titleSize: Double
            let backGlyph: Double
            let backFillOpacity: Double
            let levelTopSpacing: Double
            let levelSize: Double
            /// In em.
            let levelTracking: Double
            let nameSize: Double
            /// How far the big level text may shrink to fit a narrow column, as a fraction.
            let levelMinScale: Double
            let lampTopSpacing: Double
            let lampWidth: Double, lampHeight: Double
            let lampRadius: Double
            let lampBorder: Double
            let lampIconSize: Double
            let lampIconBottom: Double
            /// Below this percent the lamp's sun glyph is too low in the fill to sit on it.
            let lampIconMinLevel: Double
            let lampShadowBlur: Double
            let lampShadowOffsetY: Double
            let lampShadowSpread: Double
            /// Opacity of the lamp fill's far end (the mockup's `CC` alpha).
            let lampFillEndOpacity: Double
            let sliderTopSpacing: Double
            let sliderWidth: Double
            let trackHeight: Double
            let trackRadius: Double
            let thumbSize: Double
            let thumbShadowBlur: Double
            let thumbShadowOffsetY: Double
            let thumbShadowOpacity: Double
            let swatchTopSpacing: Double
            let swatchTitleSize: Double
            let swatchRowSpacing: Double
            let swatchSize: Double
            let ringGap: Double
            let ringWidth: Double
            /// Colour-temperature percents (0 warm ... 100 cool) of the white swatches.
            let whiteTemperatures: [Int]
            let colours: [ColourSwatch]
            /// How near the light's value must be to a swatch's for that swatch to show as chosen.
            let temperatureTolerance: Double
            let hueTolerance: Double
            let saturationTolerance: Double
            let fineTopSpacing: Double
            let fineSpacing: Double
            let fineGlyph: Double
            /// Turn of the "Fine tune" chevron when the fold is open.
            let fineOpenDegrees: Double
        }

        /// The Voice tab: bubbles, the orb with its glow, ripples and bars, and the composer.
        struct Voice: Decodable {
            let transcriptTopSpacing: Double
            let bubbleSpacing: Double
            let userMaxWidth: Double
            let replyMaxWidth: Double
            let bubbleHorizontalPadding: Double
            let bubbleVerticalPadding: Double
            let bubbleRadius: Double
            let bubbleTail: Double
            let bubbleBorder: Double
            let textSize: Double
            let detailSize: Double
            let hintSize: Double
            let hintTopPadding: Double
            let orbFrame: Double
            let orbSize: Double
            let orbSpacing: Double
            let orbTopSpacing: Double
            let orbBottomSpacing: Double
            let labelSize: Double
            let glowStartOpacity: Double
            /// Where the glow has faded out, as a fraction of half the frame (the mockup's `transparent 70%`
            /// of a corner-to-centre radius, which is just under half the frame).
            let glowEnd: Double
            let breatheListeningSeconds: Double
            let breatheSpeakingSeconds: Double
            let breatheScale: Double
            let breatheMinOpacity: Double
            let breatheMaxOpacity: Double
            let rippleInset: Double
            let rippleWidth: Double
            let rippleFromScale: Double
            let rippleToScale: Double
            let rippleOpacity: Double
            let rippleSeconds: Double
            let rippleDelay: Double
            let listeningScale: Double
            let sphereCenterX: Double, sphereCenterY: Double
            let sphereMid: Double
            let shadowOffsetY: Double
            let shadowBlur: Double
            let shadowSpread: Double
            let shadowOpacity: Double
            let micGlyph: Double
            let barCount: Int
            let barWidth: Double
            let barHeight: Double
            let barRadius: Double
            let barSpacing: Double
            let barSeconds: Double
            let barDelay: Double
            let barMinScale: Double
            let composerHeight: Double
            let composerRadius: Double
            let composerPadding: Double
            /// Space above and below the text, so a field that grows to several lines keeps air.
            let composerVerticalPadding: Double
            let composerSpacing: Double
            let composerMaxLines: Int
            let sendGlyph: Double
        }

        /// Decodes the plist data; throws the decoder's error naming the missing or wrong key.
        static func decode(plist data: Data) throws -> Metrics {
            try PropertyListDecoder().decode(Metrics.self, from: data)
        }
    }
}
