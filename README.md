# DelightSDK

DelightSDK is an iOS SDK for showing post-purchase reward popups. Layout, copy, and eligibility come from the partner CDN config. Local suppression and tracking run on-device.

## 1.0.12

- `orderId` is required for every host except Stagecoach. A blank or omitted value shows nothing and is not sent. Stagecoach keeps the 1.0.11 behaviour: a blank order id still shows, and the claim sends `{brand}-<time>`.
- The privacy manifest declares email address, purchase history, and UserDefaults (`CA92.1`).
- Objective-C `showRewardPopup` can omit first name, last name, and ticket types. The older selectors still compile.

## 1.0.11

- `rewardId` is a non-optional `String` in all callbacks.
- `onError` is part of the callback type and is never called.
- Fail-safe behaviour is unchanged. Taps outside the icon are not blocked, and the host does not wait on a Delight spinner.

## Requirements

- iOS 14+
- Swift 5.9+

## Add The Package (SPM)

### Xcode UI

1. Go to **File > Add Packages...**
2. Enter the repository URL (for example: `https://github.com/Rewards-Bag/delight-ios-sdk.git`)
3. Choose a version or branch
4. Add product **`DelightSDK`** to your app target

### Package.swift

```swift
dependencies: [
    .package(url: "https://github.com/Rewards-Bag/delight-ios-sdk.git", exact: "1.0.12")
],
targets: [
    .target(
        name: "YourAppTarget",
        dependencies: [
            .product(name: "DelightSDK", package: "delight-ios-sdk")
        ]
    )
]
```

## Swift Integration

### 1) Import the SDK

```swift
import DelightSDK
```

### 2) Initialize the SDK

Call once on app startup (for example in `.task`, app launch, or bootstrap flow). `brandName` is the partner identifier RewardsBag provides; the SDK loads `https://cdn.rewardsbag.com/configs/{brandName}.json`.

```swift
await Delight.initialize(
    brandName: "YOUR_BRAND_NAME",
    locale: "en",
    consentGranted: true
)
```

### 3) Add the popup presenter

Attach it to a high-level container so the overlay can be presented:

```swift
.overlay {
    DelightPopupPresenter()
}
```

### 4) Show a reward popup

`orderId` is required for every host except Stagecoach. Stagecoach can omit it. The other payload fields are optional.

```swift
Delight.showRewardPopup(
    DelightRequestPayload(
        orderId: "ORDER-123",
        email: "customer@example.com"
    ),
    callbacks: DelightCallbacks(
        onImpression: { rewardId in
            print("Impression:", rewardId)
        },
        onPrimaryClick: { rewardId in
            print("Primary click:", rewardId)
        },
        onDismiss: {
            print("Popup dismissed")
        },
        onError: { _ in
            // Reserved. The SDK never calls this.
        }
    )
)
```

### 5) Dismiss programmatically (optional)

```swift
Delight.dismiss()
```

## Objective-C Integration

The SDK exposes `DelightObjC` as an Objective-C bridge for initialization and popup control.

### 1) Import generated Swift header

```objc
#import "YourAppModuleName-Swift.h"
```

### 2) Initialize the SDK

```objc
// Tracking is on by default. Call setConsentGranted:NO to turn it off.
// `initialize` does not take a consent argument in Objective-C.
[DelightObjC initialize:@"YOUR_BRAND_NAME"
                locale:@"en"
              completion:^(NSError * _Nullable error) {
    if (error) {
        NSLog(@"Delight init failed: %@", error.localizedDescription);
    }
}];
```

### 3) Show a reward popup

`orderId` is required for every host except Stagecoach. Stagecoach can pass nil. The other arguments can be nil.

```objc
[DelightObjC showRewardPopup:@"ORDER-123"
                       email:@"customer@example.com"
                   userToken:nil
                onImpression:^(NSString * _Nonnull rewardId) {
    NSLog(@"Impression: %@", rewardId);
}
              onPrimaryClick:^(NSString * _Nonnull rewardId) {
    NSLog(@"Primary click: %@", rewardId);
}
                   onDismiss:^{
    NSLog(@"Popup dismissed");
}
                      onError:^(NSString * message) {
    // Reserved. The SDK does not call this.
    NSLog(@"Error: %@", message);
}];
```

A longer selector also accepts `onOverlayMinimised` and `onGiftIconTapped` before `onError`. The SDK does not call them. Pass nil.

