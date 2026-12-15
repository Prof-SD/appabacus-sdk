# JavaScript SDK

The browser SDK is an ES module with TypeScript declarations and no runtime dependencies. No dashboard session is required to submit events.

## Install with npm

```sh
npm install https://github.com/App-Abacus/appabacus-sdk/archive/refs/tags/0.6.0.tar.gz
```

This installs the tagged GitHub release. Import the package by its name in your bundled web app. For a browser without a bundler, download `appabacus.mjs` from **Setup & keys**, serve it from your own site, and use `import { AppAbacus } from './appabacus.mjs'` instead.

## Configure the collector

In **Custom events** define `days_played` as **Usage days** with goal 7. Under **Setup & keys** choose **Sandbox**. Replace the example endpoint, write key and namespace below with your app's values.

For a website on another origin, the collector operator must list the site's exact origin in `TALLY_WEB_ORIGINS` and restart the server. For example, allow `https://game.example.com` without a trailing slash. This applies only to browser report submissions. Local development accepts localhost origins on the local collector.

## Initialize once

```js
import { AppAbacus } from '@prof-sd/appabacus'

const analytics = new AppAbacus({
  endpoint: 'https://dashboard.example.com/v1/report',
  writeKey: 'YOUR_SANDBOX_WRITE_KEY',
  namespace: 'YOUR_APP_ID-sandbox',
})

// Call once permission is granted on each load.
export async function startAnalytics() {
  analytics.enable()
  await analytics.active()
}

// Call at the point where a free usage day is consumed.
export async function onSessionCompleted() {
  await analytics.usageDay('days_played', 7)
}
```

Keep one instance for each app and environment. Handle failures outside the gameplay path. Call `active()` on each activation and when use continues across UTC days. Usage days advance once per distinct local date, stopping at the goal.

## Other measurements

After defining the corresponding keys, call each method only at its intended event.

```js
await analytics.increment('quests_completed', 10)
await analytics.reach('onboarding', 2, 4)
await analytics.count('shop_opened')
```

Use a secure context with Web Crypto and local storage. Use a stable namespace through key rotations, and separate namespaces for Sandbox and Live. A write key can be seen by the client and grants report submission only.

## Add properties

Pass an object as the last argument to any custom event method. For an **Event count** event called `workout_completed`, report each occurrence using `track` or its equivalent `count`.

```js
export async function completed(dayNumber, difficulty, bonus) {
  await analytics.track('workout_completed', { day: dayNumber, difficulty, bonus })
}
```

For a **Highest step** event, use `await analytics.reach('day_completed', dayNumber, 7, { day: dayNumber })`. The SDK includes properties on `reach`, `increment` and `usageDay` only when progress advances.

Use nonempty keys and JSON-compatible values. Keep the whole report within 4,096 characters and values within 32 nesting levels. No key setup is required. Select the event in **Overview → Property breakdown** to see counts per value. Values are visible in analytics and exports. Leave out private text, IDs, personal details and secrets.

## Release comparisons and automatic activity

Pass `release: '1.2 (42)'` in the constructor for release comparisons. Use an app-wide version, never a device value. After enabling, `const stop = analytics.observeActivity()` reports activity when visible, watches for foreground changes and checks for UTC rollover. Call `stop()` on teardown. For ordered funnels use `await analytics.reach('upgrade_path', 1, 3)` and report each successive step. See the [mobile guide](Mobile.md) for React Native.

## Audience and retention

SDK 0.5.0 adds daily participation for each event. For example, three calls to `track` for the same event on one installation today add three reports and one unique installation. Properties keep their usual report counts.

Call `active()` on each activation and if a session continues into another UTC date. Repeated calls on one UTC day count once. **Audience** shows new and returning installations, rolling 7-day and 30-day activity and returns exactly 1, 7 or 30 UTC days after first activity. Usage-day progress still follows qualifying local dates.

Keep the same namespace when upgrading. Measurements use local dates and flags without a shared device identifier. First-use retention starts with new installations using 0.5.0 or later. Clearing local data or reinstalling can count the same person again.

## Retry and withdrawal

The browser stores pending reports and retries in order on the next call. Use `await analytics.flush()` to retry without creating another action. Reports expire after 30 days. The queue holds up to 1,000 custom reports. An invalid or expired progress update drops the dependent chain.

Call `await analytics.disable()` to stop delivery and clear local state on withdrawal. This does not erase reports already received. The SDK omits credentials and referrer information. Keep personal data out of event names and labels.
