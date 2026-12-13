# Orgbots for iOS (native)

A native SwiftUI version of the Orgbots phone app — the same features as the Flutter app
in [`../`](../README.md), rebuilt for iOS 26 with the system's own controls: the Liquid
Glass tab bar (a sidebar on iPad), glass toolbars and composer, native lists, sheets,
context menus, swipe actions, search, pickers, QuickLook and haptics.

It talks to the same web server as the browser and the Flutter app, through the web
app's same-origin proxy (`https://your-server/rt/v1/...`). There is nothing new to deploy.

## Run it

You need Xcode 26 or newer (iOS 26 SDK) and a running Orgbots server.

```bash
open mobile/ios-native/Orgbots.xcodeproj
```

Pick an iPhone or a simulator and press Run. From the command line:

```bash
cd mobile/ios-native
xcodebuild -project Orgbots.xcodeproj -scheme Orgbots -destination 'generic/platform=iOS Simulator' build
```

The app talks to one server: the `ORGBOTS_SERVER` build setting (`Session.serverURL` in
`Core/Session.swift`), or `http://localhost:3000` without one; it opens straight on sign-in.

The bundle id is `dev.orgbots.app`, the same as the Flutter app, so only one of the two
can be installed on a phone at a time. Change it (and the team) in the target's Signing
settings to ship your own.

## How it is put together

```
Orgbots/
  App/          entry point, sign-in gate, connect and sign-in, the tab shell and library
                sheet, the Agents tab and Search
  Core/         API client (every endpoint), models, JSON, session + keychain,
                conversation polling and streaming drafts, appearance/mood, text helpers,
                notifications
  Design/       palette, shared components, markdown text, images behind the session
  Bot3D/        the 3D robot heads (live and list pictures)
  Features/     one folder per area: Chats, Chat, BotDetails, NewBot, Groups, Projects, Calendar,
                Files, Sheets, Routines, Skills, Vault, Models, Apps, LiveScreen, Voice,
                Settings
  Resources/    the 3D heads page, pre-drawn heads, the display font
```

The Xcode project uses a synchronized folder: any file added under `Orgbots/` is part of
the app without touching the project file.

### The 3D robot heads

As in the Flutter app, the heads are the web app's own three.js code, bundled by
[`../bot3d`](../bot3d) into one HTML page (`Resources/bot3d/index.html`) and shown in a
transparent `WKWebView`, driven through `window.orgbots`. A conversation's welcome, a
bot's details and the look designer show a live, pokeable head; lists use pictures that a
single hidden renderer draws once per look and mood and keeps on disk, with the bundled
heads (`Resources/BotHeads`) standing in until then.

`npm run build` in `mobile/bot3d` writes the page for both apps.

## Notifications

Same setup as the Flutter app (Firebase Cloud Messaging; see its README). Without a
Firebase project in the build, or credentials on the server, Settings says which side is
missing.

## Not yet

- The computer's terminal and workspace, and team administration, are web-only (as in
  the Flutter app).
