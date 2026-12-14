import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';

import '../state/location_watch.dart';
import '../state/rider_state.dart';

/// The phone maker families the guide has specific steps for (M10 §5).
enum PhoneFamily { transsion, xiaomi, samsung, oppo, other }

PhoneFamily familyOf(String manufacturer, String brand) {
  final m = '$manufacturer $brand'.toLowerCase();
  if (['tecno', 'infinix', 'itel', 'transsion'].any(m.contains)) return PhoneFamily.transsion;
  if (['xiaomi', 'redmi', 'poco'].any(m.contains)) return PhoneFamily.xiaomi;
  if (m.contains('samsung')) return PhoneFamily.samsung;
  if (['oppo', 'realme', 'oneplus'].any(m.contains)) return PhoneFamily.oppo;
  return PhoneFamily.other;
}

class BatteryInfo {
  const BatteryInfo({this.manufacturer = '', this.brand = '', this.model = '', this.ignoring = true, this.supported = false});
  final String manufacturer, brand, model;

  /// Already exempt from battery optimisation (or not Android: nothing to do).
  final bool ignoring;
  final bool supported;
  PhoneFamily get family => familyOf(manufacturer, brand);

  /// "Tecno", "Samsung"… for the heading.
  String get displayBrand {
    final b = brand.isNotEmpty ? brand : manufacturer;
    return b.isEmpty ? '' : b[0].toUpperCase() + b.substring(1).toLowerCase();
  }
}

/// The native side lives in MainActivity.kt (`tz.co.roomofjeans.rider/battery`). Tests swap in a fake.
abstract class BatteryHelper {
  Future<BatteryInfo> info();
  Future<bool> requestIgnore();
  Future<bool> openVendor();
}

class NativeBatteryHelper implements BatteryHelper {
  static const _ch = MethodChannel('tz.co.roomofjeans.rider/battery');

  @override
  Future<BatteryInfo> info() async {
    if (!Platform.isAndroid) return const BatteryInfo();
    try {
      final m = Map<String, dynamic>.from(await _ch.invokeMethod<Map<dynamic, dynamic>>('info') ?? const {});
      return BatteryInfo(manufacturer: '${m['manufacturer'] ?? ''}', brand: '${m['brand'] ?? ''}', model: '${m['model'] ?? ''}', ignoring: m['ignoring'] == true, supported: true);
    } catch (_) {
      return const BatteryInfo();
    }
  }

  @override
  Future<bool> requestIgnore() async => (await _ch.invokeMethod<bool>('requestIgnore').catchError((_) => false)) ?? false;

  @override
  Future<bool> openVendor() async => (await _ch.invokeMethod<bool>('openVendor').catchError((_) => false)) ?? false;
}

final batteryHelperProvider = Provider<BatteryHelper>((ref) => NativeBatteryHelper());

/// Re-read when the rider comes back from the system dialog / settings.
final batteryInfoProvider = FutureProvider.autoDispose<BatteryInfo>((ref) => ref.watch(batteryHelperProvider).info());

