# The iPhone and Mac apps

The iPhone, iPad and Mac apps show the server's web app in a web view. Their screens are the web app's screens, so a deploy of the server changes them without a new build of the app, a TestFlight upload or App Review. Apple allows an app to load new web content; what it may not download is native code. Notebook's apps work the same way (`awestley/notebook-app`, `docs/UPDATES.md`).

What stays native, because a web page cannot do it:

| Part | Files |
| --- | --- |
| Signing in: Sign in with Apple on iPhone and iPad, the server's web sign-in in a browser sheet on a Mac, the local workspace in Debug builds | `SignIn.swift`, `Store.swift` |
| Siri and Shortcuts: add, complete, snooze, move and open tasks, and Apple's reminders schema | `Intents.swift`, `ReminderIntents.swift`, `TaskEntity.swift` |
| Spotlight | `Spotlight.swift` |
| Notifications through Apple's push service, with Complete, Snooze and follow-up answers | `Notifications.swift`, `NotificationService/` |
| Alarm-style reminders on iPhone and iPad (AlarmKit) | `Alarms.swift` |

`Shell.swift` holds the web view, the page's messages to the app and the Mac title bar strip.

## Signing the web view in

The app signs in itself and keeps a `native` bearer token in the Keychain, which Siri, Spotlight and notifications use when the app is not running. The web view needs a cookie session of its own. When the page finds no session, it asks the app (`signIn`), and the app hands over its session through a one-time code:

```
App                                    Server
 │ POST /auth/web-handoff {name}  (Bearer, native credential only)
 │◄──────────── code (one use, 60 seconds)
 │ web view loads GET /auth/web-handoff?code=…
 │                                     │ new web session "iPhone / iPad app" or "Mac app"; cookie; 303 to /
```

The token never enters the page or an address; the code is useless after one use or a minute. Each handoff is a separate session in Settings › Sessions, and lasts 30 days like any web session. Signing out in the web app ends the page's session, then tells the app (`signedOut`), which ends its own session, forgets the web view's cookies and shows its sign-in card. When the app's own session ends (a 401), it shows the sign-in card too.

## The page and the app

The app adds `window.tasksNative` before the page's scripts run (`web/src/native.ts`). Only the server's own page, in the main frame, is answered.

| Page asks | The app |
| --- | --- |
| `signIn` | Hands its session to the web view, or shows its sign-in card |
| `signedOut` | Signs out and forgets the web view's session |
| `changed` (at most every 5 seconds) | Refreshes Spotlight, the badge and alarms from the server, 2 seconds later |
| `pushState`, `enablePush`, `disablePush` | This device's notifications, shown in the web app's notification settings in place of Web Push |

The app opens places in the page: notifications carry the same `url` as a web notification (`/?task=…`, `/?deepthink=checkin`, `/#/project/…`), and Siri's Open Task opens `/#/task/<id>`. A `#` address moves the page without reloading it.

On a Mac the page runs up under the traffic lights. The app sets `--native-top` (28px on a Mac, the status bar on iPad) and the desktop layout starts its sidebar and top bar below it; a transparent strip over the top of the window moves it. Links to other sites, and links that open a new window, open in the browser. The microphone is granted to the server's own page, for adding tasks by voice; the system still asks the first time.

## Deploys

Every page, in a browser or in the apps, notices a new deploy (`web/src/appUpdate.ts`). Vite names each built file by its content, so the scripts and stylesheets `index.html` loads identify a build. The page fetches `./` 15 seconds after it starts, every 2 minutes, when it comes back into view (at most every 30 seconds) and when it goes online, and compares the list with its own. A backend-only deploy keeps the list, so nothing reloads.

When the build differs, the page reloads by itself if nobody is using it: hidden (the app in the background, another window in front), or no input for a minute with no text field focused and no dialog open. Otherwise it shows **Update ready** with **Reload**, and reloads the next time it is hidden. Queued changes are saved to the outbox before it reloads.

The hosted server deploys from `main`, so a web change reaches the apps when it is released (a merge of `dev` into `main`). A new build of the apps is needed only for the native parts above, the app's sign-in card, new permissions or entitlements, or a change to the bridge that the page relies on. Keep the page working with the apps already installed: check `native` before calling a new op, and treat an unknown op's rejection as "not available".

## Limits

- Opening the app with no network shows "Can't reach" and the server's name, with Retry and Sign out. It, which retries every 5 seconds and when the network returns. The web view does not keep an offline copy of the page on iPhone, because WebKit runs service workers in apps only for App-Bound Domains, which would fix the server's address in the app.
- Siri's "this task" for the task on screen is gone: a web page cannot annotate what it shows for Siri. Siri finds tasks by name through Spotlight as before.
- The space Siri adds tasks to is the one last chosen in the app before this change; the web app's space switch does not tell the app.
- Handoff between devices is gone with the native task view.
