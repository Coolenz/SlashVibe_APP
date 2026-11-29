---
doc_type: architecture
status: draft
project: slashvibe
scope: system
module: Auth
tags:
  - auth
  - oauth
  - pkce
  - backend-contract
---

# Browser sign-in (authorization code + PKCE, loopback redirect)

> Status: **draft interface contract**. The App side is implemented per this document; the backend authorization page `/v1/auth/authorize` and token endpoint `/v1/auth/token` are **not available yet**, so new users cannot sign in.

## What works without signing in

The App does not require sign-in at launch. Sign-in is only used for official backend services.

| Capability | Signed out | Signed in |
|------|--------|--------|
| Onboarding, devices, Agent monitoring, plugins, speech recognition plugins, dictation pipeline | Available | Available |
| SlashVibe Cloud recognition (official and open-source builds) | Labeled "(sign-in required)" in Settings; pressing the voice key prompts sign-in or connecting a speech recognition plugin | Available |
| Remote scene rules | Built-in rules are used | Fetched after sign-in |
| Software update check (official build) | No check, no error, and no check entry shown in Settings | Periodic check |
| Software update check (open-source build) | Not wired up | Not wired up |

Gate implementation: `RuntimeActivationGate` only looks at whether onboarding is complete; the update runtime runs when the gate is active and `BrowserSignInStore.canCheckForUpdates` holds (false for the open-source build; the official build requires being signed in). The update entry in Settings › About reads the same rule.

## Flow

```mermaid
sequenceDiagram
    participant App as SlashVibe
    participant L as 127.0.0.1:38617
    participant B as Default browser
    participant S as Backend

    App->>App: Generate code_verifier, state
    App->>L: Bind port (if occupied, report an error and do not open the browser)
    App->>B: NSWorkspace.open(/v1/auth/authorize?...)
    B->>S: User signs in and consents
    S-->>B: 302 → http://127.0.0.1:38617/auth/callback?code&state
    B->>L: GET /auth/callback?code&state (connection is not answered yet)
    L->>L: Stop listening immediately
    App->>App: Validate state
    App->>S: POST /v1/auth/token (code + code_verifier)
    S-->>App: access_token + refresh_token
    L-->>B: Result page "Signed in" (separate pages for failure and cancel), and open slashvibe://open
    App->>App: Write to LocalCredentialStore, bring main window to front, expand avatar menu
```

Public client (RFC 8252): the repository contains only the client ID, no client secret.

## Authorization request

`GET {authOrigin}/v1/auth/authorize`, opened by the App in the default browser. The backend may render the sign-in page directly or 302 to the website sign-in page; either way it must call back as described in the table below.

| Parameter | Value |
|------|----|
| `response_type` | `code` |
| `client_id` | `slashvibe-desktop` |
| `redirect_uri` | `http://127.0.0.1:38617/auth/callback` |
| `code_challenge` | `base64url(SHA256(code_verifier))`, no padding |
| `code_challenge_method` | `S256` (the only one used) |
| `state` | base64url of 16 random bytes, newly generated for each sign-in |

### Redirect URI the backend must register

```text
http://127.0.0.1:38617/auth/callback
```

The backend must match `redirect_uri` **exactly** (including port and path). Register only `127.0.0.1`, not `localhost`.

### Callback

Success: `302 http://127.0.0.1:38617/auth/callback?code=<code>&state=<state>`.
Failure: `302 http://127.0.0.1:38617/auth/callback?error=<error>&state=<state>` (for example `access_denied`). `state` is echoed back unchanged.

## Loopback callback (App-side behavior)

`LoopbackRedirectListener` (`Sources/SlashVibeInfrastructure/Auth/`):

