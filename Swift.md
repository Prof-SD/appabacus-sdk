# Swift SDK

Use one `AppAbacus` actor for the lifetime of the app. The package supports iOS 15+ and macOS 12+ with Swift tools 5.9 or newer. Google sign-in is for the dashboard only.

## Install with Xcode

In Xcode choose **File → Add Package Dependencies** and enter `https://github.com/App-Abacus/appabacus-sdk.git`. Select Swift SDK 0.8.0 or later and add **AppAbacus** to your app target. This version supports both automatic and fixed environments.

For a local installation, download **Swift package** from **Setup & keys**, unzip it and use **Add Local** to select the folder containing `Package.swift`.

For a Swift package manifest, include these entries in your package and target dependencies.

```swift
.package(url: "https://github.com/App-Abacus/appabacus-sdk.git", exact: "0.8.0")
```

```swift
.product(name: "AppAbacus", package: "appabacus-sdk")
```

## App usage policy

Pass your app's current Apple and local requirements on each launch. Neither app distribution nor a device's location or ATT settings determine these rules. Review [App Review Guidelines 5.1](https://developer.apple.com/app-store/review/guidelines/#privacy) and the [developer agreement §3.3.3](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/) for your app, audience, storage, recipients and purposes.

| Host decisions | First use with no saved choice |
| --- | --- |
| Both `.optOutAllowed` | Basic usage starts on activation. A notice offers Turn off and Dismiss. Dismiss never counts as consent. |
| Either `.unknown` or `.optInRequired` | The first-use notice offers Share and Don’t share. Nothing reports until the person chooses Share. |
| Either `.disabled` | Reporting is blocked even with earlier permission. The Settings switch is unavailable. |

**Basic usage** includes active days, new and returning installations, activity gaps, retention milestones and daily participation for Event count keys in `countEvents`. The default list is empty. The SDK strips properties from these counts. Reports carry the SDK version, UTC date and a fresh retry UUID. Call `count` for a reviewed session start or feature completion when those totals matter. Both rules must cover this measurement to permit automatic reporting.

**Detailed reports** start off. Set `offersDetails: true` to offer a second opt-in in Settings. Only after that additional choice can the SDK report progress (including usage days), funnels, unlisted events, properties, release labels and purchases. Never send personal information. Supply your own disclosure covering data, purposes, recipients, retention and withdrawal. The bundled privacy manifest covers basic product interaction. Review your final app privacy report for purchases, custom properties and other data you send.

## Automatic selection for App Store releases

In **Setup & keys → Swift**, **Automatic (both keys)** is the default. Use the endpoint, app ID and both permanent write keys from the same app. Supply the values through your build configuration. Keep keys out of source control and chat. To try the usage example below, create `days_played` as **Usage days** with goal 7.

Initialize once on each launch with your app’s current rules and reviewed event keys. Calling `try await makeAnalytics()` without arguments requires opt-in. You can promote the same build from TestFlight to the App Store without changing the keys.

| Installation | Reports |
| --- | --- |
| Development, Simulator or TestFlight | Sandbox |
| App Store or Mac App Store | Live |
| Unknown source or unavailable verification | Sandbox |

```swift
import Foundation
import AppAbacus

func makeAnalytics(
    apple: AppAbacus.UsagePolicy.Rule = .unknown,
    localLaw: AppAbacus.UsagePolicy.Rule = .unknown,
    approvedCounts: Set<String> = [],
    previousChoice: Bool? = nil
) async throws -> AppAbacus {
    let policy = AppAbacus.UsagePolicy(apple: apple, localLaw: localLaw,
        countEvents: approvedCounts, offersDetails: true)
    return try await AppAbacus(
        endpoint: URL(string: "https://dashboard.example.com/v1/report")!,
        appID: "YOUR_APP_ID",
        sandboxWriteKey: "YOUR_SANDBOX_WRITE_KEY",
        liveWriteKey: "YOUR_LIVE_WRITE_KEY",
        usagePolicy: policy, previousChoice: previousChoice
    )
}
```

The SDK checks [the installation source](https://developer.apple.com/documentation/marketplacekit/appdistributor/current) on supported iPhones and iPads. Otherwise it checks the [verified StoreKit app transaction](https://developer.apple.com/documentation/storekit/apptransaction/shared) on iOS 16+ and macOS 13+. On iOS 15 it looks for a production receipt on the device. On macOS 12 it also checks the Mac App Store signature. The SDK never sends Apple receipts or transaction identifiers to the collector. If detection fails, it uses Sandbox for that launch and checks again next launch.

Use the dashboard app ID without a suffix. The SDK selects the write key and the matching `YOUR_APP_ID-sandbox` or `YOUR_APP_ID-live` namespace together. The two environments keep separate reports and share one privacy choice. TestFlight reports stay in Sandbox. Keep the app ID stable when rotating keys. In automatic mode, withdrawing consent with `disable()` clears local data for both environments.

### SwiftUI controls

Keep one client for your app and its Settings screen. Attach the modifier once to the root view. It handles the notice, opt-in, activation and UTC rollover. Place the Settings component inside the app's Settings form. Provide your published privacy policy URL.

```swift
import SwiftUI
import AppAbacus

struct ExampleRoot: View {
    let analytics: AppAbacus
    let privacyURL: URL

    var body: some View {
        NavigationView {
            NavigationLink("Settings") {
                Form {
                    AppAbacusUsageSettings(analytics, privacyURL: privacyURL)
                }
                .navigationTitle("Settings")
            }
        }
        .appAbacusUsage(analytics, privacyURL: privacyURL)
    }
}
```

For UIKit or custom controls, observe `await analytics.usageUpdates()` or inspect `await analytics.usageStatus`. Use `showNotice` and `mode` to present a nonblocking notice for `.automatic` or an affirmative choice for `.awaitingChoice`. Connect the main switch to `try await analytics.setUsageEnabled(value)`. Dismiss an automatic notice with `try await analytics.dismissUsageNotice()`. Only call `try await analytics.setDetailedReportsEnabled(value)` after a separate choice. Report activation with `active()` after enabling and on foreground entry. Handle storage errors without blocking normal use.

### Policy changes and migration

Pass the host's existing choice to `previousChoice` on first migration. Use `false` for a refusal, `true` only for valid permission covering the same usage, or `nil` for no decision. If a previous refusal cannot be distinguished from no decision, keep that installation off until the person chooses. The SDK can't recover choices held by an older host. A saved SDK decision takes priority over later migration arguments. The first managed launch clears legacy queues and progress from both reporting environments.

Call `try await analytics.updateUsagePolicy(newPolicy)` before further activity if the host's rules change. A switch from automatic to opt-in pauses reporting unless there was an explicit opt-in. Change the policy's `version` for new purposes or recipients. A changed version or approved count set invalidates old grants and clears pending data. Refusals persist across updates, write-key rotations and distribution channels. Turning off reporting clears local measurement state and pending reports in both environments. Previously delivered reports remain.

## Fixed environment

For a Sandbox-only build, select **Sandbox only** and call `try makeSandboxAnalytics(policy: policy)`. Managed clients need a stable namespace. This initializer always uses the supplied key, even after publication. Existing apps must adopt the two-key initializer and ship an update to switch automatically.

For MCP verification, use the temporary `writeKey` and `namespace` from `get_sdk_config` with this fixed initializer in a local test build. The `swiftSetup` field describes the automatic release setup. If permanent keys are missing, check `list_apps.permissions.configureProduction` and follow `productionSetup` to install them with `prepare_production_config`. If disabled, the owner can enable **Configure production builds** in **AI agents → Edit access**. Never request keys in chat. Never ship the temporary key or pass it as `sandboxWriteKey`.

```swift
func makeSandboxAnalytics(policy: AppAbacus.UsagePolicy) throws -> AppAbacus {
    try AppAbacus(
        endpoint: URL(string: "https://dashboard.example.com/v1/report")!,
        writeKey: "YOUR_SANDBOX_WRITE_KEY",
        namespace: "YOUR_APP_ID-sandbox",
        usagePolicy: policy
    )
}
```

## Report at the right time

Handle initialization failure without blocking the app. A policy-managed client applies its rules automatically. Calling the legacy `enable()` cannot override a managed choice. Existing manual integrations without a policy still start disabled and must manage permission themselves. Once you manage a namespace, always pass a policy. To test the usage-day example, turn on **Include detailed reports** in your Sandbox build.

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

Detailed and legacy manual reports include the bundle version when available. Pass `release: nil` to omit it. Legacy clients can attach `.appAbacusActivity(analytics)` for automatic activity. Managed apps should attach only `.appAbacusUsage(analytics)`.

After a successful new StoreKit purchase, `try await analytics.purchase("purchase_completed", result: result)` accepts a StoreKit verification result. It sends the product identifier on a count event for verified, non-revoked transactions only. Handle restores, renewals and transaction deduplication in your app. Keep entitlement checks and transaction finishing independent of analytics. For a funnel, advance its final step explicitly via `reach` after the purchase is verified.

## Audience and retention

SDK 0.5.0 adds daily participation for each event. For example, three calls to `track` for the same event on one installation today add three reports and one unique installation. Properties keep their usual report counts.

Call `active()` on each activation and if a session continues into another UTC date. Repeated calls on one UTC day count once. **Audience** shows new and returning installations, rolling 7-day and 30-day activity and returns exactly 1, 7 or 30 UTC days after first activity. Usage-day progress still follows qualifying local dates.

Keep the same namespace when upgrading. Measurements use local dates and flags without a shared device identifier. First-use retention starts with new installations using 0.5.0 or later. Clearing local data or reinstalling can count the same person again.

## Retry and withdrawal

A failed network delivery stays queued. Retry with `try await analytics.flush()` or on the next activation without repeating the action. Reports expire after 30 days. A rejected or expired progress report clears that event's pending chain.

Call `try await analytics.disable()` on withdrawal to cancel delivery and clear local progress and pending reports. Do not include any personal or sensitive data in keys. Each event has a separate rotating receipt.

Use HTTPS on physical devices. The localhost endpoint is for the same Mac and its iOS Simulator. Verify the first event under **Overview → Current step → All time**.
