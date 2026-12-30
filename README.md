# Slashloop for iPhone

Post the reels you scheduled in slashloop from your phone, by hand. Posting from the
platform's own app lets you add trending audio, which auto-publishing can't do.

Each reel has a **Post to** row with one button per platform: **Instagram**, **TikTok** and
**YouTube**. A button shows whether the reel is scheduled there (and for which account), or
already posted. One tap does this:

1. Downloads the video and saves it to Photos.
2. Copies the caption. None of the apps let another app fill in the caption, so you paste it.
3. Hands the reel to the app:

| Platform | What opens |
|---|---|
| **Instagram** | The Reels editor with the video already loaded ("Share to Reels"). Over 60 s (Meta's limit), Instagram opens on the saved video instead. |
| **YouTube** | The share sheet with the video. Tap **YouTube** and it opens the Shorts upload with the reel (YouTube's share extension). **Open YouTube** is there in case YouTube isn't in the share sheet. |
| **TikTok** | TikTok itself. Tap **+**, then **Upload**: the reel is the newest video. TikTok has no share extension, and loading the video straight into its editor needs TikTok's Share Kit SDK (a TikTok developer app with this bundle ID). |

If the app isn't installed you get the iOS share sheet. When you come back, the app asks
**Did you post it?** with that platform's accounts ticked. Tap **Mark posted**, optionally
with the post's link. That flips those posts to *posted manually* in slashloop, so the
scheduler won't also auto-publish them. The sheet only shows when the reel is scheduled on
that platform. **Share…** sends the video to any other app (Edits, CapCut…) with the caption copied.

A reel planned in slashloop as **post manually** stays under **To post** (badge *Post by hand*)
until you mark it posted; a manual post that is already up (marked, linked or found on the
account) is under **Posted**. At each such reel's time the app sends a **Time to post** notification
(Settings → *Remind me to post*); tapping it opens the reel. The reminders are local notifications,
rebuilt from the feed whenever today's queue loads, so changes made on the web reach them the next
time the app opens.

The queue opens on **today** (plus anything still overdue). The small date bar switches days.
Swipe a reel either way to move it between **Draft** (slashloop won't auto-publish it) and
**Scheduled** (`PATCH /api/social/posts?id=<group>` with `{ state: "DRAFT" }` or
`{ state: "QUEUE", publishDate }`); a draft without a time ahead asks for one.
Tap and hold a reel to start selecting, tap more (or **Select All**), then **Delete** removes
them from slashloop for good (`DELETE /api/social/posts?id=<group>`; a post publishing right
now stays).

## Signing in

| Method | How |
|---|---|
| **Sign in with Apple** | Native Apple sheet. The server checks Apple's identity token (`POST /api/app/apple`) and signs the Apple-verified email in; a new email gets a new slashloop account. |
| **Continue with Google** | Opens slashloop's sign-in in the system browser sheet and returns to the app. **More sign-in options** offers GitHub and email on the same page. |
| **Scan QR code** | On a computer signed in to slashloop, open `https://mcp.slashloop.dev/app/pair` and scan the code with the app. The iOS Camera app works too, since the code is a `slashloop://pair?code=…` link. |
| **Email + password** | Signs in to your slashloop (Supabase) account directly. |

**No account? Try the demo** opens sample reels bundled with the app (`Slashloop/Demo/`), with no
network calls. App Review and the screenshot run use it.

**Settings → Delete account** files a deletion request (`DELETE /api/app/account`): slashloop
deletes the account and its data within 30 days and emails the user.

All the sign-in paths end with the same Supabase session the slashloop web app uses. The
session is stored in the Keychain and refreshed automatically.

### Server side

The QR and browser sign-in use these endpoints in the `slashloop` repo (`api/app-pair.ts`):

- `GET /api/app/config` returns the public Supabase URL and anon key.
- `POST /api/app/pair` takes a Supabase Bearer token and returns a 2-minute code. When the app
  starts the sign-in, the code is bound to the app's PKCE challenge.
- `POST /api/app/pair/redeem` takes `{ code, verifier? }` and returns a Supabase session for that user.
- `POST /api/app/apple` takes `{ identityToken, nonce }` and returns a Supabase session for the Apple ID's email.
- `DELETE /api/app/account` files an account-deletion request for the signed-in user.
- `/app/pair` is the page that shows the QR code (or, with `?mode=app`, hands the code back to the app).

Posts come from `GET /api/social/posts`. Marking a post as posted is `PATCH /api/social/posts?id=<group>`
with `{ state: "MANUAL", postId?, releaseUrl? }`.

## Build

Requirements: Xcode 16+, iOS 17+, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen generate
open Slashloop.xcodeproj
```

Set your team under *Signing & Capabilities* (or `DEVELOPMENT_TEAM` in `project.yml`), then
run on a device. Photos, the camera and the Instagram, TikTok and YouTube apps don't work in the simulator.

### Configuration (`project.yml` → Info.plist)

| Key | Default | What |
|---|---|---|
| `SlashloopAPIBase` | `https://mcp.slashloop.dev` | slashloop server. Can be changed in Settings for testing. |
| `FacebookAppID` | `1817307489408008` | Meta app id sent to Instagram's Share to Reels. The Meta app must be **Live**. |

CI (`.github/workflows/ios.yml`) generates the project, builds it, and runs the unit tests on an
iPhone simulator for every push. `release.yml` builds the unsigned App Store archive, and
`screenshots.yml` captures the App Store screenshots from demo mode on the 6.9" simulator.
Launch the app with `-demo YES` (and `-demoScreen detail|posted`) to open the same screens.

### TestFlight

Actions → **TestFlight** → **Run workflow** builds `main`, signs it and uploads it. It shows in
TestFlight once Apple has processed it; nothing is submitted for review. It needs these
secrets (Settings → Secrets and variables → Actions):

| Secret | What |
|---|---|
| `IOS_DIST_CERTIFICATE_P12` | The team's Apple Distribution certificate with its private key, as a base64-encoded `.p12` |
| `IOS_DIST_CERTIFICATE_PASSWORD` | The password that `.p12` was exported with |
| `APP_STORE_CONNECT_KEY_ID` | App Store Connect → Users and Access → Integrations → Team Keys. A key with the Admin role has all the access this needs |
| `APP_STORE_CONNECT_ISSUER_ID` | On the same page |
| `APP_STORE_CONNECT_API_KEY_BASE64` | That key's `.p8` file, base64-encoded |

The run makes its own profile, **Slashloop CI App Store**, each time. For a new version, raise
`MARKETING_VERSION` in `project.yml` first; the build number takes care of itself.

## Layout

```
Slashloop/
  App/      entry point, config
  Auth/     Supabase session, Keychain, QR/PKCE pairing, web sign-in
  API/      scheduler feed + "mark posted"
  Share/    video and cover caches, platforms, Save → Copy caption → Open Instagram / TikTok / YouTube
  Views/    login, QR scanner, queue, post detail, mark-posted sheet, settings
SlashloopTests/
```