- Binds only `127.0.0.1:38617` with path `/auth/callback`; other paths get 404 and listening continues.
- Listening stops as soon as any of these happens: the first callback arrives, timeout (300 seconds), or the user cancels. The connection that delivered the callback is not answered at first; once the state validation and token exchange have a result, the page is written back according to the result (`respond(_:)`). On cancel or error the connection is simply dropped.
- Port occupied: `BrowserSignInError.callbackPortInUse`; the browser is not opened, and the UI says "SlashVibe can't receive the sign-in result" and shows the port number.
- The system failing to open the default browser is not a failure: listening continues to wait, `didOpen` in the `signIn(onAuthorizationPage:)` callback is false, and the UI offers "Copy sign-in link"; putting the link into any browser completes the same sign-in.
- "Reopen" (`reopenAuthorizationPage()`) opens the same authorization page URL again without regenerating `state` and PKCE.

### Callback page

The callback page shows the real result of this attempt, in one of three forms: "Signed in / You can close this page now.", "Sign-in cancelled / You can close this page now.", "Sign-in didn't finish / Please sign in again in SlashVibe." (English: You’re signed in / Sign-in cancelled / Sign-in didn’t finish). Detailed reasons are only shown in the App.

- After the page loads it opens `slashvibe://open`, and below it there is also an "Open SlashVibe" button pointing to the same link. The browser first asks once whether to open SlashVibe (you can check "always allow"); once allowed, the system brings the app to the front. The app grabbing the foreground by itself is unreliable on macOS: when the browser was just opened or the user is interacting with it, the browser takes the foreground back.
- The `slashvibe` scheme is registered in `CFBundleURLTypes` in `Config/Info.plist`; `AppDelegate` only accepts `slashvibe://open` and ignores every other link.

- Output only one language, based on the request's `Accept-Language`: if the highest-weighted entry (the earlier one on ties) is Chinese, use Chinese; otherwise and when absent, use English.
- Light/dark follows the system (`prefers-color-scheme`).
- Only system fonts are used and no external resources are referenced: the page is served from the local loopback address and should not send requests to third parties.

### state validation

`state` is validated before `error` / `code`: if it does not match (forged, or a leftover page from a previous sign-in), the whole callback is discarded and "The callback does not match this sign-in" is shown. Each `state` belongs to a single attempt: listening is already closed after a callback arrives and also after a timeout, so an expired or used `state` is never accepted again.

## Token exchange

`POST {authOrigin}/v1/auth/token`, `Content-Type: application/json`, in the same style as `/v1/auth/refresh`:

```json
{
  "grant_type": "authorization_code",
  "code": "<code>",
  "code_verifier": "<verifier>",
  "redirect_uri": "http://127.0.0.1:38617/auth/callback",
  "client_id": "slashvibe-desktop"
}
```

Backend requirements: verify that `SHA256(code_verifier)` matches the `code_challenge` from authorization, that `redirect_uri` matches the one from authorization, and that the authorization code is single-use and short-lived (recommended ≤ 60 seconds).

Success is `200` with the token pair:

```json
{"access_token": "...", "refresh_token": "...", "token_type": "Bearer", "expires_in": 3600}
```

Failures keep the `{code, message}` shape:

| `code` | App semantics (`AuthorizationCodeExchangeError`) |
|--------|------------------------------------------------|
| `AUTH_GRANT_INVALID` (authorization code invalid / expired / used / verifier mismatch) | `.invalidGrant` → prompt to sign in again |
| Other business codes, or non-2xx without a business code (including 404 when the endpoint is not live yet) | `.rejected(code:)` → "Sign-in service is temporarily unavailable" |
| Network error | `.transport` → "Can't connect" |
| 2xx but missing token | `.invalidResponse` |

The tokens obtained are written into the existing credential store via `SlashVibeAuthSession.adopt(_:)`, and then `/v1/user/me` is fetched. Refresh, 401 retry, and session invalidation rules are unchanged; see [Backend auth layer](backend-auth.md).

## Host allowlist

