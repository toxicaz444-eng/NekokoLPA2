import 'dart:async';

import 'package:ccid/ccid.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

/// A change in which card (if any) sits in a PC/SC reader.
class CardPresenceChange {
  final String readerName;

  /// ATR before and after; `null` or empty means no card.
  final String? oldAtr;
  final String? newAtr;

  const CardPresenceChange(this.readerName, this.oldAtr, this.newAtr);

  bool get inserted => !_has(oldAtr) && _has(newAtr);
  bool get removed => _has(oldAtr) && !_has(newAtr);
  bool get readerAdded => oldAtr == null && newAtr != null;
  bool get readerRemoved => oldAtr != null && newAtr == null;

  static bool _has(String? atr) => atr != null && atr.isNotEmpty;

  @override
  String toString() =>
      'CardPresenceChange($readerName: ${oldAtr ?? "-"} -> ${newAtr ?? "-"})';
}

/// Polls PC/SC readers on desktop and reports when a card is inserted,
/// removed or swapped, or when a reader is plugged in or out.
///
/// Reading the reader states does not open the card, so polling does not
/// disturb an operation in progress.
class CardPresenceWatcher {
  CardPresenceWatcher({this.interval = const Duration(milliseconds: 1500)});

  static final Logger _log = Logger('CardPresenceWatcher');

  final Duration interval;
  final Ccid _ccid = Ccid();
  final StreamController<List<CardPresenceChange>> _controller =
      StreamController<List<CardPresenceChange>>.broadcast();

  Timer? _timer;
  bool _polling = false;
  Map<String, String>? _last;

  Stream<List<CardPresenceChange>> get changes => _controller.stream;

  static bool get isSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.macOS);

  void start() {
    if (!isSupported || _timer != null) return;
    _timer = Timer.periodic(interval, (_) => _poll());
    _poll();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() {
    stop();
    _controller.close();
  }

  Future<void> _poll() async {
    if (_polling) return;
    _polling = true;
    try {
      final Map<String, String> now;
      try {
        now = await _ccid.cardPresence();
      } catch (e) {
        // No PC/SC service or no readers: treat as an empty list.
        _log.fine('cardPresence failed: $e');
        if (_last != null && _last!.isNotEmpty) _emit(_last!, const {});
        _last = const {};
        return;
      }
      final previous = _last;
      _last = Map.of(now);
      if (previous == null) return; // first snapshot, nothing to compare
      _emit(previous, now);
    } finally {
      _polling = false;
    }
  }

  void _emit(Map<String, String> before, Map<String, String> after) {
    final changes = <CardPresenceChange>[];
    for (final name in {...before.keys, ...after.keys}) {
      final a = before[name];
      final b = after[name];
      if (a != b) changes.add(CardPresenceChange(name, a, b));
    }
    if (changes.isNotEmpty && !_controller.isClosed) {
      _log.info('Card/reader change: $changes');
      _controller.add(changes);
    }
  }
}
