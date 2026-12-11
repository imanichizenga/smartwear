# Store listing — data safety, privacy labels, background location

> **Draft, written from the code as of 11 December 2026.** Recheck it before every submission:
> a new SDK, permission or data flow changes these answers. This document is not legal advice. Have the Privacy Policy
> it relies on (`/legal/privacy`, also a draft) reviewed by a lawyer in Tanzania before launch.
> M10 §4 (monitoring) adds crash reporting. When it ships, add **Crash logs** and **Diagnostics** (App functionality, not
> linked to identity) to both apps below.

| | Shopping app | Rider app |
|---|---|---|
| Package / bundle ID | `africa.smartwear.smartwear` | `tz.co.roomofjeans.rider` |
| Privacy policy URL | `https://<web>/legal/privacy` | `https://<web>/legal/privacy` |
| Terms URL | `https://<web>/legal/terms` | `https://<web>/legal/rider-terms` |
| Account deletion URL (Play "Data deletion") | `https://<web>/account/delete` | `https://<web>/account/delete` (becomes an offboarding request: paid first, then erased) |
| In-app deletion | Profile → Privacy → Delete account | Profile → Delete account (offboarding request: final payout, then personal data erased, usually within 14 days) |

`<web>` is the address set in Admin → Settings → Business & branding → Public website.

## Where each answer comes from

These are the real flows the answers below are built from:

- **Sign-in:** a phone number checked with an SMS code (Beem), or Google Sign-In (name, email, Google ID).
- **Profile:** name, email, a photo (picked from the gallery by `image_picker`), and the style quiz answers.
- **Orders:** what was bought, the delivery pin (latitude/longitude and accuracy), the landmark, directions and notes, the contact name and phone, and the payment method.
  - Card and mobile-money payments are made at **Snippe**. The apps never see a card number or PIN.
  - The server stores the payment reference and status.
- **Location:**
  - **Customer:** precise location only when they pick the delivery pin at checkout or use "my location". It is never collected in the background.
  - **Rider:** precise location while online, **including in the background** (foreground service + `ACCESS_BACKGROUND_LOCATION`). Speed, heading and battery level come with it.
  - Location pings are deleted after **90 days** (`prune_location_pings`).
- **In-app calls:** LiveKit audio (`RECORD_AUDIO`). Calls are **not recorded**. The server keeps the call log: who, when and how long.
- **Chat:**
  - Order chat and support chat: text, photos, and a shared location pin.
  - Order chat becomes read-only 48 hours after delivery.
  - The rider takes a proof-of-delivery photo (camera).
- **Push:** Firebase Cloud Messaging token. Notifications are stored in the in-app inbox.
- **First-party analytics:** product views, story views, recent searches and wishlist activity. These are kept in our own database, are used only for recommendations and the merchant dashboard, and are **not shared**. The apps contain **no third-party analytics or advertising SDKs**: no Firebase Analytics, no ads ID.
- **Device:** a random device ID we generate for sessions, the platform and app version, and the IP address used for rate-limiting and security.
- **Rider onboarding** (entered by staff in Admin, not in the app): national ID number, licence number, document photos, and payout method and details.

Every connection uses HTTPS/WSS. Users can delete their data:
- in the shopping app;
- on `/account/delete`;
- or, for riders, by asking support.

## Google Play — Data safety form

**Overview answers**
- Does your app collect or share any of the required user data types? **Yes**
- Is all of the user data collected by your app encrypted in transit? **Yes**
- Do you provide a way for users to request that their data be deleted? **Yes** (in-app and `https://<web>/account/delete`)

"Shared" in Play's sense means transferred to a third party for their own use. Processors that act for us, such as Snippe, Beem, Google Maps, Firebase and LiveKit, count as service providers and are **not** "shared". So we answer **Shared: No** everywhere.

### Shopping app

| Data type | Collected | Shared | Optional? | Purposes |
|---|---|---|---|---|
| Personal info → Name | Yes | No | Optional | App functionality, Account management |
| Personal info → Email address | Yes | No | Optional (Google sign-in or profile) | Account management |
| Personal info → User IDs | Yes | No | Required | Account management, App functionality |
| Personal info → Phone number | Yes | No | Required | Account management, App functionality (delivery contact) |
| Personal info → Address | Yes | No | Required to order | App functionality (delivery landmark and directions) |
| Financial info → Purchase history | Yes | No | Required to order | App functionality |
| Location → Precise location | Yes | No | Optional (they can place the pin by hand) | App functionality (delivery pin) |
| Messages → Other in-app messages | Yes | No | Optional | App functionality, Customer support |
| Photos and videos → Photos | Yes | No | Optional | App functionality (profile photo, chat photos, return photos) |
| Audio → Voice or sound recordings | **No**: call audio is streamed live and never stored | — | — | — |
| App activity → App interactions | Yes | No | Required | Personalisation, Analytics (first-party) |
| App activity → In-app search history | Yes | No | Optional (they can clear it) | Personalisation |
| App info and performance → (none until §4) | — | — | — | — |
| Device or other IDs | Yes | No | Required | App functionality (sessions, push), Fraud prevention and security |

Not collected: payment card or bank details (entered at Snippe), contacts, calendar, health, files, web browsing, advertising ID.

### Rider app

