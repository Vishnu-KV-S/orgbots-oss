import SwiftUI

/// Every icon in the app: Phosphor's line icons at their light weight, from the bundled
/// font `Phosphor-Light.ttf` (MIT, see `Phosphor-LICENSE.txt`). Named for what they mean
/// here; each name's glyph is the Phosphor icon named in its comment.
struct Ic: Hashable, Sendable {
    let codepoint: UInt32
    init(_ codepoint: UInt32) { self.codepoint = codepoint }

    var glyph: String { String(UnicodeScalar(codepoint).map(Character.init) ?? " ") }

    static let activity = Ic(0xE628) // gauge
    static let add = Ic(0xE3D4) // plus
    static let adsClick = Ic(0xE7C8) // cursor-click
    static let alarmOff = Ic(0xE006) // alarm
    static let apps = Ic(0xE464) // squares-four
    static let arrowBack = Ic(0xE058) // arrow-left
    static let arrowDownwardRounded = Ic(0xE03E) // arrow-down
    static let arrowForward = Ic(0xE06C) // arrow-right
    static let arrowForwardIosRounded = Ic(0xE13A) // caret-right
    static let arrowUpward = Ic(0xE08E) // arrow-up
    static let arrowUpwardRounded = Ic(0xE08E) // arrow-up
    static let assignmentOutlined = Ic(0xE198) // clipboard-text
    static let assignmentTurnedInOutlined = Ic(0xE4AA) // tray
    static let attachFile = Ic(0xE39A) // paperclip
    static let audiotrackOutlined = Ic(0xE33C) // music-note
    static let backHandOutlined = Ic(0xE298) // hand
    static let badgeOutlined = Ic(0xE2C8) // identification-card
    static let bookmarkAddOutlined = Ic(0xE0EA) // bookmark-simple
    static let bookmarkRemoveOutlined = Ic(0xE0E8) // bookmark
    static let bots = Ic(0xE7D4) // head-circuit
    static let callEnd = Ic(0xE3C4) // phone-x
    static let casinoOutlined = Ic(0xE1EE) // dice-five
    static let centerFocusWeak = Ic(0xEBB6) // scan
    static let chat = Ic(0xE168) // chat-circle
    static let chatBubbleOutline = Ic(0xE168) // chat-circle
    static let chatBubbleOutlineRounded = Ic(0xE168) // chat-circle
    static let check = Ic(0xE182) // check
    static let checkCircleOutline = Ic(0xE184) // check-circle
    static let checkRounded = Ic(0xE182) // check
    static let chevronLeft = Ic(0xE138) // caret-left
    static let chevronRight = Ic(0xE13A) // caret-right
    static let chevronRightRounded = Ic(0xE13A) // caret-right
    static let circleOutlined = Ic(0xE18A) // circle
    static let circlePause = Ic(0xE3A0) // pause-circle
    static let close = Ic(0xE4F6) // x
    static let contentCopy = Ic(0xE1CA) // copy
    static let contentPaste = Ic(0xE196) // clipboard
    static let copy = Ic(0xE1CA) // copy
    static let copyAllOutlined = Ic(0xE1CA) // copy
    static let copyRounded = Ic(0xE1CA) // copy
    static let deleteOutline = Ic(0xE4A6) // trash
    static let descriptionOutlined = Ic(0xE23A) // file-text
    static let desktopWindowsOutlined = Ic(0xE32E) // monitor
    static let dnsOutlined = Ic(0xE2A0) // hard-drives
    static let downloadOutlined = Ic(0xE20C) // download-simple
    static let driveFileMoveOutline = Ic(0xE256) // folder-open
    static let editNote = Ic(0xE34E) // notebook
    static let editOutlined = Ic(0xE3B4) // pencil-simple
    static let editSquare = Ic(0xE34C) // note-pencil
    static let errorOutline = Ic(0xE4E2) // warning-circle
    static let expandLess = Ic(0xE13C) // caret-up
    static let expandMore = Ic(0xE136) // caret-down
    static let fileCopyOutlined = Ic(0xE710) // files
    static let files = Ic(0xE25A) // folder-simple
    static let filter = Ic(0xE434) // sliders-horizontal
    static let folderOpenOutlined = Ic(0xE256) // folder-open
    static let folderOutlined = Ic(0xE25A) // folder-simple
    static let formatListBulleted = Ic(0xE2F2) // list-bullets
    static let forumOutlined = Ic(0xE17E) // chats-circle
    static let frontHandOutlined = Ic(0xE57E) // hand-palm
    static let graphicEq = Ic(0xE802) // waveform
    static let group = Ic(0xE4D6) // users
    static let groupAddOutlined = Ic(0xE4D0) // user-plus
    static let groupOutlined = Ic(0xE4D6) // users
    static let hourglassEmpty = Ic(0xE2BA) // hourglass-simple
    static let imageOutlined = Ic(0xE2CA) // image
    static let insertDriveFileOutlined = Ic(0xE230) // file
    static let keyOutlined = Ic(0xE2D6) // key
    static let keyboardArrowDown = Ic(0xE136) // caret-down
    static let keyboardArrowUp = Ic(0xE13C) // caret-up
    static let keyboardOutlined = Ic(0xE2D8) // keyboard
    static let keyboardReturn = Ic(0xE044) // arrow-elbow-down-left
    static let layers = Ic(0xE466) // stack
    static let lock = Ic(0xE308) // lock-simple
    static let lockOutline = Ic(0xE308) // lock-simple
    static let logout = Ic(0xE42A) // sign-out
    static let menu = Ic(0xE2F0) // list
    static let menuBookOutlined = Ic(0xE0E6) // book-open
    static let mic = Ic(0xE326) // microphone
    static let micOff = Ic(0xE328) // microphone-slash
    static let more = Ic(0xE1FE) // dots-three
    static let moreVert = Ic(0xE208) // dots-three-vertical
    static let movieOutlined = Ic(0xE792) // film-strip
    static let nearMeOutlined = Ic(0xEADE) // navigation-arrow
    static let newChat = Ic(0xE34C) // note-pencil
    static let noteAddOutlined = Ic(0xE236) // file-plus
    static let notificationsOutlined = Ic(0xE0D0) // bell-simple
    static let openInNew = Ic(0xE5DE) // arrow-square-out
    static let paletteOutlined = Ic(0xE6C8) // palette
    static let pauseCircleOutline = Ic(0xE3A0) // pause-circle
    static let personAddAlt = Ic(0xE4D0) // user-plus
    static let photoCameraOutlined = Ic(0xE10E) // camera
    static let photoLibraryOutlined = Ic(0xE836) // images
    static let pictureAsPdfOutlined = Ic(0xE702) // file-pdf
    static let playArrowRounded = Ic(0xE3D0) // play
    static let playCircleOutline = Ic(0xE3D2) // play-circle
    static let postAdd = Ic(0xED4A) // plus-square
    static let projects = Ic(0xEB54) // kanban
    static let psychologyOutlined = Ic(0xE74E) // brain
    static let `public` = Ic(0xE28E) // globe-simple
    static let pushPin = Ic(0xE3E2) // push-pin
    static let pushPinOutlined = Ic(0xE3E4) // push-pin-slash
    static let radioButtonUnchecked = Ic(0xE18A) // circle
    static let recordVoiceOverOutlined = Ic(0xECA8) // user-sound
    static let refresh = Ic(0xE036) // arrow-clockwise
    static let replyRounded = Ic(0xE024) // arrow-bend-up-left
    static let restore = Ic(0xE038) // arrow-counter-clockwise
    static let rule = Ic(0xEADC) // list-checks
    static let schedule = Ic(0xE19A) // clock
    static let search = Ic(0xE30C) // magnifying-glass
    static let searchRounded = Ic(0xE30C) // magnifying-glass
    static let sendOutlined = Ic(0xE396) // paper-plane-right
    static let settingsOutlined = Ic(0xE272) // gear-six
    static let slideshowOutlined = Ic(0xE654) // presentation
    static let smartToyOutlined = Ic(0xE7D4) // head-circuit
    static let models = Ic(0xE610) // cpu
    static let openInFull = Ic(0xE0A6) // arrows-out-simple
    static let phoneIphone = Ic(0xE1E0) // device-mobile
    static let lightMode = Ic(0xE472) // sun
    static let darkMode = Ic(0xE330) // moon
    static let infoOutline = Ic(0xE2CE) // info
    static let mood = Ic(0xE436) // smiley
    static let animation = Ic(0xE000) // pulse
    static let backspaceOutlined = Ic(0xE0AE) // backspace
    static let stop = Ic(0xE46C) // stop
    static let stopCircleOutlined = Ic(0xE46E) // stop-circle
    static let swapHoriz = Ic(0xE0A0) // arrows-left-right
    static let swapVert = Ic(0xE098) // arrows-down-up
    static let tableChartOutlined = Ic(0xE476) // table
    static let terminal = Ic(0xEAE8) // terminal-window
    static let thumbDownAltOutlined = Ic(0xE48C) // thumbs-down
    static let thumbDownAltRounded = Ic(0xE48C) // thumbs-down
    static let thumbUpAltOutlined = Ic(0xE48E) // thumbs-up
    static let thumbUpAltRounded = Ic(0xE48E) // thumbs-up
    static let unfoldMore = Ic(0xE140) // caret-up-down
    static let update = Ic(0xE1A0) // clock-counter-clockwise
    static let history = Ic(0xE1A0) // clock-counter-clockwise
    static let uploadOutlined = Ic(0xE4C0) // upload-simple
    static let verifiedUserOutlined = Ic(0xE40C) // shield-check
    static let visibilityOutlined = Ic(0xE220) // eye
    static let voice = Ic(0xE802) // waveform
    static let warningAmberRounded = Ic(0xE4E0) // warning
    static let skills = Ic(0xE596) // puzzle-piece
    static let sheets = Ic(0xE476) // table
    static let calendar = Ic(0xE10A) // calendar-blank
    static let calculator = Ic(0xE538) // calculator
    static let bold = Ic(0xE5BE) // text-b
    static let italic = Ic(0xE5C0) // text-italic
    static let eraser = Ic(0xE21E) // eraser
    static let sortAsc = Ic(0xE444) // sort-ascending
    static let sortDesc = Ic(0xE446) // sort-descending
    static let rowInsertAbove = Ic(0xE5A0) // rows-plus-top
    static let rowInsertBelow = Ic(0xE59E) // rows-plus-bottom
    static let colInsertLeft = Ic(0xE544) // columns-plus-left
    static let colInsertRight = Ic(0xE542) // columns-plus-right
    static let rows = Ic(0xE5A2) // rows
    static let columns = Ic(0xE546) // columns
    static let numberFormat = Ic(0xE2A2) // hash
    static let freeze = Ic(0xE5AA) // snowflake
    // For chat actions (menus and swipes), and what once used system symbols.
    static let phone = Ic(0xE3B8) // phone
    static let sunHorizon = Ic(0xE5B6) // sun-horizon
    static let lightning = Ic(0xE2DE) // lightning
    static let radioOn = Ic(0xEB08) // radio-button
    static let checkSelected = Ic(0xE184) // check-circle
    static let bell = Ic(0xE0D0) // bell-simple
    static let speakerHigh = Ic(0xE44A) // speaker-high
    static let speakerLow = Ic(0xE44C) // speaker-low
    static let image = Ic(0xE2CA) // image
    static let arrowsLeftRight = Ic(0xE0A0) // arrows-left-right
    static let link = Ic(0xE2E6) // link-simple
    static let warningCircle = Ic(0xE4E2) // warning-circle
    static let archive = Ic(0xE00C) // archive
    static let unarchive = Ic(0xEE52) // tray-arrow-up
    static let envelopeOpen = Ic(0xE21A) // envelope-simple-open
    static let envelopeUnread = Ic(0xE218) // envelope-simple
    static let bellSlash = Ic(0xE0D2) // bell-simple-slash
    static let pinSlash = Ic(0xE3E4) // push-pin-slash
    static let clearAll = Ic(0xEC54) // broom
    static let removeAgent = Ic(0xE4CE) // user-minus
    static let checkBox = Ic(0xE45E) // square
    static let checkBoxOn = Ic(0xE186) // check-square
    static let ruler = Ic(0xE6B8) // ruler
}

