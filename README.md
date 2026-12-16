# Viewthrough SDK for Swift

Installs, onboarding, paywall and checkout events from your iOS app —
batched, offline-safe, one file, no dependencies. The same contract as
[`@viewthrough/sdk`](https://www.npmjs.com/package/@viewthrough/sdk) for
React Native.

## Install

**Swift Package Manager** — in Xcode: File → Add Package Dependencies…

```
https://github.com/viewthrough/viewthrough-ios-sdk
```

**Or just the file** — download
[`Viewthrough.swift`](https://viewthrough.app/sdk/Viewthrough.swift) and drop
it into your app target. That is the whole SDK.

## Setup

Get the app's SDK key in Viewthrough under Sources → SDK (`vts_…`). It can
only write events, never read anything, so it is fine inside the binary.

```swift
import Viewthrough

@main
struct MyApp: App {
    init() {
        Viewthrough.configure(key: "vts_…")
    }
    // …
}
```

Or in `application(_:didFinishLaunchingWithOptions:)` for UIKit apps. That
alone reports the install (first start on the device) and every app start.

### Identity — the one rule that matters

```swift
// after login — the SAME id you give RevenueCat
Viewthrough.shared?.identify(user.id)
Purchases.shared.logIn(user.id) { _, _, _ in }

// on logout
Viewthrough.shared?.reset()
```

Without a login, give RevenueCat the device id instead:

```swift
Purchases.shared.logIn(Viewthrough.shared!.deviceId) { _, _, _ in }
```

`device_id` is made on the first start and kept in UserDefaults (survives
logout, not reinstall) — that is the install. If RevenueCat and Viewthrough
know a purchase under different ids, it cannot be tied to its install.

### Events

```swift
let vt = Viewthrough.shared!
vt.onboardingStarted()
vt.onboardingCompleted()
vt.paywallShown(surface: "onboarding")
vt.checkoutStarted(productId: "pro_yearly", plan: "yearly")
vt.trialStarted(productId: "pro_yearly")
vt.purchase(productId: "pro_yearly", plan: "yearly")
vt.appOpened()                                   // optional: foreground opens beyond cold starts
vt.track("paywall_shown", props: ["surface": "settings"])
```

| Method | Event | Meaning |
|---|---|---|
| automatic | `install` | first start on this device |
| automatic / `appOpened()` | `app_open` | cold start (and foreground, if you call it) |
| `onboardingStarted()` | `onboarding_started` | |
| `onboardingCompleted()` | `onboarding_completed` | |
| `paywallShown(surface:)` | `paywall_shown` | |
| `checkoutStarted(productId:plan:)` | `checkout_started` | |
| `trialStarted(productId:)` | `trial_started` | what the app saw — the store's truth comes from RevenueCat |
| `purchase(productId:plan:)` | `purchase` | same |

Only the money events exist. Anything else is rejected by the server — on
purpose: Viewthrough is not a product-analytics tool, and a limit on events
is not something you want to hit. Props are flat: strings (cut to 256),
numbers, booleans.

### Where the install came from

```swift
// the "How did you hear about us?" answer
vt.setAttribution(acquisitionSource: "tiktok")

// the campaign of a Viewthrough tracking link (deep link / universal link)
vt.setAttribution(installUtmCampaign: campaign)
```

Both are stored on the device, not counted as events.

### Privacy and consent

- **Consent first:** set `options.requireConsent = true` and the SDK writes
  nothing to UserDefaults and sends nothing until `vt.optIn()` — call it when
  the user agrees in your consent dialog. The choice is remembered;
  `vt.optOut()` withdraws it. `vt.isCollecting` tells you the state.
- `vt.optOut()` stops collection, discards events still waiting on the
  device and removes the device from every count; `vt.optIn()` resumes.
- What leaves the device: the random `device_id`, the `user_id` you pass to
  `identify`, platform, app version, OS version, locale, SDK version, the
  events with their timestamps and the props/attribution values you pass.
  Do not put names, email addresses or other direct identifiers into props
  or the user id.
- No IP is stored. The country is derived on the server from the request
  and the request is then forgotten; for rate limiting only a keyed hash of
  the IP is kept, for at most two days.
- No IDFA/advertising id, no ATT prompt, no fingerprinting. `device_id` is a
  random UUID.
- You decide whether and on which legal basis the SDK runs in your app (for
  example consent under ePrivacy Art. 5(3) / German TDDDG § 25) and you tell
  your users in your privacy policy. Viewthrough processes the data on your
  behalf under its data processing agreement: https://viewthrough.app/avv

### How sending works

- Events go to a queue in UserDefaults and are sent in batches: after 20
  events or every 30 seconds, whichever comes first; `vt.flush()` sends
  now, and so does the app going to the background.
- Offline or server error: the queue stays, the SDK retries with backoff
  (1 s → 5 min). Nothing is dropped except when the queue exceeds 5,000
  events (then the oldest go) or when the server rejects a batch as
  malformed (HTTP 400).
- Every event has a UUID; a batch sent twice counts once.
- A wrong key (HTTP 401) stops sending until the next start; the queue is kept.
- Everything runs on one serial queue; no call blocks your thread.

Options (`Viewthrough.Options`): `endpoint`, `flushAt`, `flushInterval`,
`maxQueue`, `trackAppOpen`, `debug`, `appVersion`, `osVersion`, `locale`,
`platform`, `userDefaults`, `session`.

## Other platforms

The server takes plain HTTP from anything — see the
[HTTP API](https://www.npmjs.com/package/@viewthrough/sdk#http-api-any-platform)
in the JavaScript SDK's README.

## Development

```sh
swift build
swift test
```

MIT.
