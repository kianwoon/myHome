import Foundation

extension GlowTheme.Metrics {
    /// The iPad layout's numbers (docs/ios27-option-a/iPadHomeOptionA.dc.html): the sidebar, the Home
    /// columns and the voice card. The iPhone's numbers stay in the other sections of the file.
    struct Pad: Decodable {
        let sidebar: Sidebar
        let home: Home
        let halo: GlowTheme.Metrics.Halo
        let voice: Voice

        /// The sidebar: brand, section rows, the room list and the Accounts button.
        struct Sidebar: Decodable {
            let width: Double
            let topPadding: Double
            let horizontalPadding: Double
            let bottomPadding: Double
            let spacing: Double
            /// Opacity of the dot of a room with nothing on, on the sidebar's glass.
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
            let titleSize: Double
            let summarySize: Double
            let textSpacing: Double
            let sectionTitleSize: Double
            let asideWidth: Double
            /// Below this width of the content column the aside drops under the sections.
            let stackBelowWidth: Double
            /// Columns of the "On Now" tiles and of the room cards.
            let onNowColumns: Int
            let roomColumns: Int
        }

        /// The "Hold to talk" card: a glass card with a near-white circle holding the mic.
        struct Voice: Decodable {
            let radius: Double
            let padding: Double
            let spacing: Double
            let circle: Double
            let glyph: Double
            let titleSize: Double
            /// The spoken reply (or problem) under the title: its size, how many lines, the gap above it.
            let replySize: Double
            let replyLines: Int
            let textSpacing: Double
        }
    }
}
