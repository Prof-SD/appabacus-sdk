# Android, Flutter and React Native

Use a separate client for each app and environment. Set your endpoint to `https://dashboard.example.com/v1/report`. Replace the example host with your collector. Copy the key and stable namespace from **Setup & keys**, or ask your agent for the sandbox SDK configuration. The clients start disabled. Enable only after permission, then call `active()` on activation and when a session crosses midnight UTC. Supply a non-identifying release label such as `1.2 (42)` for comparisons.

## Kotlin for Android

Use Android API 26 or later and add the Internet permission to the application manifest. Add the [Kotlin source](https://raw.githubusercontent.com/App-Abacus/appabacus-sdk/0.6.0/kotlin-sdk/AppAbacus.kt) to your app module under `src/main/java/xyz/appabacus/`. This source distribution uses Android's built-in org.json and java.time. Keep the file private, dedicated to this namespace and excluded from backups. Calls are synchronous. Run them on a worker thread, never the UI thread.

```kotlin
import xyz.appabacus.AppAbacus
import java.io.File

val analytics = AppAbacus(endpoint, writeKey,
    File(context.noBackupFilesDir, "appabacus-$namespace.json"),
    release = "1.2 (42)")
// On a worker thread after permission
analytics.enable()
analytics.active()
// At the point of use
analytics.track("workout_completed", mapOf("day" to 4))
analytics.usageDay("days_played", 7)
analytics.reach("upgrade_path", 1, 3)
```

## Flutter and Dart

Add the Git dependency to pubspec.yaml and run `flutter pub get`. This client uses dart:io on mobile and desktop. For the web use the JavaScript SDK.

```yaml
dependencies:
  appabacus:
    git:
      url: https://github.com/App-Abacus/appabacus-sdk.git
      ref: "0.6.0"
      path: flutter-sdk
```

```dart
import 'dart:io';
import 'package:appabacus/appabacus.dart';

// Pass a private, persistent file excluded from backups.
final analytics = AppAbacus(endpoint: Uri.parse(endpoint),
  writeKey: writeKey, file: File(privatePath), release: '1.2 (42)');
analytics.enable();
await analytics.active();
await analytics.track('workout_completed', properties: {'day': 4});
await analytics.usageDay('days_played', 7);
await analytics.reach('upgrade_path', 1, 3);
```

## React Native

Install the same tagged npm archive as the browser SDK. Provide your app's asynchronous string storage, a cryptographically random UUID v4 function, and AppState. The following example uses AsyncStorage and Expo Crypto. Provide a modern URL implementation and fetch with AbortController.

```sh
npm install https://github.com/App-Abacus/appabacus-sdk/archive/refs/tags/0.6.0.tar.gz
npx expo install @react-native-async-storage/async-storage expo-crypto
```

```js
import { NativeAppAbacus } from '@prof-sd/appabacus/react-native'
import { AppState } from 'react-native'
import AsyncStorage from '@react-native-async-storage/async-storage'
import * as Crypto from 'expo-crypto'

const analytics = new NativeAppAbacus({
  endpoint, writeKey, namespace, release: '1.2 (42)',
  storage: AsyncStorage, uuid: () => Crypto.randomUUID(), appState: AppState
})
analytics.enable()
const stop = analytics.observeActivity()
await analytics.track('workout_completed', { day: 4 })
await analytics.usageDay('days_played', 7)
await analytics.reach('upgrade_path', 1, 3)
// On withdrawal
stop()
await analytics.disable()
```

## Verification and delivery

Create each event before using it. Run the app with the sandbox key and check **Debugger** for reports and issues. A count event accepts properties on every occurrence. Use `increment` for an action goal, `usageDay` on qualifying local days and `reach` for one-based steps. For ordered funnels, report consecutive steps using one funnel key. Never infer a missed step.

Keep failures outside the critical path. A failed network call can leave a report queued. Call `flush()` or `active()` to retry without repeating business actions. Queued reports expire after 30 days. On withdrawal call `disable()` to clear local state and queued reports. Reports already delivered remain aggregated. Avoid identifiers, private text and sensitive data in properties. Activity enables daily counts and Day 1, 7 and 30 retention.
