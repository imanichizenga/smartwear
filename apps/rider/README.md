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
