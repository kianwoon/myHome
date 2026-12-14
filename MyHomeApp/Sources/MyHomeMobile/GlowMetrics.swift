import Foundation

extension GlowTheme {
    /// Every size, radius, gap, opacity, blur, shadow, duration and bucket of the Glow look, decoded
    /// from the bundled `GlowTheme.plist` (the mockup's numbers). Foundation only, so a scratch
    /// script can decode the real file.
    struct Metrics: Decodable {
        /// The font design of every text: the boards use plain San Francisco (`default`).
        let fontDesign: FontDesign
        let screen: Screen
        let halo: Halo
        let header: Header
        let greeting: Greeting
        let allOff: AllOff
        let hint: Hint
        let wallpaper: Wallpaper
        let glass: Glass
        let phone: Phone
        let typeColour: TypeColour
        let scene: Scene
        let tile: Tile
        let tabBar: TabBar
        let colourNames: ColourNames
        let controls: Controls
        let rooms: Rooms
        let light: Light
        let voice: Voice
        let pad: Pad
        let detail: Detail
        let accounts: Accounts

        /// The accounts / welcome screen on the wallpaper: a glass card per service, its icon in a
        /// near-white circle in the colour of a `typeColours` type (`*ColourType` names that type; a
        /// type with no colour takes the theme's fallback).
        struct Accounts: Decodable {
            let spacing: Double
            let cardSpacing: Double
            let iconSize: Double
            let glyphSize: Double
            let buttonHeight: Double
            let buttonTextSize: Double
            let titleTopPadding: Double
            let tuyaColourType: String
            let briturnColourType: String
        }

        /// A system font design by name; any other value fails the decode, naming the key.
        enum FontDesign: String, Decodable {
            case `default`, rounded, serif, monospaced
        }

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
            let summarySpacing: Double
            let dotSize: Double
            let dotGlowBlur: Double
            let dotGlowOpacity: Double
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

        /// One line of the iPad's "On now" card (icon, name, switch).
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

        /// The glass card that stands in for Favorites until something is pinned
        /// (docs/ios27-option-a). Its text is white at `Glass.subtextOpacity`.
        struct Hint: Decodable {
            let radius: Double
            let horizontalPadding: Double
            let verticalPadding: Double
            let spacing: Double
            let glyphSize: Double
            let textSize: Double
            let textOpacity: Double
        }

        /// Where the four wallpaper colours sit along the gradient (0 top ... 1 bottom): the day board's
        /// stops in light appearance, the night board's in dark. Four values each, top to bottom.
        struct Wallpaper: Decodable {
            let lightStops: [Double]
            let darkStops: [Double]
        }

        /// Real iOS 26 glass over the wallpaper: the tint's strength and the opacities of white on it.
        struct Glass: Decodable {
            /// Opacity of `Token.glassTint` in the glass, so white text reads over the light wallpaper.
            let tintOpacity: Double
            /// An offline tile: how faint its glass and text are.
            let dimmedOpacity: Double
            /// Secondary white text and glyphs on glass or the wallpaper (a state line, a summary).
            let subtextOpacity: Double
            /// Text on the wallpaper itself (the screen title, section and room labels) is shadowed so
            /// it reads over the lighter parts of the day gradient.
            let textShadowOpacity: Double
            let textShadowBlur: Double
            let textShadowOffsetY: Double
        }

        /// The iPhone Home screen (docs/ios27-option-a/HomeOptionA.dc.html), a 390 x 844 frame.
        struct Phone: Decodable {
            let titleSize: Double
            let summarySize: Double
            let summaryOpacity: Double
            let summarySpacing: Double
            let sectionTitleSize: Double
            let roomLabelSize: Double
            /// Space above a room label inside "On now" (on top of the section's own spacing).
            let roomLabelTopPadding: Double
            let roomLabelLeadingPadding: Double
            let sectionSpacing: Double
            let contentSpacing: Double
            /// The top-right glass capsule that holds "New scene" and "Accounts".
            let capsuleHeight: Double
            let capsuleButton: Double
            let capsulePadding: Double
            let capsuleGlyph: Double
            let capsuleTopPadding: Double
            /// How far the title block is pulled up under the capsule.
            let titleOverlap: Double
            /// A scene tile's translucent glyph circle.
            let sceneCircle: Double
            let sceneCircleOpacity: Double
            let sceneGlyph: Double
            /// SF Symbol of the Favorites hint card.
            let hintIcon: String
        }

        /// Icon colours of an item that is on: configured type colours name a system colour; one
        /// that is missing or unknown takes `fallbackName`. A light colour too pale for the white
        /// tile is darkened (hue kept) in `darkenStep` fractions toward black until its contrast
        /// against the tile reaches `minContrast`.
        struct TypeColour: Decodable {
            let fallbackName: String
            let minContrast: Double
            let darkenStep: Double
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
            /// A tile is at least this tall and grows with its name (up to `nameLines` lines).
            let minHeight: Double
            let radius: Double
            let horizontalPadding: Double
            let verticalPadding: Double
            /// Between the icon and the words.
            let contentSpacing: Double
            let iconSize: Double
            let glyphSize: Double
            let nameSize: Double
            let nameLines: Int
            let stateSize: Double
            /// An item that is on: the paper fill's opacity and its soft shadow.
            let onFillOpacity: Double
            let onShadowOffsetY: Double
            let onShadowBlur: Double
            let onShadowOpacity: Double
            let pillHeight: Double
            let pillHorizontalPadding: Double
            let pillSize: Double
            let pillGlyphSize: Double
            let pillSpacing: Double
        }

        /// The system tab bar: only its selected-item colour (a system colour name, `GlowTheme.systemColour`).
        struct TabBar: Decodable {
            let accentName: String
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
            /// The glass segmented control: its inset and type size (the chosen segment is near-white, as a lit tile).
            let glassSegmentPadding: Double
            let glassSegmentTextSize: Double
            /// Space above the Rooms title, pulled up under the add button.
            let titleOverlap: Double
        }

        /// The Rooms tab's glass cards (docs/ios27-option-a/RoomsOptionA.dc.html).
        struct Rooms: Decodable {
            let spacing: Double
            let gridTopSpacing: Double
            /// A card is at least this tall and grows with its text.
            let cardHeight: Double
            let cardRadius: Double
            let cardPadding: Double
            /// Space between the glyph row and the words.
            let cardSpacing: Double
            /// Diameter of an on device's glyph circle and the glyph inside it, and the gap between circles (one row).
            let dotSize: Double
            let dotGlyphSize: Double
            let dotSpacing: Double
            let nameSize: Double
            /// The "2 lights" line (white at `contentsOpacity`), and how many types it names before "N more".
            let contentsSize: Double
            let contentsOpacity: Double
            let contentsMaxTypes: Int
            let summarySize: Double
            /// "All off" is white at this opacity; "N on" is plain white.
            let idleOpacity: Double
            let contentsTopPadding: Double
        }

        /// A pushed screen with a glass back button, a large title and a summary (a room, a type):
        /// docs/ios27-option-a/StudyRoomOptionA.dc.html.
        struct Detail: Decodable {
            let spacing: Double
            /// How far the title block is pulled up under the button row.
            let titleOverlap: Double
            let capsuleHeight: Double
            let capsuleHorizontalPadding: Double
            let capsuleTextSize: Double
            let capsuleGlyphSize: Double
            let capsuleSpacing: Double
            let backSymbol: String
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