| Data type | Collected | Shared | Optional? | Purposes |
|---|---|---|---|---|
| Personal info → Name, Phone number, User IDs | Yes | No | Required | Account management, App functionality |
| Personal info → Other info (national ID, licence) | Yes (entered by staff) | No | Required | Account management, Fraud prevention and security |
| Financial info → Other financial info (payout method and details, earnings) | Yes | No | Required | App functionality (payouts) |
| Location → Precise location (**background**) | Yes | No | Required to go online | App functionality (dispatch, live tracking for the customer) |
| Messages → Other in-app messages | Yes | No | Optional | App functionality |
| Photos and videos → Photos | Yes | No | Required at delivery | App functionality (proof of delivery) |
| Audio → Voice or sound recordings | **No** (calls aren't recorded) | — | — | — |
| App activity → App interactions (job events and timings) | Yes | No | Required | App functionality, Analytics (first-party) |
| Device or other IDs (+ battery level with pings) | Yes | No | Required | App functionality, Fraud prevention and security |

## App Store — privacy "nutrition labels"

Tracking: **No**. Neither app tracks users across apps or websites owned by other companies, and neither uses the IDFA. No App Tracking Transparency prompt is needed.

### Shopping app — Data Linked to You
- **Contact info:** Name, Email address, Phone number, Physical address (delivery landmark/directions). Used for App functionality.
- **Location:** Precise location (delivery pin). Used for App functionality.
- **Purchases:** Purchase history. Used for App functionality.
- **User content:** Photos, Customer support (chat), Other user content (reviews). Used for App functionality.
- **Search history.** Used for Product personalisation and App functionality.
- **Usage data:** Product interaction. Used for Product personalisation and Analytics.
- **Identifiers:** User ID, Device ID. Used for App functionality.

Data Not Linked to You: none (add Crash data and Performance data after §4).

### Rider app — Data Linked to You
- **Contact info:** Name, Phone number. Used for App functionality.
- **Location:** Precise location. Used for App functionality.
- **Financial info:** Other financial info (payouts). Used for App functionality.
- **Sensitive info:** none (the national ID is "Other data", entered by staff). Used for App functionality.
- **User content:** Photos (proof of delivery), Other user content (chat). Used for App functionality.
- **Usage data:** Product interaction (job events). Used for App functionality and Analytics.
- **Identifiers:** User ID, Device ID. Used for App functionality.

iOS purpose strings, which must match the policy:
- `NSLocationWhenInUseUsageDescription`
- `NSLocationAlwaysAndWhenInUseUsageDescription` (rider only)
- `NSCameraUsageDescription`
- `NSPhotoLibraryUsageDescription`
- `NSMicrophoneUsageDescription` (calls)

Background modes:
- rider: `location`, `remote-notification`, `audio`, `voip`;
- shopping app: `remote-notification`, `audio`, `voip` (calls and push only).

## Rider app — background location declaration (Play Console)

**Which feature uses background location?**

> While a rider is **online** in the Room Of Jeans Rider app, the app shares the rider's precise location with Room Of
> Jeans every few seconds, including when the app is in the background or the screen is off. We use it to offer
> nearby delivery jobs to the closest rider, to show the customer where their order is on a live map, and to confirm
> arrival at the store and at the customer. Location is collected **only while the rider is online**. Going offline in
> the app stops it immediately, and a persistent notification is shown the whole time. Location history is deleted
> after 90 days. Riders are told this on a full-screen disclosure before Android asks for the permission. The
> disclosure links to the privacy policy.

**Why does it need background access rather than foreground only?**

> Riders keep the phone in a mount or pocket and use navigation apps and phone calls while delivering, so our app is
> not in the foreground for most of a delivery. Without background access, dispatch would offer jobs to the wrong rider,
> and customers would see their rider freeze on the map.

**Video script (≤ 30 s, screen recording on a real Android phone):**
1. (0–4 s) Open the Rider app, signed in, offline. Show the home screen with the "Go online" switch.
2. (4–10 s) Tap **Go online**. The **prominent disclosure** appears ("Share your location while you deliver"). Scroll briefly. Point at the "How we use your location" link.
3. (10–14 s) Tap **Allow location** → Android permission dialog → choose **Allow all the time** (on Android 11+, via Settings → "Allow all the time").
4. (14–18 s) Back in the app: online. The persistent "Online — sharing your location" notification is visible in the status bar.
5. (18–25 s) Press Home and open Google Maps. Show the notification still there. On a second device or the admin Live operations map, the rider's dot keeps moving.
6. (25–30 s) Return to the app and tap **Go offline**. The notification disappears.

## Screenshots needed

| Store | Size (portrait) | Count | Source |
|---|---|---|---|
| Google Play phone | 1080 × 1920 (16:9) or 1080 × 2400; min 320 px, max 3840 px side | 2–8 per app (aim for 6) | `docs/screenshots/mobile`, `docs/screenshots/rider` (390 × 844 @ 3×: re-render at 1080 × 2340) |
| Google Play 7" / 10" tablet | 1200 × 1920 / 1600 × 2560 | optional | tablet shots in the screenshot suites |
| Google Play feature graphic | 1024 × 500 | 1 | Brand → marketing |
| App Store iPhone 6.9" | 1320 × 2868 (or 1290 × 2796) | 1–10 per app (aim for 6) | Required |
| App Store iPhone 6.5" | 1284 × 2778 (or 1242 × 2688) | 1–10 | Required if 6.9" is not given |
| App Store iPad 13" | 2064 × 2752 (or 2048 × 2732) | 1–10 | Required only if the app runs on iPad |
| App icon | 512 × 512 (Play), 1024 × 1024 (App Store, no alpha) | 1 | `apps/*/assets/brand` |

Suggested order:
- **Shopping app:** Home (hero), Product, Bag/Checkout pin, Live tracking, Chat with rider, Profile in Swahili.
- **Rider app:** Online home with a job offer, Navigation to store, Proof-of-delivery photo, Earnings, Chat, the disclosure screen.
