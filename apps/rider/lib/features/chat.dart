import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/realtime.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import 'package:roj_flutter/ui/order_chat.dart';

import 'widgets.dart';

/// The order's 3-party chat — the customer, the rider and (once they join) Room Of Jeans — the same thread the
/// customer sees on tracking. Role-coloured name labels, trip events, location pins, quick replies, read ticks and
/// typing. Realtime over `thread.<id>`; polls every 8 s only while the socket is down. Read-only once the chat
/// closes after the delivery.
class RiderChatScreen extends ConsumerStatefulWidget {
  const RiderChatScreen({super.key, required this.threadId, this.title});
  final String threadId;
  final String? title;
  @override
  ConsumerState<RiderChatScreen> createState() => _RiderChatScreenState();
}

class _RiderChatScreenState extends ConsumerState<RiderChatScreen> {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  List<Json> _items = const [];
  Json? _thread;
  bool _loading = true;
  Object? _error;
  Timer? _poll;
  DateTime _lastTyping = DateTime.fromMillisecondsSinceEpoch(0);
  Json? _typingBy; // {by, name} while someone else types
  Timer? _typingOff;
  bool _locating = false;
  void Function()? _unsub;
  StreamSubscription<RtEvent>? _events;
  StreamSubscription<bool>? _conn;

  Realtime get _rt => ref.read(realtimeProvider);
  Api get _api => ref.read(apiProvider);

  @override
  void initState() {
    super.initState();
    _unsub = _rt.subscribe('thread.${widget.threadId}');
    _events = _rt.events.listen(_onEvent);
    _conn = _rt.connected.listen(_syncPolling);
    _syncPolling(_rt.isConnected);
    _load();
  }

