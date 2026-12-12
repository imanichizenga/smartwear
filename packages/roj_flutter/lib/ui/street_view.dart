/// Maps §2 / §6 — "What the place looks like": a Street View Static thumbnail of a drop-off, when Google has outdoor
/// imagery near it (the metadata check is free; the image goes through our signed proxy, so no key reaches the app).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api.dart';
import '../core/geo.dart';
import '../design/theme.dart';
import '../l10n/strings.dart';
import 'sw_image.dart';

/// The thumbnail row for a `/maps/streetview` answer that has imagery.
class StreetViewPeek extends ConsumerWidget {
  const StreetViewPeek({super.key, required this.sv, this.title, this.width = 104, this.height = 64});
  final Json sv;
  final String? title;
  final double width, height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final date = sv.strN('date');
    return Semantics(
      image: true,
      label: s('checkout.streetView.label'),
      child: Row(children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(SwRadius.sm),
          child: SizedBox(
            width: width,
            height: height,
            child: Image(image: swImageProvider(sv.str('imageUrl')), fit: BoxFit.cover, errorBuilder: (_, _, _) => ColoredBox(color: c.blush)),
          ),
        ),
        const SizedBox(width: SwSpace.s3),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title ?? s('checkout.streetView.title'), style: context.type.titleS, maxLines: 2, overflow: TextOverflow.ellipsis),
            Text(
              [s('checkout.streetView.credit'), ?date].join(' · '),
              style: context.type.caption.copyWith(color: c.muted),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ]),
        ),
      ]),
    );
  }
}

/// Loads `/maps/streetview` for [point] and shows [StreetViewPeek] when there is imagery; nothing otherwise
/// (no imagery, Street View preview switched off, or the maps provider down — it is a hint, never a blocker).
class StreetViewPreview extends ConsumerStatefulWidget {
  const StreetViewPreview({super.key, required this.point, this.title, this.padding = EdgeInsets.zero});
  final LatLngD point;
  final String? title;
  final EdgeInsets padding;

  @override
  ConsumerState<StreetViewPreview> createState() => _StreetViewPreviewState();
}

class _StreetViewPreviewState extends ConsumerState<StreetViewPreview> {
  Json? _sv;
  String _for = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _load();
  }

  @override
  void didUpdateWidget(StreetViewPreview old) {
    super.didUpdateWidget(old);
    _load();
  }

  Future<void> _load() async {
    final key = '${widget.point.lat.toStringAsFixed(5)},${widget.point.lng.toStringAsFixed(5)}';
    if (key == _for) return;
    _for = key;
    try {
      final r = await ref.read(apiProvider).get<Json>('/maps/streetview', query: {'lat': widget.point.lat, 'lng': widget.point.lng});
      if (mounted && key == _for) setState(() => _sv = r.flag('available') && r.strN('imageUrl') != null ? r : null);
    } on ApiException {
      if (mounted && key == _for) setState(() => _sv = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sv = _sv;
    if (sv == null) return const SizedBox.shrink();
    return Padding(padding: widget.padding, child: StreetViewPeek(key: const ValueKey('street-view'), sv: sv, title: widget.title, width: 120, height: 76));
  }
}
