# Connect an app to AppAbacus

Measure how many installations are on each step of a free allowance. If someone plays on Monday, Tuesday and the following Saturday, they are on **Day 3**. Opening the app twice on Saturday still counts as one day.

## 1. Define the event

1. Sign in to the dashboard with Google. Under **All apps**, select **Add app** and start with an empty app. Choose **Sandbox**.
2. In **Custom events**, choose **New event**. Name it **Days played**, confirm the key is `days_played`, choose **Usage days** and set the goal to **7**.
3. Open **Setup & keys**. Swift defaults to **Automatic (both keys)**. Configure the app ID and both permanent write keys once. For fixed Sandbox tests, select **Sandbox only** and use the endpoint, sandbox write key and namespace. SDK clients never need Google credentials.

For an agent implementing this, provide the target platform, the exact action that consumes one free day, and the values from **Setup & keys** through the project's configuration. Keep sandbox and live settings separate.

For Swift integrations through MCP, follow `swiftSetup` in `get_sdk_config` for the automatic initializer and package download. If permanent keys are missing, check `list_apps.permissions.configureProduction` and follow `productionSetup` to install them with `prepare_production_config`. The owner can enable **Configure production builds** in **AI agents → Edit access**. Keep keys out of chat and source control. Use the temporary MCP key only in a fixed Sandbox test build. Never ship it.

## 2. Install one SDK

**Swift** · In Xcode choose **File → Add Package Dependencies**, enter the URL below and select version `0.8.0` or later. Add the `AppAbacus` product to your app target. The [Swift guide](Swift.md) shows both initializers and the local package option.

```text
https://github.com/App-Abacus/appabacus-sdk.git
```

**JavaScript** · Install `@prof-sd/appabacus` directly from the tagged GitHub release. For browser apps on another origin, the collector operator must allow your website origin.

```sh
npm install https://github.com/App-Abacus/appabacus-sdk/archive/refs/tags/0.6.0.tar.gz
```

For Kotlin, Flutter or React Native see the [mobile guide](Mobile.md). Follow the [Swift guide](Swift.md) or [JavaScript guide](JavaScript.md) for initialization and working examples. Use one SDK instance per app and environment.

## 3. Record qualifying usage

For Swift, follow the [usage policy and Settings example](Swift.md). Automatic reporting requires both rules to allow opt-out. Unknown rules require an explicit choice. Turn on **Include detailed reports** in Sandbox to test usage days, properties and progress. Manual clients must wait for permission. Call `active()` on activation unless the SwiftUI modifier handles it. Call the usage-day method when your app actually consumes a free day, such as on completing a session. A launch alone should count only if that is how your app defines a day of usage.

```swift
try await analytics.usageDay("days_played", goal: 7)
```

```js
await analytics.usageDay('days_played', 7)
```

The SDK advances up to the goal. Your app remains responsible for purchase checks, access and entitlements. The reporting server does not enforce the paywall.

## 4. Check the result

- In **Setup & keys**, select **Send sandbox test** once to verify the connection. Each click simulates a fresh installation.
- To test a single installation, use **Playground**. Record the event twice today, skip a week, record again, advance one day and record, then skip a week and record. The installation should now be on Day 4.
- In **Overview**, select **Days played → Current step → All time**. The Day 4 column counts installations whose latest reported step is exactly 4. **At least** also includes those who passed it.
- To keep that number visible, choose **Dashboards → New dashboard → At a specific step**, choose the event and step 4, then save.
- Test the actual client in Sandbox. Confirm a second call on the same local day leaves the position unchanged.
- With automatic Swift setup, development, TestFlight and unknown installs use **Sandbox**. App Store installs use **Live**. The SDK selects the matching key and namespace on each launch. Confirm the first store report in **Live → Debugger**.
- Single-key clients stay on the configured environment. For those clients, change the key and namespace together when shipping to production.

## Other custom events

| Measurement | When to call | Result |
| --- | --- | --- |
| Usage days | Once or more on each qualifying day | One advance per distinct local date |
| Action progress | After each qualifying action | One advance per call |
| Highest step | When a level or milestone is reached | Highest reported step, starting at 1 |
| Event count | On each occurrence | Daily totals |

To see progress through purchase in one chart, use **Highest step** with named milestones. For example, steps 1–7 are usage days, 8 is paywall viewed and 9 is purchase confirmed. Report the step from your app's own state. A jump from 3 to 9 counts toward **At least 8**, even if the paywall was skipped. Separate event keys cannot be joined into an individual history.