  @override
  void dispose() {
    _unsub?.call();
    _events?.cancel();
    _conn?.cancel();
    _poll?.cancel();
    _typingOff?.cancel();
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _syncPolling(bool up) {
    _poll?.cancel();
    _poll = up ? null : Timer.periodic(const Duration(seconds: 8), (_) => _load());
    if (up && !_loading) _load();
  }

  Future<void> _load() async {
    try {
      final r = await _api.get<Json>('/chat/threads/${widget.threadId}/messages');
      if (!mounted) return;
      setState(() {
        _thread = r.obj('thread');
        _items = _merge(r.list('items'));
        _loading = false;
        _error = null;
      });
      _api.post<Json>('/chat/threads/${widget.threadId}/read').ignore();
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = _thread == null ? e : null;
        });
      }
    }
  }

  List<Json> _merge(List<Json> incoming) {
    final byId = <String, Json>{};
    final delivered = <String>{};
    for (final m in [..._items, ...incoming]) {
      if (m['id'] == null) continue;
      byId['${m['id']}'] = m;
      if (m['clientId'] != null) delivered.add('${m['clientId']}');
    }
    final locals = [
      for (final m in _items)
        if (m['id'] == null && !delivered.contains('${m['clientId']}')) m,
    ];
    return [...byId.values, ...locals]..sort((a, b) => a.str('at').compareTo(b.str('at')));
  }

  void _onEvent(RtEvent e) {
    if (!mounted || e['threadId'] != widget.threadId) return;
    switch (e['type']) {
      case 'chat.message':
        final m = Map<String, dynamic>.from(e['message'] as Map);
        setState(() {
          _items = _merge([m]);
          if (_typingBy?.str('by') == m.str('sender')) _typingBy = null;
        });
        if (m.str('sender') != 'rider') _api.post<Json>('/chat/threads/${widget.threadId}/read').ignore();
        if (m.str('kind') == 'event') _load(); // a join changes the participants
      case 'chat.read':
        final by = '${e['by']}';
        if (by != 'rider' && _thread != null) {
          setState(
            () => _thread = {
              ..._thread!,
              'readBy': {...?_thread!.obj('readBy'), by: '${e['at']}'},
            },
          );
        }
      case 'chat.typing':
        if (e['by'] == 'rider') return;
        setState(() => _typingBy = {'by': e['by'], 'name': e['name']});
        _typingOff?.cancel();
        _typingOff = Timer(const Duration(seconds: 4), () {
          if (mounted) setState(() => _typingBy = null);
        });
    }
  }

  Future<void> _shareLocation() async {
    if (_locating) return;
    setState(() => _locating = true);
    final loc = await currentLocationForChat(ref);
    if (!mounted) return;
    setState(() => _locating = false);
    if (loc == null) return chatLocationDenied(context);
    await _send(null, loc);
  }

  Future<void> _send([Json? retry, Json? location]) async {
    location ??= retry?.obj('data')?['lat'] != null ? retry!.obj('data') : null;
    final body = retry?.str('body') ?? (location != null ? '' : _text.text.trim());
    if (body.isEmpty && location == null) return;
    final clientId = retry?.str('clientId') ?? 'm-${DateTime.now().microsecondsSinceEpoch}-${math.Random.secure().nextInt(1 << 32)}';
    if (retry == null && location == null) _text.clear();
    HapticFeedback.selectionClick();
    final local = <String, dynamic>{
      'clientId': clientId,
      'sender': 'rider',
      'body': body,
      'kind': location != null ? 'location' : 'text',
      'data': ?location,
      'at': DateTime.now().toUtc().toIso8601String(),
      '_state': 'pending',
    };
    setState(
      () => _items = [
        for (final m in _items)
          if (m['clientId'] != clientId || m['id'] != null) m,
        local,
      ],
    );
    try {
      final m = await _api.post<Json>('/chat/threads/${widget.threadId}/messages', {'body': body, 'clientId': clientId, 'location': ?location});
      if (mounted) setState(() => _items = _merge([m]).where((x) => !(x['id'] == null && x['clientId'] == clientId)).toList());
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(
        () => _items = [
          for (final x in _items)
            if (x['clientId'] == clientId && x['id'] == null) {...x, '_state': 'failed'} else x,
        ],
      );
      if (e.code == 'thread_closed' || e.code == 'thread_read_only') {
        showSwToast(context, e.message, error: true);
        _load();
      }
    }
  }

  void _typing(String v) {
    if (v.trim().isEmpty || DateTime.now().difference(_lastTyping) < const Duration(seconds: 2)) return;
    _lastTyping = DateTime.now();
    _rt.emit({'type': 'chat.typing', 'threadId': widget.threadId});
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final c = context.sw;
    final canReply = _thread == null || _thread!['canReply'] != false;
    final name = widget.title ?? _thread?.obj('customer')?.str('firstName') ?? s('rapp.chat');
    final reversed = _items.reversed.toList();
    return Scaffold(
      appBar: AppBar(
        leading: SwIconButton(icon: Ic.arrowLeft, semanticLabel: s('common.back'), onPressed: () => context.canPop() ? context.pop() : context.go('/')),
        title: Text(name, style: context.type.titleM),
      ),
      body: Column(
        children: [
          Expanded(
            child: _loading
                ? const ALoaderBlock()
                : _error != null
                ? EmptyState(title: s('common.error.title'), body: _error is ApiException ? (_error as ApiException).message : null)
                : _items.isEmpty
                ? EmptyState(icon: Ic.messageCircle, title: s('rapp.chat.empty', {'name': name}))
                : ListView.builder(
                    controller: _scroll,
                    reverse: true,
                    padding: const EdgeInsets.fromLTRB(SwSpace.s4, SwSpace.s4, SwSpace.s4, SwSpace.s2),
                    itemCount: reversed.length + 1,
                    itemBuilder: (_, i) {
                      if (i == 0) return _typingBy == null ? const SizedBox.shrink() : _TypingLine(by: _typingBy!);
                      final m = reversed[i - 1];
                      if (m.str('kind') == 'event' || m.str('sender') == 'system') return ChatEventLine(m: m);
                      final older = i < reversed.length ? reversed[i] : null;
                      final showName =
                          older == null || older.str('sender') != m.str('sender') || older.str('kind') == 'event' || older.str('name') != m.str('name');
                      return _Bubble(m: m, thread: _thread, showName: showName, onRetry: () => _send(m));
                    },
                  ),
          ),
          if (!canReply)
            Padding(
              padding: EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s3, SwSpace.s5, SwSpace.s3 + context.safe.bottom),
              child: Text(
                s('chat.closedAfterDelivery'),
                style: context.type.caption.copyWith(color: c.muted),
                textAlign: TextAlign.center,
              ),
            )
          else
            SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ChatQuickBar(keys: riderQuickReplies, onPick: (t) => _send({'body': t}), onShareLocation: _locating ? null : _shareLocation),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(SwSpace.s4, SwSpace.s2, SwSpace.s2, SwSpace.s2),
                    child: Row(
                      children: [
                        Expanded(
                          child: SwTextField(
                            controller: _text,
                            hint: s('rapp.chat.placeholder'),
                            onChanged: _typing,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (_) => _send(),
                          ),
                        ),
                        const SizedBox(width: SwSpace.s2),
                        SwIconButton(icon: Ic.send, semanticLabel: s('chat.send'), filled: true, onPressed: () => _send()),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _TypingLine extends StatelessWidget {
  const _TypingLine({required this.by});
  final Json by;

  @override
  Widget build(BuildContext context) {
    final role = chatRoleOf({'sender': by.str('by')});
    final name = by.str('name').isEmpty ? chatRoleName(context, role) : by.str('name');
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(bottom: SwSpace.s2),
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: name,
                style: TextStyle(color: chatRoleColor(context, role), fontWeight: FontWeight.w600),
              ),
              TextSpan(text: ' ${context.s('chat.typing')}'),
            ],
          ),
          style: context.type.caption.copyWith(color: context.sw.muted),
        ),
      ),
    );
  }
}