### 4) Dismiss programmatically (optional)

```objc
[DelightObjC dismiss];
```

## Configuration Options

`Delight.initialize(...)` supports:

- `brandName`: partner identifier provided by RewardsBag
- `locale`: locale/language code for popup content (default: `"en"`)
- `cdnBaseURL`: config host (default: `https://cdn.rewardsbag.com`)
- `useBundledConfig`: when `true`, loads bundled `config.json` and skips the CDN (local testing)
- `consentGranted`: defaults to `true`. Tracking is on until the app sets this to `false`
- `ignoreDailyCooldownHours`: set to `true` for QA so `dailyCooldownHours` is treated as 0

Objective-C initialization:

- `[DelightObjC initialize:locale:ignoreDailyCooldownHours:completion:]`
- `[DelightObjC initialize:locale:completion:]` (cooldown enforced)

## Popup Behavior

Template, copy, images, and CTA URLs come from the partner config. The SDK picks a supported template from that config.

### Present icon (`popup.enablePresentIcon`)

- `false` — close (X) from first render. No gift icon.
- `true` — the first close minimises. Reopening shows X, and X dismisses the reward. The icon stays above the screen. Other taps still reach the app.

Minimising does not call `onDismiss`. `onOverlayMinimised` and `onGiftIconTapped` are on the callback type and are not called. Minimise does not record an ignore. Reopening from the icon restores the same session (including the current carousel slide and already-claimed rewards). The icon only receives taps inside its own bounds.

### Rewards shown

Depending on the campaign, the popup shows a single reward or a carousel of eligible rewards.

- Claim records a click/claim for the visible reward.
- Some campaigns dismiss on claim; others stay open and move to the next unclaimed reward.
- When every reward in the current popup has been claimed, the popup dismisses.

### Impressions

An impression fires the first time a reward becomes visible in the current presentation:

- First open of the popup
- Moving to another carousel slide that has not been seen yet in this session

`onImpression` and backend impression tracking both receive that reward’s id. Reopening from the present icon does not recount rewards that were already impressed. A new `showRewardPopup` call starts a new presentation.

## Request Payload

| Field | Required | Notes |
|-------|----------|--------|
| `orderId` | Yes, except Stagecoach | The purchase reference. The same order id returns the same assigned reward if one was already selected. A blank value shows nothing and is not sent. Stagecoach can omit it: the popup still shows, and the claim sends `{brand}-<time>` |
| `email` | No | Used for claim tracking when present |
| `userToken` | No | The SDK generates and persists one when omitted |

## Fail-safe guarantees

The SDK is designed so a bad CDN deploy or internal bug never breaks the host app:

- **Config** fetch failure, timeout, malformed JSON, or no presentable rewards → no UI, no thrown errors, no host callbacks.
- **Init exception** (e.g. CDN 404 / decode error) → `DelightSessionGuard` disables the SDK for the process; all public APIs become no-ops until the app restarts.
- **Render / dismiss errors** → popup is torn down silently (`abandonPresentationSilently` / `tearDownAfterRenderFailure`); no broken overlay.
- **Tracking failures** → logged in DEBUG only; never passed to `onError`.
- **Deferred UI work** uses a presentation epoch so async build steps cannot update UI after dismiss; badge pulse uses a cancellable `Task` instead of `asyncAfter`.
- **Pre-render validation** (`DelightConfigValidator`) requires enabled popup, supported template, and each visible reward to have a non-empty id plus headline or HTTPS image URL (and valid optional URLs).

Host callbacks (`onImpression`, `onPrimaryClick`, `onDismiss`) are invoked inside `DelightHostCallbacks` so a throw in host code is swallowed. `onError`, `onOverlayMinimised`, and `onGiftIconTapped` are on the callback type and are never called.

The SDK draws no popup while it is fetching. The popup window is created only after a reward is ready, and the SDK removes that window itself. Do not show a host loading overlay that waits for `onError` to clear it. `DelightPopupPresenter` is a zero-size hook, not a loading screen.

## What the host sees

