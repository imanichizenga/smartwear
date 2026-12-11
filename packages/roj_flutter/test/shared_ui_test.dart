// Smoke tests for the UI moved into the shared package (M4 §2): both apps rely on these exact behaviours.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/ui/icons.dart';
import 'package:roj_flutter/ui/rows.dart';
import 'package:roj_flutter/ui/tab_bar.dart';

Widget _app(Widget child) => MaterialApp(theme: buildTheme(Brightness.light), home: Scaffold(body: child));

void main() {
  test('initialsOf takes the first letter of the first two words', () {
    expect(initialsOf('Juma Mwinyi'), 'JM');
    expect(initialsOf('  neema   mushi  bakari '), 'NM');
    expect(initialsOf('Asha'), 'A');
    expect(initialsOf('   '), 'SW');
  });

  testWidgets('SwTabBar shows labels and a badge, and reports taps', (t) async {
    var tapped = -1;
    await t.pumpWidget(_app(Align(
      alignment: Alignment.bottomCenter,
      child: SwTabBar(
        items: const [SwTabItem(icon: Ic.package, label: 'Home', badge: 2), SwTabItem(icon: Ic.user, label: 'Profile')],
        currentIndex: 0,
        onTap: (i) => tapped = i,
      ),
    )));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Profile'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    await t.tap(find.text('Profile'));
    expect(tapped, 1);
  });
}
