# Swift SDK

Use one `AppAbacus` actor for the lifetime of the app. The package supports iOS 15+ and macOS 12+ with Swift tools 5.9 or newer. Google sign-in is for the dashboard only.

## Install with Xcode

In Xcode choose **File → Add Package Dependencies** and enter `https://github.com/App-Abacus/appabacus-sdk.git`. Select Swift SDK 0.7.0 or later and add **AppAbacus** to your app target. This version supports both automatic and fixed environments.

For a local installation, download **Swift package** from **Setup & keys**, unzip it and use **Add Local** to select the folder containing `Package.swift`.

For a Swift package manifest, include these entries in your package and target dependencies.

```swift
.package(url: "https://github.com/App-Abacus/appabacus-sdk.git", exact: "0.7.0")
```

```swift
.product(name: "AppAbacus", package: "appabacus-sdk")
```

## Automatic selection for App Store releases

In **Setup & keys → Swift**, **Automatic (both keys)** is the default. Use the endpoint, app ID and both permanent write keys from the same app. Supply the values through your build configuration. Keep keys out of source control and chat. To try the usage example below, create `days_played` as **Usage days** with goal 7.

Initialize once on each launch with `try await makeAnalytics()`. You can promote the same build from TestFlight to the App Store without changing the keys.

| Installation | Reports |
| --- | --- |
| Development, Simulator or TestFlight | Sandbox |
| App Store or Mac App Store | Live |
| Unknown source or unavailable verification | Sandbox |

```swift
import Foundation
import AppAbacus

func makeAnalytics() async throws -> AppAbacus {
    try await AppAbacus(
        endpoint: URL(string: "https://dashboard.example.com/v1/report")!,
        appID: "YOUR_APP_ID",
        sandboxWriteKey: "YOUR_SANDBOX_WRITE_KEY",
        liveWriteKey: "YOUR_LIVE_WRITE_KEY"
    )
}
```

The SDK checks [the installation source](https://developer.apple.com/documentation/marketplacekit/appdistributor/current) on supported iPhones and iPads. Otherwise it checks the [verified StoreKit app transaction](https://developer.apple.com/documentation/storekit/apptransaction/shared) on iOS 16+ and macOS 13+. On iOS 15 it looks for a production receipt on the device. On macOS 12 it also checks the Mac App Store signature. The SDK never sends Apple receipts or transaction identifiers to the collector. If detection fails, it uses Sandbox for that launch and checks again next launch.

Use the dashboard app ID without a suffix. The SDK selects the write key and the matching `YOUR_APP_ID-sandbox` or `YOUR_APP_ID-live` namespace together. Upgrading from those namespaces preserves progress and queued reports separately. TestFlight reports stay in Sandbox. Keep the app ID stable when rotating keys. In automatic mode, withdrawing consent with `disable()` clears local data for both environments.

## Fixed environment

For a Sandbox-only build, select **Sandbox only** and call `try makeSandboxAnalytics()`. This initializer always uses the supplied key, even after publication. Existing apps must adopt the two-key initializer and ship an update to switch automatically.

For MCP verification, use the temporary `writeKey` and `namespace` from `get_sdk_config` with this fixed initializer in a local test build. The `swiftSetup` field describes the automatic release setup. Leave references to the owner's build settings if either permanent key is missing. Never ship the temporary key or pass it as `sandboxWriteKey`.

```swift
func makeSandboxAnalytics() throws -> AppAbacus {
    try AppAbacus(
        endpoint: URL(string: "https://dashboard.example.com/v1/report")!,
        writeKey: "YOUR_SANDBOX_WRITE_KEY",
        namespace: "YOUR_APP_ID-sandbox"
    )
}
```

## Report at the right time

Handle initialization failure without blocking the app. After permission is granted, call `await analytics.enable()` on each launch. The SDK starts disabled.

```swift
// Call on activation, and again if use continues across a UTC day.
func onActivation(_ analytics: AppAbacus) async throws {
    try await analytics.active()
}

// Call after the action that consumes a free usage day.
func onSessionCompleted(_ analytics: AppAbacus) async throws {
    try await analytics.usageDay("days_played", goal: 7)
}
```

Run those calls in a task and handle failures. Same-day repeats do not advance the usage-day event. After seven distinct local dates the client stays at step 7. Leave purchase enforcement in your app.

## Other measurements

Define each key with the matching measurement and goal first. These examples belong at separate points in your app.

```swift
try await analytics.increment("quests_completed", goal: 10)
try await analytics.reach("onboarding", step: 2, goal: 4)
try await analytics.count("shop_opened")
```

Use one-based milestone values. If you use a fixed environment, keep the namespace stable through key rotations and change both the key and namespace when switching environments.

## Add properties

Use real variables as key/value pairs. A single **Event count** event called `workout_completed` can report different days and difficulty levels. Use either `track` or `count` for that event.

```swift
func completed(_ analytics: AppAbacus, dayNumber: Int, difficulty: String, bonus: Bool) async throws {
    try await analytics.track("workout_completed", properties: [
        "day": dayNumber, "difficulty": difficulty, "bonus": bonus
    ])
}
```

The same optional `properties:` argument works on `usageDay`, `increment` and `reach`. For a **Highest step** event you can send `try await analytics.reach("day_completed", step: dayNumber, goal: 7, properties: ["day": dayNumber])`. The SDK reports only new advances for progress events.

Use JSON-compatible Swift values. For an existing JSON object, use `try AppAbacus.properties(json: jsonString)`. Keep the entire report within 4,096 characters and values within 32 nesting levels. No key setup is required. Select the event in **Overview → Property breakdown** to see counts per value. Values are visible in analytics and exports. Leave out private text, IDs, personal details and secrets.

## Release comparisons and StoreKit

Starting with SDK 0.6.0, enabled clients add the app's bundle version and build to reports when available. Pass `release: nil` to opt out or supply your own app-wide version string. In SwiftUI, attach `.appAbacusActivity(analytics)` to the root view for automatic activity and UTC rollover. Keep the explicit first `active()` call after permission if enabling while the scene is already active.

After a successful new StoreKit purchase, `try await analytics.purchase("purchase_completed", result: result)` accepts a StoreKit verification result. It sends the product identifier on a count event for verified, non-revoked transactions only. Handle restores, renewals and transaction deduplication in your app. Keep entitlement checks and transaction finishing independent of analytics. For a funnel, advance its final step explicitly via `reach` after the purchase is verified.

## Audience and retention

SDK 0.5.0 adds daily participation for each event. For example, three calls to `track` for the same event on one installation today add three reports and one unique installation. Properties keep their usual report counts.

Call `active()` on each activation and if a session continues into another UTC date. Repeated calls on one UTC day count once. **Audience** shows new and returning installations, rolling 7-day and 30-day activity and returns exactly 1, 7 or 30 UTC days after first activity. Usage-day progress still follows qualifying local dates.

Keep the same namespace when upgrading. Measurements use local dates and flags without a shared device identifier. First-use retention starts with new installations using 0.5.0 or later. Clearing local data or reinstalling can count the same person again.

## Retry and withdrawal

A failed network delivery stays queued. Retry with `try await analytics.flush()` or on the next activation without repeating the action. Reports expire after 30 days. A rejected or expired progress report clears that event's pending chain.

Call `try await analytics.disable()` on withdrawal to cancel delivery and clear local progress and pending reports. Do not include any personal or sensitive data in keys. Each event has a separate rotating receipt.

Use HTTPS on physical devices. The localhost endpoint is for the same Mac and its iOS Simulator. Verify the first event under **Overview → Current step → All time**.