| State | What the host sees | Callback |
|-------|--------------------|----------|
| Reward ready | SDK popup window over the app | `onImpression` when the reward is first visible |
| Claim | Popup stays or moves to the next reward, depending on the template. It closes when none remain | `onPrimaryClick` |
| User dismisses, or every reward is claimed or skipped | Popup window removed. Taps return to the app | `onDismiss` |
| Daily cap reached | Nothing. Only when the config includes `suppressionRules` | None. `onError` is not called |
| No matching reward, or empty reward list | Nothing | None |
| Invalid or missing config, timeout, or offline | Nothing. A failed `initialize` turns later `show` calls off until the app restarts | None |
| Render failure (unknown template, or the popup throws while building) | Overlay removed. Nothing left on screen | None |
| Broken image URL | Popup still opens. The image area stays empty | `onImpression` |
| Dismiss while the config is still loading | Popup never appears. A late response is ignored | `onDismiss` |
| App returns to foreground with the popup open | Same popup restored | No second `onImpression` for a reward already seen |
| Minimised, present icon on | Popup window removed. A gift icon stays on screen. Opening it shows the same reward with a close control. Other taps reach the app | None |

What the host should do: keep `DelightPopupPresenter` mounted, call `showRewardPopup` after a purchase, and handle `onImpression`, `onPrimaryClick`, and `onDismiss` if you need them. Do not gate purchase completion or a loading spinner on any Delight callback.

## QA / Local Testing

- `Delight.resetDailySuppressionState()` clears today's daily reward slots (simulates GMT midnight). Fatigue, click suppression, and monthly history are preserved.
- `Delight.initialize(..., ignoreDailyCooldownHours: true)` bypasses the daily slot cooldown for QA.
- `Delight.clearLocalData()` wipes all local suppression history and the SDK user token.
- Objective-C: `[DelightObjC resetDailySuppressionState]` and `[DelightObjC clearLocalData]`.

## Local Suppression Rules

Suppression runs only when the CDN config includes a `suppressionRules` block. If that block is omitted, the SDK does not apply caps, cooldowns, fatigue, or click suppression.

When the block is present, counting is on-device (UserDefaults). Missing fields use the SDK fallbacks below.

| Key | Fallback |
|-----|----------|
| `maxRewardsPerUserPerDay` | 2 (different reward IDs) |
| `dailyCooldownHours` | 5 |
| `maxImpressionsPerRewardWithoutEngagement` | 3 |
| `restPeriodAfterNoEngagementDays` | 21 |
| `maxImpressionsPerUserPerMonth` | 15 per GMT month |
| `suppressionPeriodAfterClickDays` | 45 |
| `retentionDays` | 90 (per-reward storage housekeeping; must exceed click suppression) |

**Selection:** The first eligible reward is chosen. Campaigns that show a carousel include the remaining visible rewards after the selected one.

**Purchase blocking (when rules are present):** No popup if the daily cap is reached, the monthly cap is reached, or the next daily slot is requested inside the cooldown (cooldown attempts do not consume a slot).

**Daily reset:** GMT midnight. **Monthly reset:** GMT calendar month.

## Consent Controls

- Swift:
  - `Delight.setConsent(granted:)` to gate popup display/tracking at runtime.
  - `Delight.resetDailySuppressionState()` to simulate a GMT midnight daily reset.
  - `Delight.clearLocalData()` to clear locally stored SDK token + all suppression history.
- Objective-C:
  - `[DelightObjC setConsentGranted:YES/NO]`
  - `[DelightObjC resetDailySuppressionState]`
  - `[DelightObjC clearLocalData]`
- Tracking is on by default. The app turns it off with `Delight.setConsent(granted: false)` or `[DelightObjC setConsentGranted:NO]`. With consent off, the SDK is a no-op for popup display and backend tracking.

## Privacy

- `PrivacyInfo.xcprivacy` ships with the SDK. No host-app declarations are required for SDK behavior.
- On claim, the SDK sends the customer email and order ID to record the reward. The manifest declares those as email address and purchase history, linked to the user, not used for tracking, for app functionality. It also declares UserDefaults (`CA92.1`), because reward history and the local token are stored there and are readable only by the app.
- The SDK does not use any APIs requiring App Tracking Transparency.
- The SDK does not access IDFA, advertising identifiers, or device fingerprinting.

## Notes

- Footer links, CTA handling, impressions, claims, and local suppression are handled by the SDK.
- Keep `DelightPopupPresenter` mounted in the view hierarchy while a popup may be shown.
- If the API is unreachable, times out, or the config is invalid, the SDK shows nothing and does not call `onError`.
