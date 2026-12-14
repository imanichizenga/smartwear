import 'dart:async';

import 'package:roj_flutter/core/location.dart';

/// Decides which location fixes reach the server, and when (RIDER_APP_M4 §3.4).
///
/// * Every [moving] (2–3 s) while the rider moves, every [idle] (15 s) while stopped; both doubled when the battery
///   is below 20 %. The OS already filters to ~8 m of movement ([distanceFilter]).
/// * Fixes go over the websocket (the M3 `rider.location` message). While the socket is down they queue in order
///   (newest [maxBuffer] kept); when it returns the queue replays oldest first. If it stays down, the queue is sent
///   as HTTP batches (`POST /rider/location`, ≤ 20 points each) every [batchEvery].
///
/// Pure Dart with an injectable clock so the throttling and the replay are unit-tested.
class LocationSender {
  LocationSender({
    required this.sendSocket,
    required this.postBatch,
    this.moving = const Duration(seconds: 3),
    this.idle = const Duration(seconds: 15),
    this.batchEvery = const Duration(seconds: 10),
    this.maxBuffer = 500,
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  /// Returns false when the socket is down (the fix is then buffered).
  final bool Function(Map<String, dynamic> fix) sendSocket;

  /// HTTP fallback; throws when offline (the points stay queued).
  final Future<void> Function(List<Map<String, dynamic>> points) postBatch;

  final Duration moving, idle, batchEvery;
  final int maxBuffer;
  static const distanceFilter = 8;
  static const movingSpeed = 1.0; // m/s — below this the rider counts as stopped
  static const lowBattery = 0.2;

  final DateTime Function() _now;
  final List<Map<String, dynamic>> _queue = [];
  DateTime? _lastSent;
  DateTime? _lastBatch;
  LocFix? _lastFix;
  double? _lastBattery;
  bool _posting = false;

  /// The fixes waiting for the socket or the HTTP fallback, oldest first.
  List<Map<String, dynamic>> get queued => List.unmodifiable(_queue);

  /// How long to wait between fixes in the current state.
  Duration intervalFor({double? speed, double? battery}) {
    final base = (speed ?? 0) >= movingSpeed ? moving : idle;
    return (battery != null && battery < lowBattery) ? base * 2 : base;
  }

  /// A new fix from the OS. Returns true when it was taken (sent or queued), false when throttled.
  bool onFix(LocFix f, {double? battery}) {
    final now = _now();
    final last = _lastSent;
    _lastFix = f;
    _lastBattery = battery;
    if (last != null && now.difference(last) < intervalFor(speed: f.speed, battery: battery)) return false;
    _lastSent = now;
    final fix = <String, dynamic>{
      'lat': f.point.lat,
      'lng': f.point.lng,
      if (f.heading != null) 'heading': f.heading,
      if (f.speed != null) 'speed': f.speed,
      if (f.accuracy != null) 'accuracy': f.accuracy,
      if (battery != null) 'battery': double.parse(battery.toStringAsFixed(2)),
      if (f.mocked) 'mocked': true, // Maps §2: stored and shown to dispatch; never counts towards arrival
      'at': now.toUtc().toIso8601String(),
    };
    // Anything queued goes first, so the server sees the trail in order.
    if (_queue.isEmpty && sendSocket(fix)) return true;
    _enqueue(fix);
    flush();
    return true;
  }

  void _enqueue(Map<String, dynamic> fix) {
    _queue.add(fix);
    if (_queue.length > maxBuffer) _queue.removeRange(0, _queue.length - maxBuffer);
  }

  /// Socket back (or a periodic tick): replay the queue in order over the socket; if the socket is still down and
  /// [batchEvery] has passed, send it as HTTP batches.
  Future<void> flush() async {
    while (_queue.isNotEmpty && sendSocket(_queue.first)) {
      _queue.removeAt(0);
    }
    if (_queue.isEmpty || _posting) return;
    final now = _now();
    if (_lastBatch != null && now.difference(_lastBatch!) < batchEvery) return;
    _lastBatch = now;
    _posting = true;
    try {
      while (_queue.isNotEmpty) {
        final chunk = _queue.take(20).toList();
        await postBatch(chunk);
        _queue.removeRange(0, chunk.length);
      }
    } catch (_) {
      // Offline: keep everything; the next flush tries again.
    } finally {
      _posting = false;
    }
  }

  /// Standing still, the OS reports nothing (the [distanceFilter]), and dispatch stops offering jobs to a rider it
  /// hasn't heard from. Called on the periodic tick: once [idle] has passed without a send, the last known fix goes
  /// out again (stamped now). Returns true when it re-sent.
  bool keepAlive() {
    final f = _lastFix, last = _lastSent;
    if (f == null || last == null || _now().difference(last) < intervalFor(battery: _lastBattery)) return false;
    _lastSent = null; // let onFix take it
    return onFix(LocFix(f.point, accuracy: f.accuracy, heading: f.heading, speed: 0, precise: f.precise, mocked: f.mocked), battery: _lastBattery);
  }

  void reset() {
    _queue.clear();
    _lastSent = null;
    _lastBatch = null;
    _lastFix = null;
  }
}
