import Foundation

extension GlowTheme {
    /// Every size, radius, gap, opacity, blur, shadow, duration and bucket of the Glow look, decoded
    /// from the bundled `GlowTheme.plist` (the mockup's numbers). Foundation only, so a scratch
    /// script can decode the real file.
    struct Metrics: Decodable {
        /// The font design of every text: the boards use plain San Francisco (`default`).
        let fontDesign: FontDesign
        let typography: Typography
        let screen: Screen
        let halo: Halo
        let allOff: AllOff
        let hint: Hint
        let wallpaper: Wallpaper
        let wallpaperSheet: WallpaperSheet
        let glass: Glass
        let phone: Phone
        let myRoom: MyRoom
        let typeColour: TypeColour
        let scene: Scene
        let sceneCard: SceneCard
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
        let litBrightness: LitBar
        /// The local-time window of the Day look (`dayStart` / `dayEnd`, "HH:mm"). Absent: the look
        /// keeps following the system appearance.
        let dayHours: [String: String]?

        /// The "Brightness" bar over the lights that are on (docs/lit-lights-brightness/mockup.html);
        /// its other sizes are the tile's.
        struct LitBar: Decodable {
            /// The bar's widest, on the iPad.
            let maxWidth: Double
            /// The slider shares the words' line only when it gets at least this much.
            let sliderMinWidth: Double
            /// Opacity of the slider's track in the primary ink.
            let trackOpacity: Double
            /// SF Symbol beside the words.
            let symbol: String
            /// Tuya product categories that are lights themselves: one with no light switch of its
            /// own is on when its power is.
            let lightCategories: [String]
            /// How long the failure line stays, also when no light is left on.
            let failureShownSeconds: Double
            /// The longest a Bluetooth-only light is waited for to advertise after its last command,
            /// and how often that is looked at.
            let advertWaitSeconds: Double
            let advertPollSeconds: Double
            /// The progress row's distance from the bar's bottom edge, and the room kept for it when
            /// the slider is under the words.
            let progressInset: Double
            let stackedBottomReserve: Double
            /// The shortest a send is shown for, and how long the full row stays after it.
            let progressMinSeconds: Double
            let progressHoldSeconds: Double
        }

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

        /// Dynamic Type (the iPhone / iPad Text Size setting). A configured point size scales like the
        /// text style of the first `textStyles` step whose `upTo` is above it (`Font.TextStyle` names:
        /// caption2 ... largeTitle). `contentCap` is the largest size any screen follows, `gridCap` the
        /// largest a tile / card grid follows, and from `singleColumnFrom` up a grid has one column
        /// (all `DynamicTypeSize` case names).
        struct Typography: Decodable {
            struct Step: Decodable {
                let upTo: Double
                let style: String
            }
            let textStyles: [Step]
            let contentCap: String
            let gridCap: String
            let singleColumnFrom: String
        }

        struct Screen: Decodable {
            let sidePadding: Double
            let sectionSpacing: Double
            let contentSpacing: Double
            /// Space under the status bar before the header (the mockup's 58 minus the status bar).
            let headerTopPadding: Double
            let stateAnimationSeconds: Double
            let sectionTitleSize: Double
            /// Extra room at the end of a scrolling tab screen, so its last row rests clear of the floating tab bar.
            let tabBarClearance: Double
        }

        struct Halo: Decodable {
            let width: Double, height: Double
            let offsetX: Double, offsetY: Double
            let blur: Double, opacity: Double
        }

        struct AllOff: Decodable {
            let height: Double
            let horizontalPadding: Double
            let textSize: Double
            let glyphSize: Double
            let spacing: Double
            /// Opacity of the pill while nothing is on to turn off.
            let disabledOpacity: Double
            /// Tuya product categories that can power another device: switched off after the speakers.
            let plugCategories: [String]
        }

        /// The glass card that stands in for Favorites until something is pinned (docs/ios27-option-a).
        struct Hint: Decodable {
            let radius: Double
            let horizontalPadding: Double
            let verticalPadding: Double
            let spacing: Double
            let glyphSize: Double
            let textSize: Double
        }