/// Home: a quiet card while battery saving can still stop the app (Android only).
class BatteryCard extends ConsumerWidget {
  const BatteryCard({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final info = ref.watch(batteryInfoProvider).value;
    if (info == null || !info.supported || info.ignoring) return const SizedBox.shrink();
    final c = context.sw;
    return Padding(
      padding: const EdgeInsets.only(bottom: SwSpace.s4),
      child: PressableLink(
        key: const ValueKey('battery-card'),
        onTap: () => context.push('/battery'),
        child: Container(
          padding: const EdgeInsets.all(SwSpace.s4),
          decoration: BoxDecoration(color: c.warningSoft, borderRadius: BorderRadius.circular(SwRadius.md)),
          child: Row(children: [
            Icon(Ic.zap, size: 18, color: c.warning),
            const SizedBox(width: SwSpace.s3),
            Expanded(child: Text(ref.s('rapp.battery.card'), style: context.type.bodyS)),
            Icon(Ic.chevronRight, size: 18, color: c.muted),
          ]),
        ),
      ),
    );
  }
}

/// M10 §5 — "Keep deliveries running": the system exemption first, then the maker's own auto-start / background
/// screen with steps written for that family, then locking the app in Recents.
class BatteryGuideScreen extends ConsumerStatefulWidget {
  const BatteryGuideScreen({super.key});
  @override
  ConsumerState<BatteryGuideScreen> createState() => _BatteryGuideScreenState();
}

class _BatteryGuideScreenState extends ConsumerState<BatteryGuideScreen> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) ref.invalidate(batteryInfoProvider);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final c = context.sw;
    final info = ref.watch(batteryInfoProvider).value ?? const BatteryInfo();
    final helper = ref.read(batteryHelperProvider);
    final fam = info.family.name;
    return Scaffold(
      appBar: AppBar(
        leading: SwIconButton(icon: Ic.arrowLeft, semanticLabel: s('common.back'), onPressed: () => context.canPop() ? context.pop() : context.go('/profile')),
        title: Text(s('rapp.battery.title')),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s4, SwSpace.s5, SwSpace.s12),
        children: [
          Text(s('rapp.battery.intro'), style: context.type.bodyM.copyWith(color: c.muted)),
          const SizedBox(height: SwSpace.s5),
          Container(
            key: ValueKey(info.ignoring ? 'battery-ok' : 'battery-restricted'),
            padding: const EdgeInsets.symmetric(horizontal: SwSpace.s4, vertical: SwSpace.s3),
            decoration: BoxDecoration(color: info.ignoring ? c.successSoft : c.warningSoft, borderRadius: BorderRadius.circular(SwRadius.md)),
            child: Row(children: [
              Icon(info.ignoring ? Ic.circleCheck : Ic.circleAlert, size: 18, color: info.ignoring ? c.success : c.warning),
              const SizedBox(width: SwSpace.s3),
              Expanded(child: Text(s(info.ignoring ? 'rapp.battery.ok' : 'rapp.battery.restricted'), style: context.type.bodyS)),
            ]),
          ),
          if (!info.ignoring) ...[
            const SizedBox(height: SwSpace.s5),
            _Step(n: 1, text: s('rapp.battery.allowHelp')),
            const SizedBox(height: SwSpace.s3),
            SwButton(key: const ValueKey('battery-allow'), label: s('rapp.battery.allow'), icon: Ic.zap, expand: true, onPressed: () async {
              await helper.requestIgnore();
              ref.invalidate(batteryInfoProvider);
            }),
          ],
          SectionHeader(info.displayBrand.isEmpty ? s('rapp.battery.title') : s('rapp.battery.vendorTitle', {'brand': info.displayBrand}), padding: const EdgeInsets.only(top: SwSpace.s8, bottom: SwSpace.s3)),
          _Step(n: info.ignoring ? 1 : 2, text: s('rapp.battery.step.$fam.1')),
          const SizedBox(height: SwSpace.s3),
          _Step(n: info.ignoring ? 2 : 3, text: s('rapp.battery.step.$fam.2')),
          const SizedBox(height: SwSpace.s4),
          SwButton(key: const ValueKey('battery-vendor'), label: s('rapp.battery.openSettings'), icon: Ic.settings, variant: SwButtonVariant.secondary, expand: true, onPressed: () => helper.openVendor()),
          const SizedBox(height: SwSpace.s6),
          _Step(n: info.ignoring ? 3 : 4, text: s('rapp.battery.recents')),
        ],
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({required this.n, required this.text});
  final int n;
  final String text;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Container(
        width: 24,
        height: 24,
        alignment: Alignment.center,
        decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: c.hairline)),
        child: Text('$n', style: context.type.caption.copyWith(fontWeight: FontWeight.w600)),
      ),
      const SizedBox(width: SwSpace.s3),
      Expanded(child: Padding(padding: const EdgeInsets.only(top: 2), child: Text(text, style: context.type.bodyS))),
    ]);
  }
}

/// M10 §5 — full-width warning over every rider screen when no fix has arrived for 60 s during a delivery.
/// Checks every 5 s; the next fix (or the server's recovery) takes it away.
class LocationLostBanner extends ConsumerStatefulWidget {
  const LocationLostBanner({super.key, this.clock});
  final DateTime Function()? clock;
  @override
  ConsumerState<LocationLostBanner> createState() => _LocationLostBannerState();
}

class _LocationLostBannerState extends ConsumerState<LocationLostBanner> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final c = context.sw;
    final watch = ref.watch(locationWatchProvider);
    if (!watch.lostAt((widget.clock ?? DateTime.now)())) return const SizedBox.shrink();
    return Positioned(
      key: const ValueKey('location-lost'),
      top: 0,
      left: 0,
      right: 0,
      child: Semantics(
        liveRegion: true,
        child: Material(
          color: c.danger,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s3, SwSpace.s3, SwSpace.s3),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(padding: const EdgeInsets.only(top: 2), child: Icon(Ic.mapPin, size: 20, color: c.onInk)),
                const SizedBox(width: SwSpace.s3),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(s('rapp.locLost.title'), style: context.type.bodyM.copyWith(color: c.onInk, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(s('rapp.locLost.body'), style: context.type.caption.copyWith(color: c.onInk)),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton(
                        key: const ValueKey('location-lost-fix'),
                        onPressed: () async {
                          await ref.read(locationServiceProvider).fixAccess();
                          await ref.read(riderProvider.notifier).recoverTracking();
                        },
                        style: TextButton.styleFrom(foregroundColor: c.onInk, padding: EdgeInsets.zero, textStyle: context.type.bodyS.copyWith(fontWeight: FontWeight.w600, decoration: TextDecoration.underline)),
                        child: Text(s('rapp.locLost.fix')),
                      ),
                    ),
                  ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
