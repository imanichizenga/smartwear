import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/app_providers.dart';
import 'roomofjeans.g.dart';

export 'roomofjeans.g.dart';

/// Which brand the app shows: Admin → Settings → Business & branding → Brand version.
enum BrandVersion { roomofjeans, atelier }

/// The resolved brand. Every brand-dependent widget reads it through [BrandScope.of] (or [brandProvider]);
/// nothing else checks the version.
@immutable
class Brand {
  const Brand({required this.version, required this.name, this.introUrl, this.loaderUrl, this.logoUrl});

  final BrandVersion version;
  final String name;

  /// Uploaded overrides (original files on the CDN); null → the bundled Room Of Jeans assets.
  final String? introUrl, loaderUrl, logoUrl;

  bool get isRoj => version == BrandVersion.roomofjeans;

  /// Bundled loader file for a logical size at [dpr] (the smallest that is sharp; never upscales past 192).
  static String loaderAsset(double logicalPx, double dpr) {
    final need = logicalPx * dpr;
    for (final e in RojAssets.loaders.entries) {
      if (e.key >= need) return e.value;
    }
    return RojAssets.loaders.values.last;
  }

  static const fallback = Brand(version: BrandVersion.roomofjeans, name: BrandNames.roomofjeans);

  /// From the public config's `branding` section. Missing/unknown values resolve to Room Of Jeans; an admin-typed
  /// store name wins, the two built-in defaults follow the version (packages/brand resolveBrandName).
  factory Brand.fromBranding(Map<String, dynamic>? b) {
    final version = b?['brandVersion'] == 'atelier' ? BrandVersion.atelier : BrandVersion.roomofjeans;
    final builtIn = version == BrandVersion.atelier ? BrandNames.atelier : BrandNames.roomofjeans;
    final typed = (b?['storeName'] as String?)?.trim() ?? '';
    final name = typed.isEmpty || typed == BrandNames.atelier || typed == BrandNames.roomofjeans ? builtIn : typed;
    final media = b?['brandMedia'] is Map ? Map<String, dynamic>.from(b!['brandMedia'] as Map) : const <String, dynamic>{};
    String? url(String k) => media[k] is String && (media[k] as String).isNotEmpty ? media[k] as String : null;
    return Brand(version: version, name: name, introUrl: url('intro'), loaderUrl: url('loader'), logoUrl: url('logo'));
  }

  @override
  bool operator ==(Object other) => other is Brand && other.version == version && other.name == name && other.introUrl == introUrl && other.loaderUrl == loaderUrl && other.logoUrl == logoUrl;

  @override
  int get hashCode => Object.hash(version, name, introUrl, loaderUrl, logoUrl);
}

/// The brand from the public config: the live copy once loaded, else the copy cached on the device (so a cold
/// start already knows the version), else Room Of Jeans (very first launch, before any config exists).
final brandProvider = Provider<Brand>((ref) {
  final live = ref.watch(configProvider).value;
  if (live != null && live.isNotEmpty) return Brand.fromBranding(_branding(live));
  return cachedBrand(ref.read(prefsProvider).getString('sw.config'));
});

/// Brand from the config JSON cached by ConfigNotifier (read synchronously at cold start).
Brand cachedBrand(String? json) {
  if (json == null) return Brand.fallback;
  try {
    return Brand.fromBranding(_branding(Map<String, dynamic>.from(jsonDecode(json) as Map)));
  } catch (_) {
    return Brand.fallback;
  }
}

Map<String, dynamic>? _branding(Map<String, dynamic> cfg) => cfg['branding'] is Map ? Map<String, dynamic>.from(cfg['branding'] as Map) : null;

/// Puts the resolved [Brand] in the tree so plain widgets (ALoader, BrandWordmark) can read it without Riverpod.
class BrandScope extends InheritedWidget {
  const BrandScope({super.key, required this.brand, required super.child});
  final Brand brand;

  /// Room Of Jeans when there is no scope (tests, previews).
  static Brand of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<BrandScope>()?.brand ?? Brand.fallback;

  @override
  bool updateShouldNotify(BrandScope old) => old.brand != brand;
}
