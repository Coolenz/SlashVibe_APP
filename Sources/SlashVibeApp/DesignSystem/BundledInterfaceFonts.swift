import AppKit
import CoreText

/// Fonts are an application resource contract, not a dependency on the user's Font Book.
enum BundledInterfaceFonts {
    private static let registration: Void = {
        for name in [
            "SpaceGrotesk-Regular", "SpaceGrotesk-Medium", "SpaceGrotesk-Light", "SpaceGrotesk-Bold",
            "Geist-Regular", "Geist-Medium", "Geist-Light", "NotoSansSC-VF"
        ] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else {
                preconditionFailure("Missing interface font: \(name).ttf")
            }
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                let failure = error?.takeRetainedValue()
                precondition(failure.map { CFErrorGetCode($0) == CTFontManagerError.alreadyRegistered.rawValue } == true,
                             "Cannot register interface font: \(name)")
            }
        }
    }()

    static func register() { _ = registration }
}
