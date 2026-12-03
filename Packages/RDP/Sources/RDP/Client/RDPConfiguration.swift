import Foundation

/// What a connection asks the server for, and signs in with.
public struct RDPConfiguration: Sendable, Equatable {

    /// The name the server is reached by, for TLS and for the name the
    /// sign-in is meant for (`TERMSRV/host`).
    public var host: String

    /// As typed: `name`, `DOMAIN\name` or `name@domain`.
    public var username: String
    public var password: String

    /// What this device calls itself to the server, which Windows shows in
    /// its list of sessions. Fifteen characters at most.
    public var clientName: String

    /// The desktop to ask for, in pixels.
    public var desktopWidth: Int
    public var desktopHeight: Int
    /// How much larger than at 100% Windows draws things, in percent: 200
    /// for a desktop with twice as many pixels to each point.
    public var desktopScaleFactor: Int
    /// 100, 140 or 180, which is what the field takes.
    public var deviceScaleFactor: Int

    /// The Windows keyboard layout to start the session in (a KLID such as
    /// 0x0409 for US English), so keys typed by position mean the same as
    /// they do here.
    public var keyboardLayout: UInt32

    /// Share text between the clipboards.
    public var clipboard: Bool

    /// Let the desktop follow the size of the window, where the server can.
    public var resizesDesktop: Bool

    public init(
        host: String,
        username: String,
        password: String,
        clientName: String = "OpenScreens",
        desktopWidth: Int = 1920,
        desktopHeight: Int = 1080,
        desktopScaleFactor: Int = 100,
        deviceScaleFactor: Int = 100,
        keyboardLayout: UInt32 = 0x0409,
        clipboard: Bool = true,
        resizesDesktop: Bool = true
    ) {
        self.host = host
        self.username = username
        self.password = password
        self.clientName = clientName
        self.desktopWidth = desktopWidth
        self.desktopHeight = desktopHeight
        self.desktopScaleFactor = desktopScaleFactor
        self.deviceScaleFactor = deviceScaleFactor
        self.keyboardLayout = keyboardLayout
        self.clipboard = clipboard
        self.resizesDesktop = resizesDesktop
    }

    /// The account and the domain it belongs to. `DOMAIN\name` names the
    /// domain; a name with an `@` is a user principal name and goes to the
    /// server whole, with no domain; a plain name has none either, and the
    /// server looks for it on its own.
    public var account: (domain: String, user: String) {
        let trimmed = username.trimmingCharacters(in: .whitespaces)
        if let slash = trimmed.firstIndex(of: "\\") {
            return (String(trimmed[..<slash]), String(trimmed[trimmed.index(after: slash)...]))
        }
        return ("", trimmed)
    }

    /// A desktop size the protocol takes: even, from 200 to 8192 pixels.
    public static func usableSize(width: Int, height: Int) -> (width: Int, height: Int) {
        func clamp(_ value: Int) -> Int { min(8192, max(200, value)) & ~1 }
        return (clamp(width), clamp(height))
    }

    /// The device scale factor the field takes that is nearest to a scale.
    public static func deviceScaleFactor(forPercent percent: Int) -> Int {
        [100, 140, 180].min { abs($0 - percent) < abs($1 - percent) } ?? 100
    }
}
