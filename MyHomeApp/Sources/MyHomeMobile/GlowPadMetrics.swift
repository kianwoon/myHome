import Foundation

extension GlowTheme.Metrics {
    /// The iPad layout's numbers (docs/glow-mockup/iPadHome.dc.html, a 1180 x 820 frame): the sidebar,
    /// the Home columns and the panels. The iPhone's numbers stay in the other sections of the file.
    struct Pad: Decodable {
        let sidebar: Sidebar
        let home: Home
        let halo: GlowTheme.Metrics.Halo
        let scenes: Scenes
        let rooms: Rooms
        let onNow: OnNow
        let voice: Voice

        /// The sidebar: brand, section rows, the room list and the Accounts button.
        struct Sidebar: Decodable {
            let width: Double
            let topPadding: Double
            let horizontalPadding: Double
            let bottomPadding: Double
            let spacing: Double
            /// Opacity of the white dot of a room with nothing on, on the sidebar's glass.
            let idleDotOpacity: Double
            let brandSpacing: Double
            let brandHorizontalPadding: Double
            let brandBottomPadding: Double
            let brandTile: Double
            let brandRadius: Double
            let brandGlyph: Double
            let brandSize: Double
            let navSpacing: Double
            let rowHeight: Double
            let rowRadius: Double
            let rowHorizontalPadding: Double
            let rowSpacing: Double
            let rowGlyph: Double
            let rowSize: Double
            let selectedOpacity: Double
            let roomsTopSpacing: Double
            let roomsHorizontalPadding: Double
            let roomsBottomSpacing: Double
            let roomsTitleSize: Double
            /// In em.
            let roomsTitleTracking: Double
            let roomHeight: Double
            let roomRadius: Double
            let roomNameSize: Double
            let roomCountSize: Double
            let roomDot: Double
            let roomDotGlowBlur: Double
            let accountsHeight: Double
            let accountsRadius: Double
            let accountsPadding: Double
            let accountsSpacing: Double
            let accountsAvatar: Double
            let accountsGlyph: Double
            let accountsSize: Double
        }

        /// The Home screen's frame: padding, the two columns and the header.
        struct Home: Decodable {
            let topPadding: Double
            let horizontalPadding: Double
            let bottomPadding: Double
            let columnSpacing: Double
            let sectionSpacing: Double
            let contentSpacing: Double
            let greetingSize: Double
            let summarySize: Double
            let textSpacing: Double
            let sectionTitleSize: Double
            let asideWidth: Double
            let asideSpacing: Double
            /// Below this width of the content column the aside drops under the sections.
            let stackBelowWidth: Double
        }

        struct Scenes: Decodable {
            let columns: Int
            let spacing: Double
            let height: Double
        }

        /// The room cards of Home: the card, its light-colour halo and the device rows inside it.
        struct Rooms: Decodable {
            let columns: Int
            let spacing: Double
            let radius: Double
            let padding: Double
            let contentSpacing: Double
            let nameSize: Double
            /// The "2 lights" line under the name, and how many types it names before "+N more".
            let contentsSize: Double
            let contentsMaxTypes: Int
            let summarySize: Double
            let borderWidth: Double
            let haloWidth: Double, haloHeight: Double
            let haloOffsetX: Double, haloOffsetY: Double
            let haloBlur: Double
            let haloOpacity: Double
            let rowSpacing: Double
            let rowHeight: Double
            let rowRadius: Double
            let rowHorizontalPadding: Double
            let rowContentSpacing: Double
            let rowDot: Double
            /// The type-coloured icon at the start of a device row, and the width it is laid out in.
            let rowGlyph: Double
            let rowNameSize: Double
            let rowStateSize: Double
            let rowStateOpacity: Double
            let rowDotOpacity: Double
            /// A lit row: a white highlight (opacity) fading into the light's colour at `litStop`, along
            /// a CSS angle in degrees.
            let litHighlightOpacity: Double
            let litStop: Double
            let litAngle: Double
        }

        /// The "On now" list card.
        struct OnNow: Decodable {
            let radius: Double
            let padding: Double
            let spacing: Double
            let titleBottomSpacing: Double
            let pillHeight: Double
            let pillHorizontalPadding: Double
            let pillSize: Double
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

            /// The numbers of one line, in the shape the shared row takes.
            var row: GlowTheme.Metrics.OnNowRow {
                GlowTheme.Metrics.OnNowRow(rowHeight: rowHeight, rowSpacing: rowSpacing, icon: icon, glyph: glyph,
                                           glowBlur: glowBlur, glowOpacity: glowOpacity, nameSize: nameSize,
                                           detailSize: detailSize, switchWidth: switchWidth, switchHeight: switchHeight,
                                           knob: knob, knobInset: knobInset)
            }
        }

        /// The Voice card under "On now".
        struct Voice: Decodable {
            let radius: Double
            let padding: Double
            let spacing: Double
            let orb: Double
            let glyph: Double
            let titleSize: Double
            let shadowOffsetY: Double
            let shadowBlur: Double
            let shadowSpread: Double
            let shadowOpacity: Double
        }
    }
}
