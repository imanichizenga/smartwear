import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../brand/roomofjeans.g.dart';
import '../core/api.dart';
import '../core/maps_urls.dart';
import '../core/location.dart';
import '../design/theme.dart';
import '../l10n/strings.dart';
import 'kit.dart';

/// Milestone 6 — the pieces of the 3-party order chat (customer, rider, Room Of Jeans) shared by the shopping app
/// and the Rider app, so both look the same as the web and the admin: each party has a coloured name label
/// (customer = ink, rider = the map's rider blue, Room Of Jeans = gold with the mark), trip events are centred
/// lines, and a shared location is a pin card.
enum ChatRole { customer, rider, staff, system }

ChatRole chatRoleOf(Json m) => switch (m.str('sender')) {
  'customer' => ChatRole.customer,
  'rider' => ChatRole.rider,
  'staff' => ChatRole.staff,
  _ => ChatRole.system,
};

Color chatRoleColor(BuildContext context, ChatRole r) {
  final c = context.sw;
  return switch (r) {
    ChatRole.rider => c.mapRider,
    ChatRole.staff => c.accent,
    _ => c.ink,
  };
}

String chatRoleName(BuildContext context, ChatRole r) => context.s(switch (r) {
  ChatRole.customer => 'chat.role.customer',
  ChatRole.rider => 'chat.role.rider',
  _ => 'chat.role.staff',
});

/// "Neema · Customer", "Juma · Rider", "[mark] Amina · Room Of Jeans" above a bubble.
class ChatRoleLabel extends StatelessWidget {
  const ChatRoleLabel({super.key, required this.role, required this.name});
  final ChatRole role;
  final String name;

  @override
  Widget build(BuildContext context) {
    final color = chatRoleColor(context, role);
    final t = context.type.caption.copyWith(fontSize: 11.5);
    return Semantics(
      label: '$name, ${chatRoleName(context, role)}',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (role == ChatRole.staff) ...[
            Image.asset(RojAssets.mark, width: 12, height: 12, cacheWidth: 36),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(name, style: t.copyWith(color: color, fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          Text(' · ${chatRoleName(context, role)}', style: t.copyWith(color: context.sw.muted)),
        ],
      ),
    );
  }
}

/// The localised line for a system event message (assigned, started, arrived, delivered, cancelled, joined).
String chatEventText(BuildContext context, Json m) {
  final s = context.s;
  final d = m.obj('data') ?? const {};
  final rider = d.str('rider').isEmpty ? s('chat.event.yourRider') : d.str('rider');
  return switch (d.str('event')) {
    'assigned' => s('chat.event.assigned', {'rider': rider}),
    'started' => s('chat.event.started', {'rider': rider}),
    'arrived' => s('chat.event.arrived', {'rider': rider}),
    'delivered' => s('chat.event.delivered'),
    'cancelled' => s('chat.event.cancelled'),
    'joined' => s('chat.event.joined', {'name': d.str('staff')}),
    _ => m.str('body'),
  };
}

class ChatEventLine extends StatelessWidget {
  const ChatEventLine({super.key, required this.m});
  final Json m;

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final at = DateTime.tryParse(m.str('at'))?.toLocal();
    final joined = m.obj('data')?.str('event') == 'joined';
    return Center(
      child: Container(
        key: ValueKey('chat-event-${m.obj('data')?.str('event')}'),
        margin: const EdgeInsets.symmetric(vertical: SwSpace.s2),
        padding: const EdgeInsets.symmetric(horizontal: SwSpace.s3, vertical: 5),
        decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(SwRadius.full), border: Border.all(color: c.hairline)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (joined) ...[
              Image.asset(RojAssets.mark, width: 12, height: 12, cacheWidth: 36),
              const SizedBox(width: 5),
            ],
            Flexible(
              child: Text(chatEventText(context, m), style: context.type.caption.copyWith(color: c.muted), textAlign: TextAlign.center),
            ),
            if (at != null) Text('  ${_hhmm(at)}', style: context.type.caption.copyWith(color: c.subtle, fontSize: 10.5)),
          ],
        ),
      ),
    );
  }
}

String _hhmm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// A shared pin: label, coordinates and "Open in Maps" (the app opens the URL it is given).
class ChatLocationCard extends StatelessWidget {
  const ChatLocationCard({super.key, required this.data, required this.mine, required this.onOpen});
  final Json data;
  final bool mine;
  final void Function(String url) onOpen;