        /// Where the four wallpaper colours sit along the gradient (0 top ... 1 bottom): the day board's
        /// stops in light appearance, the night board's in dark. Four values each, top to bottom.
        struct Wallpaper: Decodable {
            let lightStops: [Double]
            let darkStops: [Double]
            /// The user's own photo: the UserDefaults key of the choice, the file name in Application
            /// Support, the longest side and JPEG quality it is stored at, and the dark scrim's opacity.
            let choiceDefaultsKey: String
            let photoFileName: String
            let photoMaxPixels: Int
            let photoJPEGQuality: Double
            let photoScrimOpacity: Double
            /// The scrim by Night: stronger, because the words on night glass are white and a bright
            /// picture leaves them nothing to stand out from.
            let photoNightScrimOpacity: Double
            /// How each choice is stored under that key; an Apple wallpaper is the prefix and its id.
            let dayNightChoice: String
            let photoChoice: String
            let appleChoicePrefix: String
            /// The bundled folder of Apple's wallpapers and the list of them inside it.
            let appleFolder: String
            let appleManifest: String
        }

        /// The Wallpaper sheet (docs/ios27-option-a/WallpaperOptionA.dc.html).
        struct WallpaperSheet: Decodable {
            let sidePadding: Double
            let topPadding: Double
            let contentSpacing: Double
            let titleSize: Double
            let explanationSize: Double
            let explanationOpacity: Double
            let columns: Int
            let gridSpacing: Double
            let previewHeight: Double
            let previewRadius: Double
            let textSpacing: Double
            let nameSize: Double
            let detailSize: Double
            /// The white outline of the chosen preview and its gap, and the check badge on it.
            let outlineWidth: Double
            let outlineGap: Double
            let badgeSize: Double
            let badgeGlyph: Double
            let badgeInset: Double
            let placeholderGlyph: Double
            let dashWidth: Double
            let dashLength: Double
            let dashOpacity: Double
            let shadowOpacity: Double
            let shadowBlur: Double
            let shadowOffsetY: Double
            let doneHeight: Double
            let donePadding: Double
            let doneTextSize: Double
        }

        /// Real iOS 26 glass over the wallpaper: drawn by the system, so only the text on it has numbers here.
        struct Glass: Decodable {
            /// An offline tile: how faint its glass and text are.
            let dimmedOpacity: Double
            /// Secondary white text straight on the wallpaper (a summary under a title).
            let subtextOpacity: Double
            /// Secondary words on glass (a state line, a card's contents): `Color.glassSubtext`.
            let glassSubtextOpacity: Double
            /// Text on the wallpaper itself (the screen title, section and room labels) is shadowed so
            /// it reads over the lighter parts of the day gradient.
            let textShadowOpacity: Double
            let textShadowBlur: Double
            let textShadowOffsetY: Double
        }

        /// "My Room": the Bluetooth listen window and the rule that turns what it heard into a room
        /// (`RoomFinderRule`), and the button's look. `ceilingDbm`: a sample above it is not a reading.
        struct MyRoom: Decodable {
            let scanSeconds: Double
            let marginDb: Double
            let minimumDbm: Double
            let ceilingDbm: Double
            /// How often, and for how long, to wait for the radio to come up (the first run asks
            /// for Bluetooth permission) before saying Bluetooth is not available.
            let radioPollSeconds: Double
            let radioWaitSeconds: Double
            /// How long the "nothing heard" / "Bluetooth off" message stays.
            let noticeSeconds: Double
            let symbol: String
            let glyphSize: Double
            let textSize: Double
            let buttonSpacing: Double
            let horizontalPadding: Double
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
            /// The scene icon picker's grid spacing and the gap above it.
            let spacing: Double
            let stripTopSpacing: Double
            /// SF Symbol of a scene with no icon of its own, and of the "New scene" card.
            let defaultIcon: String
            let newIcon: String
            /// SF Symbols the scene editor offers.
            let icons: [String]
            let pickerIconSize: Double
            let pickerGlyphSize: Double
        }