## Custom event properties

Send key/value pairs on any custom event. Create the event once. Its property keys and values appear automatically after the first accepted report. There is no separate property registration.

For example, create `workout_completed` as **Event count** and call this each time a workout finishes. Use your app’s actual day number.

```swift
try await analytics.track("workout_completed", properties: [
    "day": dayNumber, "difficulty": difficulty, "bonus": isBonus
])
```

```js
await analytics.track('workout_completed', {
  day: dayNumber, difficulty, bonus: isBonus
})
```

- `track` and `count` do the same thing. Each call counts once. A retry with the same receipt counts once across all properties.
- To see both the current free day and a history of day counts under a single key, create `day_completed` as **Highest step** with final step 7 and step label Day. Call `try await analytics.reach("day_completed", step: dayNumber, goal: 7, properties: ["day": dayNumber])` or `await analytics.reach('day_completed', dayNumber, 7, { day: dayNumber })`. Going from 4 to 6 adds counts for 4 and 6 only. Current step moves to 6. Repeating 6 has no effect.
- `usageDay`, `increment` and `reach` include properties only when progress advances. Activity reports stay separate.
- Use **Playground → Add property** to test key/value pairs. **Setup & keys** generates examples. In **Overview**, pick the event and use **Property breakdown** to switch between keys. Save a chart with **Dashboards → Property breakdown** or download a CSV.
- Each breakdown counts accepted event reports, including repeats on count events. The share uses all reports for that event in the chosen period. Reports without the key appear as **Not provided**. Each key is aggregated independently, so you cannot reconstruct a workout or join properties later.

Values can be JSON strings, numbers, booleans, null, arrays or objects. A numeric 4 and the string "4" have separate counts. A list or object counts as a single value. Use stable, nonempty keys and consistent types. Keep the entire report within 4,096 characters and nesting within 32 levels.

**Privacy** · Values are visible in reports, downloads and authorized agent analytics. Send broad categories. Omit identifiers, names, private text, health data and secrets. Avoid unique values such as timestamps. The collector cannot tell whether an arbitrary value is personal.

## Audience and retention

Keep the same namespace when updating to SDK 0.5.0. No event definitions or method signatures need to change. After permission, call `active()` on every activation and again if use continues across a UTC date boundary. The SDK handles same-day repeats. Custom events alone do not generate activity reports.

Open **Audience** in the corresponding app and environment. All dates here use UTC. Usage-day progress still follows qualifying local dates.

- **New and returning** splits daily active installations by whether this is the installation's first reported day. Opening the app several times today still counts once. A return requires activity on an earlier date.
- **7-day and 30-day active** counts each installation once over the trailing window, including the selected day. The SDK reports the gap since the previous active day. This allows the collector to count only the first appearance inside each window.
- **Events per active installation** divides all accepted custom reports that day by the number of active installations. It is unavailable on days with no activation reports.
- **Retention** measures activity exactly 1, 7 or 30 UTC days after first activity. For example, an installation first active on May 1 qualifies for Day 7 on May 8. The rate becomes available on May 9. The selected range covers completed return dates through yesterday. Each rate divides total returns by eligible new installations.
- **Event participation** counts each installation once per event per UTC day. Three reports of `workout_completed` from one installation mean three reports and one unique installation, even with different property values. Progress events count only when they advance. Daily unique counts cannot be added to get unique installations for a longer period.

To compare daily returns across apps, open **All apps** and pick **Returning installs**. In **Dashboards**, choose **Returning installs** as a source or pick a custom event and select **Daily unique installs** as the chart type.

Existing activity reports support the new and returning split. Older reports lack the additional signals needed for rolling activity, event participation and retention. An asterisk marks partial counts and a dash means unavailable. Participation averages use measured reports only. Only new installations with a known first activity date in 0.5.0 or later enter retention cohorts. Delayed delivery can revise prior dates.

The SDK keeps the last activity date and latest accepted date per event locally. It also keeps the first activity date until the first activation at or after Day 30. The collector receives flags and day intervals alongside ordinary reports. It stores aggregate counts without a shared device identifier. The SDK does not call Apple's App Tracking Transparency API or read the advertising identifier. Review your app's own consent and disclosure requirements.

## Ordered funnels, releases and diagnostics