  static String mapsUrl(Json d) => mapsSearchUrl((d['lat'] as num).toDouble(), (d['lng'] as num).toDouble()).toString();

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final fg = mine ? c.onInk : c.ink;
    final label = data.str('label').isEmpty ? context.s('chat.location') : data.str('label');
    final lat = (data['lat'] as num?)?.toDouble() ?? 0;
    final lng = (data['lng'] as num?)?.toDouble() ?? 0;
    return Semantics(
      button: true,
      label: '$label, ${context.s('chat.location.open')}',
      excludeSemantics: true,
      child: InkWell(
        key: const ValueKey('chat-location'),
        onTap: () => onOpen(mapsUrl(data)),
        borderRadius: BorderRadius.circular(SwRadius.sm),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(color: mine ? c.onInk.withValues(alpha: 0.14) : c.ink, shape: BoxShape.circle),
              child: Icon(Ic.mapPin, size: 18, color: mine ? c.onInk : c.onInk),
            ),
            const SizedBox(width: SwSpace.s3),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label, style: context.type.bodyM.copyWith(color: fg, fontWeight: FontWeight.w600), maxLines: 2, overflow: TextOverflow.ellipsis),
                  Text(
                    '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}',
                    style: context.type.caption.copyWith(color: mine ? c.onInk.withValues(alpha: 0.7) : c.muted, fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                ],
              ),
            ),
            const SizedBox(width: SwSpace.s2),
            Icon(Ic.externalLink, size: 14, color: fg.withValues(alpha: 0.6)),
          ],
        ),
      ),
    );
  }
}

/// The quick replies each side gets ("I'm outside" for the rider, "Coming down" for the customer…), as l10n keys.
const riderQuickReplies = ['chat.quick.outside', 'chat.quick.callMe', 'chat.quick.gateBlue'];
const customerQuickReplies = ['chat.quick.comingDown', 'chat.quick.gateBlue', 'chat.quick.callMe'];

/// A row of quick-reply chips plus "Share my location".
class ChatQuickBar extends StatelessWidget {
  const ChatQuickBar({super.key, required this.keys, required this.onPick, this.onShareLocation});
  final List<String> keys;
  final void Function(String text) onPick;
  final VoidCallback? onShareLocation;

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    Widget chip({required Widget child, required VoidCallback onTap, Key? key}) => Padding(
      padding: const EdgeInsets.only(right: SwSpace.s2),
      child: Material(
        color: c.surface,
        shape: StadiumBorder(side: BorderSide(color: c.hairline)),
        child: InkWell(
          key: key,
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: Padding(padding: const EdgeInsets.symmetric(horizontal: SwSpace.s3), child: Center(widthFactor: 1, child: child)),
          ),
        ),
      ),
    );
    return Semantics(
      container: true,
      label: context.s('chat.quick.label'),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: SwSpace.s4),
        child: Row(
          children: [
            if (onShareLocation != null)
              chip(
                key: const ValueKey('chat-share-location'),
                onTap: onShareLocation!,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Ic.mapPin, size: 15, color: c.ink),
                    const SizedBox(width: 5),
                    Text(context.s('chat.shareLocation'), style: context.type.caption.copyWith(color: c.ink, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
            for (final k in keys)
              chip(
                key: ValueKey('quick-$k'),
                onTap: () => onPick(context.s(k)),
                child: Text(context.s(k), style: context.type.caption.copyWith(color: c.muted)),
              ),
          ],
        ),
      ),
    );
  }
}

/// The device's position as a chat location payload, or null (permission refused / no fix in 8 s).
Future<Json?> currentLocationForChat(WidgetRef ref) async {
  final loc = ref.read(locationServiceProvider);
  var p = await loc.permission();
  if (p != LocPermission.granted) p = await loc.request();
  if (p != LocPermission.granted) return null;
  LocFix? best;
  try {
    await for (final f in loc.fixes(config: const RefinerConfig(targetAccuracy: 40, timeout: Duration(seconds: 8)))) {
      best = f;
    }
  } on Object {
    // keep the best fix we had
  }
  if (best == null) return null;
  return {'lat': best.point.lat, 'lng': best.point.lng};
}

/// Who (besides me) has read a message sent at [at]: roles whose `readBy` time is at or after it.
List<ChatRole> chatReaders(Json? thread, DateTime at, ChatRole me) {
  final rb = thread?.obj('readBy');
  if (rb == null) return const [];
  return [
    for (final r in const [ChatRole.customer, ChatRole.rider, ChatRole.staff])
      if (r != me && rb.str(r.name).isNotEmpty && !DateTime.parse(rb.str(r.name)).isBefore(at.toUtc())) r,
  ];
}

/// Pop up a short message (kept here so both apps word location errors the same).
void chatLocationDenied(BuildContext context) => showSwToast(context, context.s('chat.location.denied'), error: true);
