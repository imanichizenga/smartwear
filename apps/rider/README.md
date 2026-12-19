# Room Of Jeans Rider (`apps/rider`)

The delivery riders' app: a separate Flutter project (`tz.co.roomofjeans.rider`) that shares the design system, API client,
maps and brand assets with the shopping app through `packages/roj_flutter`.

```sh
flutter pub get
flutter run --dart-define=API_URL=https://smartwearapi.smartwear.co.tz   # + --dart-define=MAPS_API_KEY=… for native maps
flutter test test/rider_app_test.dart                                    # behaviour tests
flutter test test/screenshots_test.dart                                  # every screen → docs/screenshots/rider
```

Configuration (Firebase app, release signing, background-location declaration, `riderApp` settings):
`docs/CONFIGURATION.md` → Rider app. Decisions: `docs/DECISIONS.md`.

For an Android key enabled for the Maps SDK, build with the command below. The order screen embeds Google Maps and Navigate opens the phone's maps app, with browser directions as a fallback. Omit `MAPS_ONLY` for deployments using the Google Navigation SDK for embedded guidance.

```sh
flutter build apk --release --dart-define=MAPS_ONLY=true --dart-define=MAPS_API_KEY="$MAPS_API_KEY"
```
