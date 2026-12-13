# Orgbots for iOS and Android

The phone app for Orgbots, built with [Flutter](https://flutter.dev). Talk to your bots,
approve what they want to do, hand them a sign-in, and watch (or take over) their screen,
from anywhere. The bots are **the same animated 3D robot heads as the web app**.

![The bots list, a finished task, an approval and a sign-in request](../docs/images/mobile.png)
<sub>Rendered against sample data.</sub>

## The 3D robot heads

The web app draws its bots as 3D robot heads with three.js (`ui/features/bots/avatar`).
Rather than redraw them in Dart, the app ships **that same code**: `bot3d/` bundles the
web app's `BotScene` — camera, studio lighting, `BotModel`, the LED faces and the
motion rig — into one HTML file, `assets/bot3d/index.html`, which the app shows in a
transparent web view. A bot on the phone has the same head, colours and animations as
in the browser.

- **Live 3D** (`Bot3D`): the conversation header and the big bot on an empty
  conversation act out what the bot is doing — a beam sweeping the screen while it
  browses, a progress bar while it types, dots while it thinks, listening when it waits
  on you, smiles when it is done — from the same mood rules as the web.
- **Interactive**: tap a big head (a bot's details, an empty conversation, the look
  designer) and it flinches and looks at you, as on the web. The designer plays every
  animation and acts out any feeling (joy, sad, sceptical, …) on demand.
- **Lists** (`BotAvatar`): one web view per row would be too heavy, so a single hidden
  renderer draws each bot's head in its current mood to a picture, cached on disk. A
  working bot gets a soft pulse in its screen's colour.
- Where WebGL is unavailable, a flat head in the bot's colours stands in, as on the web.

After changing the bots in `ui/features/bots/avatar`, rebuild the asset:

```bash
cd ui && npm ci                       # the bundle uses ui's three.js and React
cd ../mobile/bot3d && npm ci && npm run build
```

CI rebuilds it on every pull request and fails if the committed file is stale.

## How it connects

The app uses the **same web server people open in a browser**: it calls the web app's
existing same-origin proxy, `https://your-server/rt/v1/...`. There is nothing new to
deploy, and the API stays private behind the web app.

- **No sign-in** (`RUNTIME_AUTH_MODE=none`): enter the address and you are in.
- **Team sign-in** (`RUNTIME_AUTH_MODE=members`): the app opens the server's own
  `/signin` page in a web view, so invitation links and single sign-on work unchanged.
  When that page lets you in, the app takes the session cookie it set, keeps it in the
  phone's keychain, and sends it with every request. An admin's sign-in link can be
  pasted in with the clipboard button.

## Features

- **Bots list**: who is working, who is waiting for you, unread replies and last
  messages; search; long-press to pin or delete.
- **Chat**: full-width replies with links, **bold**, `code` and lists; your messages in
  bubbles; steps folded into a live *Working · 6 steps* line; starter prompts from the
  bot's duties; photos, the camera or any file as attachments; long-press to copy or
  react; stop a bot mid-task.
- **Approvals and sign-ins**: *Allow once*, *Always allow* or *Deny* with the real URL,
  element and text; sign-in cards that work with the phone's password manager and
  one-time-code autofill, sent straight to the server's vault.
- **Live screen**: the bot's browser, streamed. *Take control* pauses the bot: tap to
  click, type, scroll, go back or open an address. Leaving gives control back.
- **New bot** from the web app's templates, with a live preview of its robot head.
- **Bot details** (tap the bot in a conversation's header): its live head, then
  everything the web's details pane sets up:
  - the **brief** — mission, responsibilities, boundaries, style, when to ask, notes —
    with *Only I can change this brief* and every revision, restorable;
  - **routines**: switch on and off, *Run now*, recent runs, and new ones on a schedule;
  - **memory**: search, add, edit, pin and forget;
  - the team's **files**: folders, search, read and edit text with conflict checks,
    open PDFs and documents in the phone's apps, upload photos or any file into a
    folder, rename, lock, trash and restore;
  - **approvals**: Auto Review and rules (always allow, always ask, never);
  - its **look**: head, shell, trim and screen colours, presets, random;
  - sharing with the team, its helpers, name and label, duplicate and delete.
- **Group chats**: bots and groups side by side on the home screen; a group's members'
  heads in its header, @mentions, threads and reactions; new groups with a lead.
- **Search** across every conversation, not just the bots' names.
- **Skills** (the team's library, with the marketplace) and **saved logins** in Settings.
- **Voice chat**: talk to a bot hands-free; what you say is sent as a message and each
  reply is read aloud, in the voice you pick. Talking over it stops it.
- **Notifications** when a bot replies, asks or needs your approval; tapping one opens
  that bot (see *Notifications* below).
- Dark (true black) and light themes, following the system.

Team administration — members, single sign-on, connectors (apps), policies and
secrets — stays in the web app (Settings → *Open the web app*).

## Run it

You need [Flutter](https://docs.flutter.dev/get-started/install) (3.47 or newer) and a
running Orgbots server (see the [main README](../README.md)).

```bash
cd mobile
flutter pub get
flutter run            # on a connected phone or a simulator
flutter run --release  # on an iPhone you'll use unplugged
```

On an iPhone, a debug build (plain `flutter run`) only works while it stays connected to
the Mac: once you see "Lost connection to device", iOS kills it with a code-signing error
the next time it runs new code. Use `--release` to keep using the app away from the Mac.

Enter your server's address. For a server on your own network, use
`http://<your-computer's-LAN-IP>:3000`, not `localhost` (on the phone, that is the phone).

## Build installable apps

```bash
flutter build apk --release        # Android: build/app/outputs/flutter-apk/app-release.apk
flutter build appbundle --release  # Android: for Google Play
flutter build ipa --release        # iOS: needs a Mac with Xcode and a signing team
```

Every CI run also builds an Android APK you can download from the run's artifacts and
install directly. Before publishing to the stores, change the app id `dev.orgbots.app`
(`android/app/build.gradle.kts`, and the bundle identifier in Xcode) to your own, and
set up release signing.

## Deploying the server for phones

- **Use HTTPS** on a public address, and with `RUNTIME_AUTH_MODE=members` set
  `RUNTIME_UI_URL` to that `https://` address: it makes the session cookie `Secure` and
  is where single sign-on returns to.
- Plain HTTP works for trying the app against a server on your own network (Android
  allows it; on iOS, local network addresses only).

## Checks

```bash
flutter analyze
flutter test
```

The tests drive the real screens against a fake Orgbots server, and check that bots
with no saved look get exactly the colours the web app derives for them.

`test/layout_test.dart` renders every screen at a small phone, a phone and a tablet, at
normal, 1.4× and 2× text, in both themes, with data built to break layouts (very long
names, URLs and replies, every kind of card), and an empty and an unreachable server. It
fails on any overflow or cut-off button label, and runs Flutter's accessibility checks:
48-point tap targets, a label on everything tappable, and WCAG text contrast.

## Notifications

The server sends the browser app Web Push; the phone app gets the same notifications
through Firebase Cloud Messaging. It is off until both sides are set up, and Settings
says which side is missing.

1. Create a Firebase project and add an Android app (`dev.orgbots.app`, or your own id)
   and an iOS app (your bundle id). For iPhones, upload an APNs key under Project
   settings → Cloud Messaging, and in Xcode add the **Push Notifications** capability to
   the Runner target (Background Modes → Remote notifications is already on).
2. On the server, set `RUNTIME_FCM_CREDENTIALS` to a service account's JSON from Project
   settings → Service accounts (the file's contents or its path) and restart.
3. Build the app with the project's ids, from Project settings → General:

```bash
flutter build apk --release \
  --dart-define=FIREBASE_PROJECT_ID=my-project \
  --dart-define=FIREBASE_SENDER_ID=123456789012 \
  --dart-define=FIREBASE_API_KEY=AIza... \
  --dart-define=FIREBASE_ANDROID_APP_ID=1:123456789012:android:abc \
  --dart-define=FIREBASE_IOS_APP_ID=1:123456789012:ios:def
```

The ids are passed in rather than committed, so a fork of the app never sends through
someone else's project. Turn on *When a bot replies or needs you* in Settings, then
*Send a test notification*. Firebase (and Apple, for iPhones) see each notification's
title and first line; Web Push to a browser is end-to-end encrypted, these aren't.

## Not yet

- The computer's terminal and workspace, and team administration, are web-only.
