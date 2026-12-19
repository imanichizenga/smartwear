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

Navigate uses embedded turn-by-turn guidance with the Navigation SDK for Android enabled on the Google Cloud project and key. If guidance is unavailable, Rider shows the live delivery map. Open in Maps is always a manual action.

```sh
flutter build apk --release --dart-define=MAPS_API_KEY="$MAPS_API_KEY"
```

Use `--dart-define=MAPS_ONLY=true` only for deployments that need the map preview without guided navigation.
