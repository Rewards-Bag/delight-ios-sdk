# ``DelightSDK``

Post-purchase reward popup SDK for iOS apps.

## Overview

Use DelightSDK to load partner campaign configuration and present reward popups from your app.

Typical integration flow:

1. Initialize once at app startup with ``Delight/initialize(brandName:locale:cdnBaseURL:useBundledConfig:ignoreDailyCooldownHours:consentGranted:)``.
2. Mount ``DelightPopupPresenter`` in your root SwiftUI view hierarchy.
3. Trigger a popup with ``Delight/showRewardPopup(_:callbacks:)``.
4. Optionally dismiss with ``Delight/dismiss()``.

For Objective-C integrations, use ``DelightObjC`` bridge methods.

`brandName` is the partner identifier provided by RewardsBag. The SDK fetches `https://cdn.rewardsbag.com/configs/{brandName}.json` unless `useBundledConfig` is `true`.

## Swift Quick Start

```swift
import SwiftUI
import DelightSDK

struct ContentView: View {
    var body: some View {
        VStack {
            Button("Show Reward") {
                Delight.showRewardPopup(
                    DelightRequestPayload(
                        orderId: "ORDER-123",
                        email: nil
                    ),
                    callbacks: DelightCallbacks(
                        onImpression: { _ in },
                        onPrimaryClick: { _ in },
                        onDismiss: {},
                        onError: { _ in }
                    )
                )
            }
        }
        .overlay { DelightPopupPresenter() }
        .task {
            try? await Delight.initialize(
                brandName: "YOUR_BRAND_NAME",
                locale: "en",
                consentGranted: true
            )
        }
    }
}
```

``DelightRequestPayload/orderId`` is required for every host except Stagecoach. Stagecoach can omit it. The other payload fields are optional.

## Objective-C Quick Start

```objc
#import "YourAppModuleName-Swift.h"

[DelightObjC initialize:@"YOUR_BRAND_NAME"
                locale:@"en"
              completion:^(NSError * _Nullable error) {
    if (error) {
        NSLog(@"Delight init failed: %@", error.localizedDescription);
    }
}];

[DelightObjC showRewardPopup:@"ORDER-123"
                       email:nil
                   userToken:nil
                onImpression:^(NSString * _Nonnull rewardId) {}
              onPrimaryClick:^(NSString * _Nonnull rewardId) {}
                   onDismiss:^{}
                      onError:^(NSString * message) {}];
```

All `showRewardPopup` arguments are optional.

## Popup Behavior

Template, copy, images, and CTA URLs come from the partner config.

### Present icon (`popup.enablePresentIcon`)

Stagecoach, and any host other than GWR:

- `false` — X-only popup from first render; dismisses fully (no minimise, no gift icon)
- `true` — minimise to the gift icon; reopened popup shows X; X dismisses entirely

GWR:

- `false` — X-only popup from first render
- `true` — minimise as many times as the customer wants. Reopening keeps minimise. The gift icon stays on the page that showed the reward. Leaving that page removes the icon for that booking, and it does not come back
- ``DelightCallbacks/onOverlayMinimised`` fires with the reward id when the overlay is minimised
- ``DelightCallbacks/onGiftIconTapped`` fires with the reward id when the gift icon is tapped

Minimise does not record an ignore. Reopening from the icon restores the same session, including the current carousel slide. These two callbacks use the same names on Android.

### Rewards and claim

Depending on the campaign, the popup shows one reward or a carousel of eligible rewards. Claim records a click for the visible reward. Some campaigns dismiss on claim; others stay open and advance to the next unclaimed reward. When every reward in the current popup has been claimed, the popup dismisses.

### Impressions

An impression fires the first time each reward becomes visible in the current presentation (first open, or moving to an unseen carousel slide). Reopening from the present icon does not recount rewards already impressed in that session. ``DelightCallbacks/onImpression`` and backend impression tracking both receive the visible reward id.

## Consent Controls

- Swift:
  - ``Delight/setConsent(granted:)``
  - ``Delight/resetDailySuppressionState()``
  - ``Delight/clearLocalData()``
- Objective-C:
  - `+[DelightObjC setConsentGranted:]`
  - `+[DelightObjC resetDailySuppressionState]`
  - `+[DelightObjC clearLocalData]`
- Tracking is on by default. The app turns it off with ``Delight/setConsent(granted:)`` or `+[DelightObjC setConsentGranted:]`. With consent off, popup display and backend tracking are disabled.

## Local Suppression

Suppression runs only when the CDN config includes a `suppressionRules` block. If that block is omitted, the SDK does not apply caps, cooldowns, fatigue, or click suppression.

When the block is present, counting is on-device (UserDefaults). Missing fields use these SDK fallbacks:

- `maxRewardsPerUserPerDay`: 2 (different reward IDs)
- `dailyCooldownHours`: 5
- `maxImpressionsPerRewardWithoutEngagement`: 3
- `restPeriodAfterNoEngagementDays`: 21
- `maxImpressionsPerUserPerMonth`: 15
- `suppressionPeriodAfterClickDays`: 45
- `retentionDays`: 90 (per-reward storage housekeeping; must exceed click suppression)

Selection picks the first eligible reward. Campaigns that show a carousel include the remaining visible rewards after the selected one.

``Delight/resetDailySuppressionState()`` clears today's slots only; ``Delight/clearLocalData()`` wipes everything including the SDK token.

## Privacy

- `PrivacyInfo.xcprivacy` ships with the SDK. No host-app declarations are required for SDK behavior.
- On claim, the SDK sends the customer email and order ID to record the reward. The manifest declares those as email address and purchase history, linked to the user, not used for tracking, for app functionality. It also declares UserDefaults (`CA92.1`), because reward history and the local token are stored there and are readable only by the app.
- The SDK does not use any APIs requiring App Tracking Transparency.
- The SDK does not access IDFA, advertising identifiers, or device fingerprinting.

## Error Handling

If the API is unreachable, returns an error, or configuration is invalid, the SDK fires the error callback and does not display the popup.

## Topics

### Swift API

- ``Delight``
- ``DelightRequestPayload``
- ``DelightCallbacks``
- ``DelightPopupPresenter``
- ``DelightPopupView``

### Objective-C Bridge

- ``DelightObjC``

### API Mapping (Swift ↔ Objective-C)

- Initialize: ``Delight/initialize(brandName:locale:cdnBaseURL:useBundledConfig:ignoreDailyCooldownHours:consentGranted:)`` ↔ `+[DelightObjC initialize:locale:ignoreDailyCooldownHours:completion:]`
- Reset daily slots: ``Delight/resetDailySuppressionState()`` ↔ `+[DelightObjC resetDailySuppressionState]`
- Show popup: ``Delight/showRewardPopup(_:callbacks:)`` ↔ `+[DelightObjC showRewardPopup:email:userToken:onImpression:onPrimaryClick:onDismiss:onError:]`
- The previous Objective-C selector, without `onOverlayMinimised` and `onGiftIconTapped`, still shows the popup. Those callbacks are nil.
- Dismiss: ``Delight/dismiss()`` ↔ `+[DelightObjC dismiss]`