Use **Funnels → New funnel** to create two to 32 consecutive steps. Record each with the same event key and the one-based step. Unlike a highest-step event, a funnel rejects jumps. On an upgrade, start with new journeys only. Never backfill missed steps. The final step is the conversion. Selecting a paywall shows how many entries are in the two immediately preceding steps. Anyone who started in the selected period is included, even if still progressing. Mean duration uses UTC date differences among finishers.

```swift
try await analytics.reach("upgrade_path", step: currentStep, goal: 3)
```

```js
await analytics.reach("upgrade_path", currentStep, 3)
```

Check **Debugger** for up to 60 recent sandbox attempts from the past day. There are no live event payloads in the feed. For missing results, verify the key and environment, call `active()` after permission, then check the SDK queue and the event key.

SDKs send a platform and version string such as `swift/0.8.0` so Debugger can flag old builds. Swift includes the bundle release for detailed and legacy manual reports. Other clients can provide a `release` string like `1.2 (42)`. In **Releases**, activity and events use the reporting version. Day 1, 7 and 30 retention uses the release at first activity, including when an installation updates. Seven-day funnel conversion uses entry release and only cohorts whose seventh UTC day has ended. The first release is kept locally until the last retention milestone.

## Privacy checklist

- List activity, product interaction and the version or build if reported. Review every property and whether it can identify someone.
- For funnels, disclose event-specific progress, first step date and duration. For optional purchase events, include purchase information and product categories. Never report transaction IDs or receipts as properties.
- Explain your analytics purpose, retention, withdrawal and contact process. The server keeps aggregate metrics, one rotating receipt per progress stream and retry digests for up to 30 days. Manual clients start disabled. Swift clients with a usage policy honor the host rules and the saved choice. The SDK provides no shared installation identity.
- Reassess disclosures when adding a new event, custom property or integration.

## Delivery and privacy

Active installations are counted per UTC date. Usage days follow the local calendar. An installation can be counted again after a reinstall or reset. Keep personal information, advertising IDs, account IDs and health details out of events. The SDK sends only explicit reports and rotates event-specific receipts.

Handle network failures without interrupting gameplay. Call `flush()` to retry pending reports without repeating a business action. Call `disable()` on withdrawal to clear local state and pending reports. Previously collected aggregates remain.

## HTTP reference

For a client without a supported SDK, send one JSON object to `POST https://dashboard.example.com/v1/report` with `Content-Type: application/json` and `X-Write-Key`. Replace the example host with your collector. Use a fresh random UUID v4 for each report, the same UUID on retry, and the current UTC date in YYYY-MM-DD format.

```json
{
  "event": "days_played",
  "day": "YYYY-MM-DD",
  "id": "NEW_UUID_V4",
  "value": 1,
  "dailyFirst": true,
  "properties": { "day": 1, "difficulty": "easy" }
}
```

- Optionally include `release` on any report. Use an alphanumeric first character and up to 48 ASCII letters, digits, dots, plus signs, underscores, parentheses, spaces or hyphens. On a retention milestone only, include the locally remembered `initialRelease` when known.
- Progress reports use an integer `value`. Omit `previous` at the first step, then send the prior accepted UUID as `previous`. Submit in order. Usage days and action progress advance by one. Highest step can skip ahead. The caller deduplicates local days.
- Event counts omit `value` and `previous`. For any custom event, optionally set `dailyFirst` to true on the first accepted report for that event on this UTC date and false on repeats. Serialize delivery and retain the same body on retries. Omit the field if unknown.
- Activity uses `event` set to `$active` and a boolean `first`, true on the first activation report only. Send at most one activity report per UTC day.
- On activity reports, set `gap` to the number of UTC dates since the last measured activity, capped at 30. Use 30 for the first measured report, including on upgrade. Set `first` to false for an existing installation. Include `retentionDay` only when exactly 1, 7 or 30 days have elapsed since known first activity. For example, a return one week after first activity, last active two days ago, uses `{"event":"$active","id":"NEW_UUID_V4","day":"YYYY-MM-DD","first":false,"gap":2,"retentionDay":7}`.
- HTTP 200 indicates acceptance. A true `duplicate` means the report was already applied. A lost response can be retried with the same body. Reports expire after 30 days.
- Check the key on 401, the browser origin on 403, and event configuration on 400, 404 or 410. A 409 indicates an invalid progress transition. Back off and retry on 429 or server errors. Keep custom fields inside the optional `properties` object. The top-level `day` is the UTC date. `properties.day` is your own variable.
