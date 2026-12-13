# Connect an app to AppAbacus

Measure how many installations are on each step of a free allowance. If someone plays on Monday, Tuesday and the following Saturday, they are on **Day 3**. Opening the app twice on Saturday still counts as one day.

## 1. Define the event

1. Sign in to the dashboard with Google. Under **All apps**, select **Add app** and start with an empty app. Choose **Sandbox**.
2. In **Custom events**, choose **New event**. Name it **Days played**, confirm the key is `days_played`, choose **Usage days** and set the goal to **7**.
3. Open **Setup & keys**. Copy the endpoint, sandbox write key and namespace. Keep a stable namespace per app and environment, even when rotating keys. SDK clients never need Google credentials.

For an agent implementing this, provide the target platform, the exact action that consumes one free day, and the values from **Setup & keys** through the project's configuration. Leave placeholders if configuration is missing. Keep sandbox and live settings separate.

## 2. Install one SDK

**Swift** · In Xcode choose **File → Add Package Dependencies** and enter the URL below. Select version `0.4.0` and add the `AppAbacus` product to your app target.

```text
https://github.com/Prof-SD/appabacus-sdk.git
```

**JavaScript** · Install `@prof-sd/appabacus` directly from the tagged GitHub release. For browser apps on another origin, the collector operator must allow your website origin.

```sh
npm install https://github.com/Prof-SD/appabacus-sdk/archive/refs/tags/0.4.0.tar.gz
```

Follow the [Swift guide](Swift.md) or [JavaScript guide](JavaScript.md) for initialization and working examples. Use one SDK instance per app and environment.

## 3. Record qualifying usage

Enable the SDK only after the host app has permission. Call `active()` when the app becomes active. Call the usage-day method when your app actually consumes a free day, such as on completing a session. A launch alone should count only if that is how your app defines a day of usage.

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
- Test the actual client in Sandbox. Confirm a second call on the same local day leaves the position unchanged. Switch the key and namespace together to **Live** only for the release build.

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
  "properties": { "day": 1, "difficulty": "easy" }
}
```

- Progress reports use an integer `value`. Omit `previous` at the first step, then send the prior accepted UUID as `previous`. Submit in order. Usage days and action progress advance by one. Highest step can skip ahead. The caller deduplicates local days.
- Event counts omit `value` and `previous`. Activity uses `event` set to `$active` and a boolean `first`, true on the first activation report only. Send at most one activity report per UTC day.
- HTTP 200 indicates acceptance. A true `duplicate` means the report was already applied. A lost response can be retried with the same body. Reports expire after 30 days.
- Check the key on 401, the browser origin on 403, and event configuration on 400, 404 or 410. A 409 indicates an invalid progress transition. Back off and retry on 429 or server errors. Keep custom fields inside the optional `properties` object. The top-level `day` is the UTC date. `properties.day` is your own variable.