/// A Phosphor icon at a size, in the current foreground style.
struct Icon: View {
    var icon: Ic
    var size: CGFloat = 22
    var weight: Ic.Weight = .light

    init(_ icon: Ic, size: CGFloat = 22, weight: Ic.Weight = .light) {
        self.icon = icon
        self.size = size
        self.weight = weight
    }

    var body: some View {
        // An image of the glyph, not text in the icon font: a header or a menu remakes
        // its buttons from their labels and drops a custom font (the glyphs then show as
        // "?" and emoji), but keeps an image as it is.
        Image(uiImage: icon.image(size: size, weight: weight))
            .renderingMode(.template)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    /// The font's PostScript name.
    static let fontName = "Phosphor-Light"
    /// The same icons a step heavier, or filled (same codepoints): for the tab bar and
    /// the drawer.
    static let regularFontName = "Phosphor"
    static let fillFontName = "Phosphor-Fill"
}

extension Ic {
    /// The glyph as a template image, for places that take images rather than views (the
    /// system tab bar, UIKit menus).
    enum Weight: String { case light, regular, fill }

    func image(size: CGFloat = 26, weight: Weight = .light) -> UIImage {
        let key = "\(glyph)|\(size)|\(weight.rawValue)" as NSString
        if let made = IconImages.cache.object(forKey: key) { return made }
        let made = draw(size: size, weight: weight)
        IconImages.cache.setObject(made, forKey: key)
        return made
    }

    private func draw(size: CGFloat, weight: Weight) -> UIImage {
        let name = switch weight {
        case .light: Icon.fontName
        case .regular: Icon.regularFontName
        case .fill: Icon.fillFontName
        }
        let font = UIFont(name: name, size: size)
            ?? UIFont(name: Icon.fontName, size: size) ?? .systemFont(ofSize: size)
        let text = NSAttributedString(string: glyph, attributes: [.font: font, .foregroundColor: UIColor.black])
        let box = CGSize(width: size, height: size)
        let image = UIGraphicsImageRenderer(size: box).image { _ in
            let bounds = text.boundingRect(with: box, options: [.usesLineFragmentOrigin], context: nil)
            text.draw(at: CGPoint(x: (box.width - bounds.width) / 2, y: (box.height - bounds.height) / 2))
        }
        return image.withRenderingMode(.alwaysTemplate)
    }
}

/// Each glyph drawn once per size.
private enum IconImages {
    nonisolated(unsafe) static let cache = NSCache<NSString, UIImage>()
}
