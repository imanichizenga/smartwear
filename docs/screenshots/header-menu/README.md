# Home header categories menu — before / after

Spec: `docs/prompts/HEADER_CATEGORIES_MENU_PROMPT.md` · mock-up `docs/prompts/assets/header-categories-menu.png`.

**App** (`hm-<width>-<text scale ×10>-<view>-<theme>.png`, from `apps/mobile/test/screenshots_test.dart`, `SHOTS=hm-`):
`1-home` closed · `2-menu` hanger tapped · `3-drawer` Women › · `hm-390-10-4-hint` the one-time hint.
Widths 390 / 360, text 1.0 / 1.3, light / dark. Before = the chips row + bell (no menu, so no `2-menu` before).

**Web** (`web-<width>-<view>-<theme>.png`, headless Chromium against the same fixtures): phones 390 / 360, desktop
1440 (top bar dropdown + centred drawer dialog), 1024 top bar, and Discover at 1440 / 1920 (after only).

Compared with the mock-up: bell gone; hanger + ⌄ where it was; stories directly under the header; the floating card
grows from the button's top-right with the page dimmed and the header live; › only on parents; Shoes (a leaf in
the web fixture) shows our loader in its row; Women › closes the menu into the existing drawer; gold dot on
Profile. Every tab is now labelled (Home · Discover · Search · Bag · Profile) on the app and web alike.
Note: the Flutter test renderer draws the card's soft shadow as a hard slab; real devices and the web shots show
the blurred shadow.