`TokenRecipientPolicy.official`: requests carrying a Bearer token, refresh token, or authorization code are only sent to `slashvibe.ai` and its subdomains (must be https / wss) or the local loopback address (`--env local` integration testing). `AuthenticatedURLSession` checks before reading the token, and `SlashVibeAuthClient` checks before each request is sent; requests not on the allowlist fail directly, and the token never leaves the machine.

## Backend address and build variants

- The address lives in the repository: `Config/Environments/{dev,qas}.xcconfig` both point to the test environment `https://api.qas.slashvibe.ai`, identical for the official and open-source builds, so a self-built version can also sign in to the official service. Production addresses are not configured yet; when they are, the host allowlist must cover the production domain (`TokenRecipientPolicy.official`).
- TODO(prod): before launch, add `prod.xcconfig` pointing to the production domain, selected by the prod level of `build_app.sh`; if the production domain is not under `slashvibe.ai`, update `TokenRecipientPolicy.official` accordingly.
- Open-source build (`build_app.sh --oss`): only sets `SLASHVIBE_SOFTWARE_UPDATE=NO`; SlashVibe Cloud recognition is shown as usual and is available after sign-in; the backend address is the same as the official build.

## Local integration testing

`Scripts/dev/mock_auth_backend.py` implements a local mock backend following this interface, letting an App built with `build_app.sh --env local` run the complete browser sign-in; it is also the acceptance sample for the backend implementation: the checks in `--self-test` (PKCE verification, single-use authorization code, exact `redirect_uri` match, no redirect for unregistered `client_id` / `redirect_uri`) are behaviors the backend must satisfy.

```bash
python3 Scripts/dev/mock_auth_backend.py                      # Normal sign-in
python3 Scripts/dev/mock_auth_backend.py --mode state-tamper  # Callback state is tampered
python3 Scripts/dev/mock_auth_backend.py --mode token-error   # Token exchange fails (default 503 AUTH_SERVICE_UNAVAILABLE)
python3 Scripts/dev/mock_auth_backend.py --mode no-redirect   # Authorization page does not redirect; the App waits until timeout
python3 Scripts/dev/mock_auth_backend.py --auto-approve        # Skip the mock sign-in page and redirect directly (equivalent to already signed in in the browser)
```

The authorization page shows a local mock sign-in page by default: it states the current mode and what will happen on click; "Sign in" redirects back with an authorization code, "Deny" redirects back with `error=access_denied`. Page text is shown in Chinese or English according to the browser language.

Local builds and the installed version share the bundle id `com.slashvibe.desktop`, and tokens are stored in the same defaults domain: before testing, quit the installed version and run `defaults export com.slashvibe.desktop <backup>`; when finished, quit the test build, run `defaults delete com.slashvibe.desktop` first and then `defaults import com.slashvibe.desktop <backup>`, and only then launch the installed version. `defaults import` only merges and does not replace: without clearing first, keys added during testing (fake tokens, UI language) remain.

## Sign-in state

Sign-in has no dedicated dialog: progress is shown in the avatar menu (in Settings, on the row that was clicked). There is only one state, `BrowserSignInStore.signIn` (`BrowserSignInSnapshot`: `status` + `sessionExpired`), read by the avatar menu, the sidebar account row, Settings › Account, and Settings › Voice; it is `@Published` and assigned as a whole once per operation.

| `status` | Entered when | UI |
|----------|------|------|
| `idle` | Initial; cancelled; succeeded; authorization denied in the browser; failure result dismissed | The normal signed-out or signed-in look |
| `waitingForBrowser` | `beginBrowserSignIn()`; "Reopen" succeeds | "Finish signing in in your browser" + spinner, "Reopen / Cancel"; when the menu is collapsed the account row arrow is replaced by a spinner |
| `browserUnavailable` | The authorization page could not be opened (first time or "Reopen") | "Can't open the browser", "Copy sign-in link"; still waiting for the callback, closing equals cancelling |
| `failed(BrowserSignInFailure)` | Sign-in ended in failure | Title + one-line reason + "Sign in again", dismissible |

Transition rules:

