import 'package:convert/convert.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'pcsc/dart_pcsc.dart';
import 'ccid.dart';
import 'ccid_platform_interface.dart';

/// An implementation of [CcidPlatform] that uses dart_pcsc.
class PcscCcid extends CcidPlatform {
  final context = Context(Scope.user);
  final readerCardMap = <String, Card>{};
  var _initialized = false;

  _init() async {
    if (!_initialized) {
      _initialized = true;
      await context.establish();
    }
  }

  @override
  Future<List<String>> listReaders() async {
    await _init();
    return await context.listReaders();
  }

  @override
  Future<Map<String, String>> listReaderATRs() async {
    await _init();
    return await context.listReadersWithAtr();
  }

  // Separate context so polling never runs on the context used for APDUs.
  Context? _watchContext;

  @override
  Future<Map<String, String>> cardPresence() async {
    var ctx = _watchContext;
    if (ctx == null) {
      ctx = Context(Scope.user);
      await ctx.establish();
      _watchContext = ctx;
    }
    try {
      return await ctx.cardPresence();
    } catch (e) {
      // The PC/SC service restarts when the last reader is unplugged on
      // Windows, invalidating the context; start fresh next time.
      _watchContext = null;
      try {
        await ctx.release();
      } catch (_) {}
      rethrow;
    }
  }

  @override
  Future<CcidCard> connect(String reader) async {
    final card = await context.connect(reader, ShareMode.shared, Protocol.any);
    readerCardMap[reader] = card;
    return CcidCard(reader, card.atr);
  }

  @override
  Future<String> powerCycle(String reader) async {
    final card = await context.connect(reader, ShareMode.shared, Protocol.any);
    readerCardMap[reader] = card;
    return card.atr;
  }

  @override
  Future<String?> transceive(String reader, String capdu) async {
    final card = readerCardMap[reader];
    if (card == null) {
      throw Exception('Card not connected');
    }
    final apdu = Uint8List.fromList(hex.decode(capdu));
    final rapdu = await card.transmit(apdu);
    return hex.encode(rapdu);
  }

  @override
  Future<void> disconnect(String reader) async {
    final card = readerCardMap.remove(reader);
    if (card != null) {
      await card.disconnect(Disposition.resetCard);
    }
    return Future.value();
  }
}
