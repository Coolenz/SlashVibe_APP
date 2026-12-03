# SlashVibe backend auth layer

## Responsibility boundary

SlashVibe Cloud APIs (speech capabilities, scene rules, ASR WebSocket, user profile, update manifest) share one membership JWT. Auth has two layers; business clients **must not** read UserDefaults themselves or implement 401 retry.

| Layer | Type | Responsibility |
|----|------|------|
| Token source | `SlashVibeAuthSession` (implements Domain `AuthTokenSource`) | Sign-in/sign-out, token read/write, JWT expiry check, `POST /v1/auth/refresh`, session-invalidation cleanup |
| Transport layer | `AuthenticatedURLSession` | Bearer injection, HTTP 401 retry, WebSocket handshake auth-failure retry |
| Business client | `SpeechCapabilitiesClient`, `CloudSpeechSessionStarter`, `RemoteSceneRulesSource`, `UpdateManifestClient` | Endpoint, payload, response parsing |

```mermaid
flowchart TB
    subgraph composition [SpeechComposition]
        AuthSession[SlashVibeAuthSession]
        AuthTransport[AuthenticatedURLSession]
    end

    subgraph consumers [Consumers]
        Caps[SpeechCapabilitiesClient]
        Rules[RemoteSceneRulesSource]
        ASR[CloudSpeechSessionStarter]
        Update[UpdateManifestClient]
    end

    AuthSession --> AuthTransport
    AuthTransport --> Caps
    AuthTransport --> Rules
    AuthTransport --> ASR
    AuthTransport --> Update
```

## Shared instances

[`SpeechComposition`](../../../Sources/SlashVibeApp/Composition/SpeechComposition.swift) creates only **one** `authSession` and one `AuthenticatedURLSession`, injected into all SlashVibe backend clients: `SpeechCapabilitiesClient`, `CloudSpeechSessionStarter`, `RemoteSceneRulesSource`, and `UpdateManifestClient` (built by `SoftwareUpdateComposition` from the same instance). Access and refresh tokens are stored in two `LocalCredentialStore` instances, one per token, both on `UserDefaults.standard`, so credentials are shared app-wide. Their `service`/`account` storage keys are a stable external boundary; assess migration before changing them. `isLoggedIn` checks whether an access token is present, while `hasLocalCredentials()` checks whether a refresh token is present (a missing access token alone is recoverable via refresh and does not count as signed out).

## Backend endpoint configuration

The origin is injected uniformly from `Config/Environments/*.xcconfig` through Info.plist; `build_app.sh <tier>` (dev / qas) selects the environment file by build tier; running directly from Xcode shares the defaults Debug=dev and Release=QAS, and `--env` can replace it wholesale (local integration testing uses `local`). Missing or invalid configuration fails immediately and does not fall back to dev; tests inject test addresses explicitly. For the environment mapping and release entry points see `Scripts/README.md` (`Scripts/build/build_app.sh`, `Scripts/build/publish.sh`). Concrete paths are derived by [`BackendEndpointConfiguration`](../../../Sources/SlashVibeInfrastructure/HostEnvironment/BackendEndpointConfiguration.swift):

| Service | path | Purpose |
|------|------|------|
| speech-api | `/v1/speech/capabilities` | ASR / polish capability discovery |
| speech-api | `/v1/speech/scene-rules` | Scene rules (bundled `scene-rules.json` is the fallback) |
| speech-api | `/v1/speech/ws` | ASR WebSocket (Bearer validated at handshake) |
| auth | `/v1/auth/authorize` | Browser authorization page (App implemented; backend endpoint pending — see [Browser sign-in](browser-sign-in.md)) |
| auth | `/v1/auth/token` | Exchange authorization code for access / refresh token (App implemented in `SlashVibeAuthClient` on the same auth base URL; backend endpoint pending) |
| auth | `/v1/auth/refresh` | Refresh access token |
| user-api | `/v1/user/me` | Current user profile (best-effort) |
| user-api | `/v1/update/check` | Update manifest (official build only, and only while signed in) |

## Refresh strategy

### Proactive (before a request)

`currentToken()` internally calls `refreshIfNeeded()`: it parses the JWT `exp`, and if the time to expiry is **≤ 60 seconds** it first calls `/v1/auth/refresh`, then returns the local access token. If `exp` cannot be parsed, no proactive refresh happens.

### Reactive (after an auth failure)

| Transport | Trigger | Behavior |
|------|------|------|
| HTTP | Response status **401** | `refresh()` then retry **once** |
| WebSocket handshake | HTTP response status **401** (`WebSocketHandshakeHTTPStatusCapture` or typed error) | `refresh()`, rebuild the authorized request, and connect **once** more |
| Established WebSocket | — | **No** mid-session refresh |

