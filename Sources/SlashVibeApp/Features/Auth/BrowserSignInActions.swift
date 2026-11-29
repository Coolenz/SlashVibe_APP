import SwiftUI

/// Actions the UI can issue during sign-in; the avatar menu and the Settings page share the same set.
struct BrowserSignInActions {
    var begin: () -> Void = {}
    var reopen: () -> Void = {}
    var cancel: () -> Void = {}
    var copyLink: () -> Void = {}
    var dismissFailure: () -> Void = {}
}


extension BrowserSignInActions {
    @MainActor
    init(_ credentials: BrowserSignInStore) {
        self.init(begin: credentials.beginBrowserSignIn, reopen: credentials.reopenBrowserSignIn,
                  cancel: credentials.cancelBrowserSignIn, copyLink: credentials.copySignInLink,
                  dismissFailure: credentials.dismissSignInFailure)
    }
}