- Starting again while one is in progress does not open a second sign-in; "Sign in again" after a failure is a new sign-in (new `state` and PKCE).
- Cancel returns to `idle` immediately and closes the listener by cancelling the sign-in task; even if the cancelled attempt later reports a failure, it is not shown. The next sign-in only starts after the previous one finishes cleaning up (port released).
- When there is a result (success, failure, timeout, denied in the browser), the main window is brought to the front and a request to expand the avatar menu is made (`takeAccountMenuRequest()`, taken by `AppShellView`; not expanded while Settings is open, where the result is shown in the Settings row). Cancelling inside the app does not trigger this.
- User cancel is not a failure: cancelling in the app, or the authorization page calling back with `error=access_denied`, both return to `idle` without showing a reason. Other `error` values are handled as "Sign-in didn't finish".
- When the session is invalidated by the backend, `sessionExpired` is set; the avatar menu shows "Sign-in expired" in the email row position and the last item becomes "Sign in again"; it is cleared after a successful sign-in.

Failure reason classification (`BrowserSignInFailure.init(_:)`):

| `BrowserSignInError` | Category | Title |
|----------------------|------|------|
| `timedOut` | `timedOut` | Sign-in timed out |
| `stateMismatch`, `missingAuthorizationCode`, `exchangeFailed(.invalidGrant)`, `callbackListenerFailed`, `alreadyInProgress`, `authorizationDenied` (other than `access_denied`) | `incomplete` | Sign-in didn't finish |
| `exchangeFailed(.transport)` | `network` | Can't reach SlashVibe |
| `exchangeFailed(.rejected / .invalidResponse / .recipientNotAllowed)` | `serviceUnavailable` | Sign-in service temporarily unavailable |
| `callbackPortInUse(port)` | `callbackPortInUse(port)` | SlashVibe can't receive the sign-in result |

Known boundaries: if sign-in is completed in the browser after cancelling, the listener is already closed and the browser shows that the callback address is unreachable; each sign-in or "Reopen" opens one more tab in the browser.

## Risks

| Trigger | What the user sees | Mitigation | Unverified |
|------|----------|------|--------|
| Backend has not shipped `/v1/auth/authorize` and `/v1/auth/token` | After a new user clicks sign in, the browser opens a 404 page, and the App waits until timeout or shows "Sign-in service is temporarily unavailable"; cloud recognition and update checks are unavailable | Local features do not depend on sign-in; integrate per this document | Integration testing with the real backend |
| Port 38617 occupied by another program | The avatar menu (or Settings row) explains the port is occupied; the browser is not opened | Clear error; a fixed port is a prerequisite for registering the redirect URI | Distribution of port usage on user machines |
| Open-source build connects to the test environment by default | Open-source sign-in and cloud recognition use test-environment accounts and quotas | Repository addresses are centralized in xcconfig; TODO(prod) marks the switch point | Capacity and stability of the test environment when open to the public |
| Existing users already have tokens | Signed-in state continues as usual; they can sign out from the avatar menu | Token and storage location are unchanged; a failed refresh clears the session per the existing rules | Whether old tokens are still accepted under the new backend authorization system |
| Browser callback forged by another local page | "Sign-in didn't finish", the callback is discarded | state validation + PKCE; once the authorization code leaves the browser, no token can be obtained without the verifier | — |

## Related

- Depends on: [[modules/Auth/backend-auth]]
- Implemented by: `Sources/SlashVibeDomain/Auth/BrowserSignIn.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Auth/BrowserSignInFlow.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Auth/LoopbackRedirectListener.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Auth/PKCEPair.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Auth/TokenRecipientPolicy.swift`
- Implemented by: `Sources/SlashVibeApp/AppServices/BrowserSignInStore.swift`
- Implemented by: `Sources/SlashVibeApp/AppServices/BrowserSignInSnapshot.swift`
- Implemented by: `Sources/SlashVibeApp/Features/Auth/AccountMenuSignInPanel.swift`