/// One message: the sender's role label (when the sender changes), text or a location pin, time and ticks.
class _Bubble extends StatelessWidget {
  const _Bubble({required this.m, required this.thread, required this.showName, required this.onRetry});
  final Json m;
  final Json? thread;
  final bool showName;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final role = chatRoleOf(m);
    final mine = role == ChatRole.rider;
    final failed = m['_state'] == 'failed';
    final pending = m['_state'] == 'pending';
    final at = DateTime.tryParse(m.str('at'))?.toLocal();
    final readers = at == null || pending || failed ? const <ChatRole>[] : chatReaders(thread, at, ChatRole.rider);
    final name = mine ? context.s('chat.you') : m.str('name').split(' · ').first;
    final location = m.str('kind') == 'location' ? m.obj('data') : null;
    return Column(
      crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        if (showName)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, SwSpace.s2, 4, 2),
            child: ChatRoleLabel(role: role, name: name),
          ),
        GestureDetector(
          onTap: failed ? onRetry : null,
          child: Container(
            constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.78),
            margin: const EdgeInsets.only(bottom: SwSpace.s2),
            padding: const EdgeInsets.symmetric(horizontal: SwSpace.s4, vertical: SwSpace.s3),
            decoration: BoxDecoration(
              color: mine ? c.ink : c.surface,
              border: mine ? null : Border.all(color: role == ChatRole.staff ? c.accent.withValues(alpha: 0.5) : c.hairline),
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(SwRadius.md),
                topRight: const Radius.circular(SwRadius.md),
                bottomLeft: Radius.circular(mine ? SwRadius.md : 4),
                bottomRight: Radius.circular(mine ? 4 : SwRadius.md),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (location != null)
                  ChatLocationCard(
                    data: location,
                    mine: mine,
                    onOpen: (u) => launchUrl(Uri.parse(u), mode: LaunchMode.externalApplication),
                  )
                else
                  Text(m.str('body'), style: context.type.bodyM.copyWith(color: mine ? c.onInk : c.ink)),
                const SizedBox(height: 2),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (failed) Icon(Ic.circleAlert, size: 12, color: c.danger),
                    if (pending) Icon(Ic.clock, size: 12, color: c.onInk.withValues(alpha: 0.6)),
                    if (at != null)
                      Text(' ${hhmm(at)}', style: context.type.caption.copyWith(fontSize: 10, color: mine ? c.onInk.withValues(alpha: 0.6) : c.subtle)),
                    if (mine && !pending && !failed) ...[
                      const SizedBox(width: 3),
                      Semantics(
                        label: readers.isEmpty
                            ? context.s('chat.sent')
                            : context.s('chat.readBy', {'who': readers.map((r) => chatRoleName(context, r)).join(', ')}),
                        child: Icon(
                          readers.isEmpty ? Ic.check : Ic.circleCheck,
                          size: 12,
                          color: readers.contains(ChatRole.customer) ? c.accent : c.onInk.withValues(alpha: 0.6),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
