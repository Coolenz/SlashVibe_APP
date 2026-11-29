import Foundation

/// The single source of the official support entries: shared by the Help menu, the status bar help page, and the contact card.
enum SupportLinks {
    static let email = "hello@slashvibe.ai"
    static let mailto = URL(string: "mailto:hello@slashvibe.ai")!
    static let gmailCompose = URL(string: "https://mail.google.com/mail/?view=cm&fs=1&to=hello%40slashvibe.ai")!
    static let discord = URL(string: "https://discord.com/invite/VXBQ4wPphY")!
    static let privacy = URL(string: "https://slashvibe.ai/privacy")!
    static let terms = URL(string: "https://slashvibe.ai/terms")!
}