The backend ASR WebSocket validates the Bearer only at handshake and does not re-validate the token while the connection is alive. The REST API validates the token on every request.

If the retry still fails, the error is thrown and each caller translates it for its domain (for example, `SpeechFailure` in Voice); there is no silent fallback.

### Unrecoverable auth failure → clear the local session

`SlashVibeAuthSession` treats only the following as session invalidation: no local refresh token (`SlashVibeAuthError.missingRefreshToken`), or a refresh response returning one of the following `AUTH_*` business codes:

| `code` | Clear the session? |
|--------|------------|
| `AUTH_UNAUTHORIZED` | Yes |
| `AUTH_TOKEN_INVALID` | Yes |
| `AUTH_TOKEN_EXPIRED` | Yes |
| `AUTH_REFRESH_INVALID` | Yes |
| No local refresh token | Yes |
| Other / no code | No |

Backend auth errors uniformly use `{code, message}` where `code` is a stable `AUTH_*` business code. A bare 401 without one of the session-invalidating `AUTH_*` codes above does not clear the local session, avoiding mistaking a transient transport anomaly for a sign-out.

When the session is invalidated, `SlashVibeAuthSession` clears the local access / refresh tokens and the profile cache (`usernameKey` / `displayNameKey`), and calls back `onSessionInvalidated` (`BrowserSignInStore.sessionDidExpire()` → sets `@Published signIn.sessionExpired = true`).

## Refresh single-flight

`SlashVibeAuthSession` maintains an in-flight `Task` for `refreshAccessToken()`: concurrent `currentToken()` / `refresh()` calls **await the same refresh**, hitting `/v1/auth/refresh` only **once**.

```mermaid
sequenceDiagram
    participant A as Task_Caps
    participant B as Task_ASR
    participant Auth as SlashVibeAuthSession
    participant API as /v1/auth/refresh

    A->>Auth: currentToken needs refresh
    Auth->>API: refresh single flight
    B->>Auth: refresh
    Note over B,Auth: awaits same Task
    API-->>Auth: new access token
    Auth-->>A: token
    Auth-->>B: token
```

`AuthenticatedURLSession` does **not** maintain a second set of refresh state; it only calls `AuthTokenSource`.

## Integrating a new API

```swift
// composition root (already exists)
let authenticatedSession = AuthenticatedURLSession(accessTokenProvider: authSession)

// REST (streaming endpoints use authenticatedSession.bytes(for: request) with the same 401 refresh-and-retry)
var request = URLRequest(url: endpoint)
request.httpMethod = "POST"
request.setValue("application/json", forHTTPHeaderField: "Content-Type")
request.httpBody = bodyData
let (data, response) = try await authenticatedSession.data(for: request)

// WebSocket handshake
try await authenticatedSession.openWebSocketHandshake(url: wsURL, urlSession: session) { request, handshakeSession in
    // webSocketTask(with: request) on handshakeSession ...
}
```

Forbidden: each client reading the token directly to set Bearer, building its own 401 retry, or maintaining refresh state at the runner/coordinator layer.

`AuthenticatedURLSession` (via `applyAuthorization(to:)`, checked before reading the token) and `SlashVibeAuthClient` send credentials only to hosts approved by `TokenRecipientPolicy` (officially `slashvibe.ai` and subdomains plus local loopback), see [Browser sign-in, Host allowlist](browser-sign-in.md#host-allowlist).

## Races and common failures

- **JWT without `exp`**: no proactive refresh until the server rejects and reactive retry kicks in.
- **Session clearing only happens on the refresh-failure path**: a 401 from a business API first calls `refresh()`; only when the refresh itself returns a session-level `AUTH_*` code from the table above (or there is no local refresh token) does it sign out.

HTTP and WebSocket handshake both trigger refresh retry solely on **HTTP status 401**; 403, 5xx, and network errors are not retried.

## Related

- Related: [[modules/Auth/browser-sign-in]]
- Related: [[modules/VoiceInput/speech-websocket-protocol]]
- Implemented by: `Sources/SlashVibeInfrastructure/Auth/SlashVibeAuthSession.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Auth/SlashVibeAuthClient.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Auth/AuthenticatedURLSession.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Auth/WebSocketHandshakeHTTPStatusCapture.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/HostEnvironment/BackendEndpointConfiguration.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/SpeechComposition.swift`
- Implemented by: `Sources/SlashVibeApp/AppServices/BrowserSignInStore.swift`