        /// One scene card of the Scenes tab and the iPad Home (docs/ios27-option-a/ScenesOptionA.dc.html):
        /// the cards' gap and padding, the Run / Stop capsule, and the progress bar of a running scene.
        struct SceneCard: Decodable {
            let spacing: Double
            let padding: Double
            let contentSpacing: Double
            let nameSize: Double
            let detailSize: Double
            let capsuleHeight: Double
            let capsulePadding: Double
            let capsuleTextSize: Double
            let progressHeight: Double
            let progressSpacing: Double
            let progressRadius: Double
            /// The steps still to run, as black at this opacity.
            let progressRestOpacity: Double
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
            /// The glyph of a tile marked Keep on (an SF Symbol name), drawn beside its state words.
            let keepOnSymbol: String
            let keepOnGlyphSize: Double
            /// The path glyphs of the reach lines (SF Symbols): heard over Bluetooth, no signal, and the
            /// cloud; drawn beside a tile's status words and a Connection fact line, at `reachGlyphSize`
            /// on a tile and `reachFactGlyphSize` in the Connection section.
            let bluetoothSymbol: String
            let noSignalSymbol: String
            let cloudSymbol: String
            let reachGlyphSize: Double
            let reachFactGlyphSize: Double
            /// The quiet mark of a tile whose reading is on its way (an SF Symbol, its size and opacity).
            let updatingSymbol: String
            let updatingGlyphSize: Double
            let updatingOpacity: Double
            /// An item that is on: the paper fill's opacity and its soft shadow.
            let onFillOpacity: Double
            let onShadowOffsetY: Double
            let onShadowBlur: Double
            let onShadowOpacity: Double
            /// The light stripe along the leading edge of a tile that is on (the Mac reads the same keys
            /// from MacTheme.plist): width, insets, the leading room every tile keeps for it, its glow by
            /// phase, and Day's thin dark edge.
            let stripeWidth: Double
            let stripeInset: Double
            let stripeVerticalInset: Double
            let stripeGap: Double
            let stripeGlowBlur: Double
            let stripeGlowNightOpacity: Double
            let stripeGlowDayOpacity: Double
            let stripeEdgeDayOpacity: Double
            let stripeEdgeWidth: Double
            let pillHeight: Double
            let pillHorizontalPadding: Double
            let pillSize: Double
            let pillGlyphSize: Double
            let pillSpacing: Double
            /// How long a touch on a tile is held before it opens the item's control card.
            let longPressSeconds: Double
            /// The control card's big power button and its glyph, and the card's icon.
            let cardPowerSize: Double
            let cardPowerGlyph: Double
            let cardIconSize: Double
            /// The most datapoint rows a device's card shows before "All controls".
            let cardControlLimit: Int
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
            /// Opacity of placeholder text in glass fields, over the primary colour: the system
            /// placeholder colour is too faint on light glass over the day wallpaper.
            let placeholderOpacity: Double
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
            /// A type card's one icon: the circle and the glyph inside it.
            let typeIconSize: Double
            let typeGlyphSize: Double
            /// The circle of a type with nothing on: the primary colour at this opacity.
            let offFillOpacity: Double
            let nameSize: Double
            /// The "2 lights" line, and how many types it names before "N more".
            let contentsSize: Double
            let contentsMaxTypes: Int
            let summarySize: Double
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
            /// "Identify": how many times the light switches away from its power and back, and the
            /// seconds it holds each way.
            let identifyPulses: Int
            let identifyPulseSeconds: Double
        }

        /// The Voice tab: bubbles, the tiles under a reply, and the composer with its mic.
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
            /// The round mic button beside the field, and how much it swells while listening.
            let micSize: Double
            let micGlyph: Double
            let listeningScale: Double
            /// The tiles under a reply: their width, and how many at most.
            let tileWidth: Double
            let maxTiles: Int
            let composerBottomPadding: Double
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
