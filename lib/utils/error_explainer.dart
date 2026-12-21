// Human-readable, localized explanations for errors shown to the user.
//
// For the Russian UI every error is turned into three parts:
//   * what happened (short title),
//   * why it most likely happened,
//   * what the user can do about it,
// followed by the original technical text so nothing is lost for bug reports.
//
// For any other locale [ErrorExplainer.describe] returns the fallback text
// (the previous behaviour), so the English and other translations are not
// affected.

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../services/smdp_client.dart';
import 'apdu_exception.dart';
import 'error_codes.dart';

class ExplainedError {
  final String title;
  final String reason;
  final String advice;

  const ExplainedError(this.title, this.reason, this.advice);
}

class ErrorExplainer {
  ErrorExplainer._();

  /// Whether explanations should be produced for [context]'s locale.
  static bool isRussian(BuildContext? context) {
    if (context == null) return false;
    try {
      return Localizations.localeOf(context).languageCode == 'ru';
    } catch (_) {
      return false;
    }
  }

  /// Returns the text to show for [error].
  ///
  /// In the Russian UI this is a full explanation; otherwise [fallback]
  /// (or `error.toString()`) is returned unchanged.
  static String describe(
    BuildContext? context,
    Object error, {
    String? fallback,
  }) {
    final raw = _clean(error.toString());
    if (!isRussian(context)) return fallback ?? error.toString();
    final explained = explain(error);
    if (explained == null) {
      return 'Произошла непредвиденная ошибка.\n\n'
          'Что делать: попробуйте ещё раз. Если ошибка повторяется, '
          'переподключите ридер и перезапустите программу.\n\n'
          'Технические детали: $raw';
    }
    return format(explained, raw);
  }

  /// Formats an explanation together with the technical details.
  static String format(ExplainedError e, String raw) {
    final b = StringBuffer()
      ..writeln(e.title)
      ..writeln()
      ..writeln('Почему: ${e.reason}')
      ..writeln()
      ..writeln('Что делать: ${e.advice}');
    if (raw.isNotEmpty) {
      b
        ..writeln()
        ..write('Технические детали: $raw');
    }
    return b.toString().trimRight();
  }

  static String _clean(String s) {
    var r = s.trim();
    while (r.startsWith('Exception: ')) {
      r = r.substring('Exception: '.length);
    }
    return r;
  }

  /// Russian explanation for [error], or `null` if it is not recognised.
  static ExplainedError? explain(Object error) {
    if (error is SmdpException) {
      return _smdp(error.subjectCode, error.reasonCode) ??
          ExplainedError(
            'Сервер оператора (SM-DP+) отклонил запрос '
                '(код ${error.subjectCode} / ${error.reasonCode}).',
            'Сервер вернул код ошибки, для которого нет отдельного '
                'описания. Обычно это проблема с кодом активации или '
                'с самим заказом eSIM.',
            'Проверьте код активации и попробуйте ещё раз. Если не '
                'поможет, отправьте продавцу eSIM этот код ошибки.',
          );
    }
    if (error is TimeoutException) return _timeout;
    // dart:io types are matched by name so this file also compiles for web.
    final type = error.runtimeType.toString();
    if (type.contains('HandshakeException') || type.contains('TlsException')) {
      return _tls;
    }
    if (type.contains('SocketException')) return _network;
    if (error is CardBusyException) return _cardBusy;
    if (error is CatBusyException) return _catBusy;
    if (error is ProactiveRefreshException) return _refresh;
    if (error is ConditionOfUseNotSatisfiedException) {
      return const ExplainedError(
        'Карта сейчас не может выполнить эту команду.',
        'eSIM ещё не закончила предыдущую операцию (например, '
            'переключение профиля), или команда не разрешена в '
            'текущем состоянии.',
        'Подождите несколько секунд, переподключите ридер и повторите.',
      );
    }
    if (error is ApduException) return _sw(error.sw1, error.sw2);
    if (error is AppException) return _app(error);
    return explainText(error.toString());
  }

  /// Explanation from an error message string.
  static ExplainedError? explainText(String text) {
    final t = text;
    final l = t.toLowerCase();

    // SM-DP+ error re-thrown as text: "SM-DP+ Error (8.2.6, 3.8)"
    final smdp = RegExp(r'SM-DP\+ Error \(([\d.]+), ([\d.]+)\)').firstMatch(t);
    if (smdp != null) {
      final r = _smdp(smdp.group(1)!, smdp.group(2)!);
      if (r != null) return r;
    }

    // Installation result from the eUICC.
    final inst = RegExp(r'Installation Failed: (\w+)').firstMatch(t);
    if (inst != null) return _installReason(inst.group(1)!);

    final auth = RegExp(r'AuthenticateServer failed: (\w+)').firstMatch(t);
    if (auth != null) return _authCode(auth.group(1)!, server: true);
    final prep = RegExp(r'PrepareDownload failed: (\w+)').firstMatch(t);
    if (prep != null) return _authCode(prep.group(1)!, server: false);

    final op = RegExp(r'(ENABLE|DISABLE|DELETE|MEMORY_RESET)_FAILED:(\w+)')
        .firstMatch(t);
    if (op != null) return _profileOp(op.group(1)!, op.group(2)!);

    final sw = RegExp(r'SW=([0-9A-Fa-f]{2})([0-9A-Fa-f]{2})').firstMatch(t);
    if (sw != null) {
      return _sw(
        int.parse(sw.group(1)!, radix: 16),
        int.parse(sw.group(2)!, radix: 16),
      );
    }

    if (l.contains('did not respond within') || l.contains('timed out') ||
        l.contains('timeout')) {
      return _timeout;
    }
    final http = RegExp(r'Network Error (\d{3})').firstMatch(t);
    if (http != null) return _httpStatus(int.parse(http.group(1)!));
    if (l.contains('handshake') || l.contains('certificate_verify_failed') ||
        l.contains('tls')) {
      return _tls;
    }
    if (l.contains('failed host lookup') || l.contains('no address associated')) {
      return const ExplainedError(
        'Не удалось найти адрес сервера оператора.',
        'Имя сервера SM-DP+ не определяется (DNS). Либо в коде активации '
            'ошибка в адресе, либо нет интернета, либо DNS блокирует адрес.',
        'Проверьте адрес SM-DP+ в коде активации и интернет. Если включён '
            'VPN (например, Windscribe), убедитесь, что он подключён.',
      );
    }
    if (l.contains('failed to contact sm-dp+') ||
        l.contains('connection refused') ||
        l.contains('connection reset') ||
        l.contains('socketexception') ||
        l.contains('network is unreachable')) {
      return _network;
    }
    if (l.contains('client authentication failed')) {
      return const ExplainedError(
        'Сервер оператора не принял eSIM-карту.',
        'На этапе проверки карты (AuthenticateClient) сервер отказал. '
            'Часто так бывает, если код активации уже использован, '
            'привязан к другой карте (EID) или истёк.',
        'Попросите у продавца новый код активации (QR-код) для вашего EID.',
      );
    }
    if (l.contains('no profile metadata')) {
      return const ExplainedError(
        'Сервер не прислал данные профиля.',
        'Сервер оператора ответил, но не передал описание профиля. '
            'Обычно это временная ошибка сервера.',
        'Повторите попытку через пару минут.',
      );
    }
    if (l.contains('aid not selected') ||
        l.contains('application_not_found') ||
        l.contains('6a82')) {
      return _noIsdr;
    }
    if (l.contains('transceive failed') || l.contains('disconnected') ||
        l.contains('reader') && l.contains('not connected')) {
      return _readerLost;
    }
    if (l.contains('not found') && l.contains('notification')) {
      return const ExplainedError(
        'Уведомление не найдено на карте.',
        'Его уже отправили или удалили, возможно, другая программа.',
        'Обновите список уведомлений.',
      );
    }
    return null;
  }

  // ---------------------------------------------------------------------
  // Common explanations

  static const _timeout = ExplainedError(
    'Сервер оператора не ответил вовремя.',
    'Запрос к серверу SM-DP+ слишком долго оставался без ответа. Причины: '
        'медленный или нестабильный интернет, перегруженный сервер или '
        'блокировка сервера в вашей стране.',
    'Проверьте интернет и повторите. Если сервер заблокирован, подключите '
        'VPN (например, Windscribe с раздельным туннелированием только для '
        'NekokoLPA2) или прокси в настройках.',
  );

  static const _network = ExplainedError(
    'Нет связи с сервером оператора.',
    'Программа не смогла подключиться к серверу SM-DP+: нет интернета, '
        'соединение сброшено, или сервер недоступен из вашей сети.',
    'Проверьте интернет. Если сервер недоступен в вашей стране, включите '
        'VPN или прокси для NekokoLPA2 и повторите.',
  );

  static const _tls = ExplainedError(
    'Не удалось установить защищённое соединение с сервером.',
    'Ошибка TLS/сертификата. Так бывает, когда трафик перехватывает '
        'антивирус, корпоративная сеть или неправильно настроенный прокси, '
        'а также при неверных дате и времени на компьютере.',
    'Проверьте дату и время на компьютере, отключите проверку HTTPS '
        'в антивирусе или смените сеть/VPN.',
  );

  static const _cardBusy = ExplainedError(
    'Карта занята.',
    'eSIM-чип выполняет другую команду или с ним одновременно работает '
        'другая программа.',
    'Закройте другие программы для работы с картой (EasyLPAC, lpac и т.п.), '
        'подождите несколько секунд и повторите.',
  );

  static const _catBusy = ExplainedError(
    'Карта ждёт ответа от телефона/модема.',
    'На карте висит незавершённая служебная команда SIM Toolkit. Если '
        'сейчас переключить профиль, карта может «зависнуть».',
    'Выньте карту из ридера, вставьте снова и повторите.',
  );

  static const _refresh = ExplainedError(
    'Карта запросила перезапуск.',
    'После смены профиля eSIM просит устройство перечитать карту '
        '(команда REFRESH). Операция, скорее всего, уже выполнена.',
    'Переподключите ридер и обновите список профилей.',
  );

  static const _noIsdr = ExplainedError(
    'Карта не похожа на eSIM.',
    'В карте не найдено приложение управления eSIM (ISD-R). Это обычная '
        'SIM-карта, карта вставлена не той стороной, или у неё '
        'нестандартный идентификатор (AID).',
    'Проверьте, что вставлена именно eSIM-карта (eSTK.me, 5ber, 9eSIM и т.п.). '
        'Если карта нестандартная, добавьте её AID в настройках.',
  );

  static const _readerLost = ExplainedError(
    'Связь с ридером потеряна.',
    'USB-ридер отключился, карта вынута или Windows перевела USB-порт в '
        'режим энергосбережения.',
    'Переподключите ридер (лучше напрямую в порт компьютера, без '
        'USB-хаба), вставьте карту и повторите.',
  );

  // ---------------------------------------------------------------------
  // SM-DP+ (ES9+) subject/reason codes, GSMA SGP.22.

  static ExplainedError? _smdp(String subject, String reason) {
    final code = '$subject / $reason';
    String? why;
    String? todo;
    switch ('$subject|$reason') {
      case '8.1|4.8':
        why = 'на eSIM не хватает свободной памяти для этого профиля';
        todo = 'удалите ненужные профили и повторите';
        break;
      case '8.1|6.1':
        why = 'подпись eSIM-карты не прошла проверку на сервере';
        todo = 'повторите загрузку с самого начала; если не поможет — '
            'карта несовместима с этим оператором';
        break;
      case '8.1.1|2.2':
        why = 'для этого заказа серверу нужен EID карты, а он не передан';
        todo = 'обратитесь к продавцу eSIM и укажите EID вашей карты';
        break;
      case '8.1.1|3.1':
      case '8.2.1|3.1':
        why = 'этот профиль уже привязан к другой eSIM-карте (другой EID)';
        todo = 'попросите у продавца перевыпустить eSIM на ваш EID';
        break;
      case '8.1.1|3.8':
        why = 'EID вашей карты не совпадает с EID, на который выпущен профиль';
        todo = 'проверьте, что используете ту карту, для которой покупали '
            'eSIM, или попросите перевыпуск на ваш EID';
        break;
      case '8.1.2|6.1':
      case '8.1.3|6.1':
        why = 'сертификат eSIM-карты не принят сервером';
        todo = 'карта несовместима с этим оператором; используйте другую карту';
        break;
      case '8.1.2|6.3':
      case '8.1.3|6.3':
        why = 'у сертификата eSIM-карты истёк срок действия';
        todo = 'карта не может загружать профили этого оператора; нужна '
            'другая карта';
        break;
      case '8.11.1|3.9':
        why = 'сервер не доверяет корневому сертификату (CI) вашей карты';
        todo = 'карта несовместима с этим сервером; попробуйте другую карту';
        break;
      case '8.2|1.2':
        why = 'профиль ещё не выпущен оператором (не активирован)';
        todo = 'подождите или попросите продавца активировать eSIM';
        break;
      case '8.2|3.7':
        why = 'профиль уже был скачан ранее и больше недоступен';
        todo = 'коды активации одноразовые — попросите новый QR-код';
        break;
      case '8.2.1|1.2':
        why = 'у вас нет прав на загрузку этого профиля';
        todo = 'проверьте код активации или обратитесь к продавцу';
        break;
      case '8.2.1|3.3':
        why = 'профиль с этим ICCID недоступен (уже скачан или отменён)';
        todo = 'попросите новый код активации';
        break;
      case '8.2.1|3.5':
        why = 'профиль не может быть выпущен для загрузки';
        todo = 'обратитесь к продавцу eSIM';
        break;
      case '8.2.1|3.9':
      case '8.2.5|3.9':
        why = 'сервер не знает такой тип профиля';
        todo = 'обратитесь к продавцу eSIM';
        break;
      case '8.2.5|3.7':
        why = 'у оператора закончились свободные профили этого типа';
        todo = 'повторите позже или обратитесь к продавцу';
        break;
      case '8.2.5|4.3':
        why = 'для вашей карты/устройства нет подходящего профиля';
        todo = 'оператор может не поддерживать eSIM-адаптеры; уточните у продавца';
        break;
      case '8.2.6|3.1':
      case '8.2.6|3.3':
        why = 'код активации (Matching ID) не совпадает с выпущенным профилем';
        todo = 'проверьте, что код введён полностью и без лишних символов';
        break;
      case '8.2.6|3.8':
        why = 'код активации отклонён: он неверный, уже использован или истёк';
        todo = 'проверьте код; если он уже использовался, попросите у '
            'продавца новый QR-код';
        break;
      case '8.2.7|2.2':
        why = 'для этого профиля нужен код подтверждения, а он не введён';
        todo = 'введите код подтверждения (Confirmation Code) от продавца';
        break;
      case '8.2.7|3.8':
        why = 'код подтверждения неверный';
        todo = 'проверьте код подтверждения и введите его ещё раз';
        break;
      case '8.2.7|6.4':
        why = 'превышено число попыток ввода кода подтверждения';
        todo = 'попросите у продавца новый профиль';
        break;
      case '8.8|3.1':
        why = 'неверный идентификатор сервера SM-DP+';
        todo = 'проверьте код активации';
        break;
      case '8.8.1|3.8':
        why = 'адрес сервера SM-DP+ в коде активации неверный';
        todo = 'проверьте часть кода между первым и вторым символом «\$»';
        break;
      case '8.8.2|3.1':
      case '8.8.4|3.7':
        why = 'у сервера и вашей карты нет общего доверенного сертификата';
        todo = 'карта несовместима с этим оператором; нужна другая карта';
        break;
      case '8.8.3|3.1':
        why = 'сервер не поддерживает версию спецификации вашей карты';
        todo = 'карта несовместима с этим сервером';
        break;
      case '8.8.5|4.1':
        why = 'срок действия заказа на загрузку истёк';
        todo = 'попросите у продавца новый код активации';
        break;
      case '8.8.5|6.4':
        why = 'превышено число попыток загрузки этого профиля';
        todo = 'попросите у продавца сбросить заказ или выдать новый QR-код';
        break;
      case '8.9|4.2':
      case '8.9|5.1':
        why = 'сервер обнаружения профилей (SM-DS) недоступен или вернул ошибку';
        todo = 'повторите позже или введите код активации вручную';
        break;
      case '8.9.1|3.8':
        why = 'неверный адрес сервера SM-DS';
        todo = 'проверьте адрес в настройках';
        break;
      case '8.9.5|3.9':
        why = 'для вашей карты нет ожидающих профилей на SM-DS';
        todo = 'используйте код активации (QR-код) от продавца';
        break;
      case '8.10.1|3.9':
        why = 'сессия загрузки устарела — сервер её уже закрыл';
        todo = 'начните загрузку заново';
        break;
    }
    if (why != null) {
      return ExplainedError(
        'Сервер оператора (SM-DP+) отклонил загрузку (код $code).',
        '${_cap(why)}.',
        '${_cap(todo!)}.',
      );
    }
    // Generic reason classes.
    switch (reason) {
      case '4.4':
        return ExplainedError(
          'Сервер оператора занят (код $code).',
          'Сервер временно не может обработать запрос.',
          'Повторите через несколько минут.',
        );
      case '1.1':
      case '4.2':
        return ExplainedError(
          'Внутренняя ошибка сервера оператора (код $code).',
          'Сбой на стороне сервера SM-DP+, ваша карта тут ни при чём.',
          'Повторите позже. Если ошибка не уходит — сообщите продавцу.',
        );
    }
    return null;
  }

  // ---------------------------------------------------------------------
  // eUICC profile installation result (SGP.22 ErrorReason).

  static ExplainedError _installReason(String name) {
    const title = 'Карта не смогла установить профиль.';
    switch (name) {
      case 'installFailedDueToIccidAlreadyExistsOnEuicc':
        return const ExplainedError(
          title,
          'Профиль с таким же ICCID уже есть на этой карте.',
          'Откройте список профилей — профиль, скорее всего, уже установлен.',
        );
      case 'installFailedDueToInsufficientMemoryForProfile':
        return const ExplainedError(
          title,
          'На eSIM не хватает памяти для этого профиля.',
          'Удалите ненужные профили и повторите загрузку. Код активации '
              'после такой ошибки может стать недействительным — тогда '
              'понадобится новый.',
        );
      case 'installFailedDueToInterruption':
        return const ExplainedError(
          title,
          'Запись профиля была прервана: карта или ридер отключились во '
              'время записи.',
          'Не трогайте ридер во время установки. Подключите его напрямую '
              'к компьютеру, без USB-хаба, и повторите.',
        );
      case 'installFailedDueToPEProcessingError':
      case 'installFailedDueToDataMismatch':
      case 'bspStructureError':
        return const ExplainedError(
          title,
          'Данные профиля повреждены или несовместимы с картой.',
          'Повторите загрузку. Если ошибка повторяется, профиль несовместим '
              'с этой картой — сообщите продавцу.',
        );
      case 'invalidSignature':
      case 'bspSecurityError':
        return const ExplainedError(
          title,
          'Подпись пакета профиля не прошла проверку на карте.',
          'Повторите загрузку с самого начала. При повторе ошибки '
              'профиль несовместим с картой.',
        );
      case 'invalidTransactionId':
        return const ExplainedError(
          title,
          'Сессия загрузки не совпадает с той, что открыта на карте.',
          'Переподключите ридер и начните загрузку заново.',
        );
      case 'unsupportedProfileClass':
      case 'enterpriseProfilesNotSupported':
      case 'enterpriseProfileNotAllowed':
      case 'enterpriseProfilesOnly':
        return const ExplainedError(
          title,
          'Карта не поддерживает этот класс профиля (например, '
              'корпоративный или тестовый).',
          'Этот профиль нельзя установить на данную карту.',
        );
      case 'pprNotAllowed':
        return const ExplainedError(
          title,
          'В профиле есть ограничения оператора (правила PPR), которые '
              'карта не разрешает.',
          'Обратитесь к продавцу eSIM.',
        );
      default:
        return const ExplainedError(
          title,
          'Карта вернула ошибку при установке профиля.',
          'Повторите загрузку. Если не поможет — проверьте свободную память '
              'и попробуйте другой ридер.',
        );
    }
  }

  // AuthenticateServer / PrepareDownload errors returned by the eUICC.
  static ExplainedError _authCode(String name, {required bool server}) {
    final title = server
        ? 'Карта не доверяет серверу оператора.'
        : 'Карта отказалась готовить загрузку профиля.';
    switch (name) {
      case 'invalidCertificate':
      case 'ciPKUnknown':
      case 'invalidOid':
        return ExplainedError(
          title,
          'Сертификат сервера SM-DP+ не подходит к вашей карте (разные '
              'корневые сертификаты GSMA).',
          'Этот оператор несовместим с вашей eSIM-картой.',
        );
      case 'revokedCert':
      case 'invalidCertOrCrlTime':
        return ExplainedError(
          title,
          'Сертификат сервера отозван или просрочен.',
          'Проверьте дату на компьютере; иначе — проблема на стороне оператора.',
        );
      case 'noSession':
      case 'transactionIdError':
      case 'invalidTransactionId':
      case 'euiccChallengeMismatch':
        return ExplainedError(
          title,
          'Сессия загрузки на карте сбросилась (карту переподключили или '
              'загрузку запустили повторно).',
          'Начните загрузку заново и не отключайте ридер.',
        );
      case 'invalidIccid':
        return ExplainedError(
          title,
          'Неверный ICCID профиля.',
          'Проверьте код активации.',
        );
      default:
        return ExplainedError(
          title,
          'Карта вернула ошибку «$name».',
          'Повторите загрузку с начала.',
        );
    }
  }

  static ExplainedError _profileOp(String op, String result) {
    final action = switch (op) {
      'ENABLE' => 'включить профиль',
      'DISABLE' => 'выключить профиль',
      'DELETE' => 'удалить профиль',
      _ => 'сбросить память карты',
    };
    final title = 'Не удалось $action.';
    switch (result) {
      case 'iccidOrAidNotFound':
        return ExplainedError(title, 'Профиль не найден на карте.',
            'Обновите список профилей.');
      case 'profileNotInDisabledState':
        return ExplainedError(
          title,
          op == 'DELETE'
              ? 'Нельзя удалить включённый профиль.'
              : 'Профиль уже включён.',
          op == 'DELETE'
              ? 'Сначала выключите профиль или включите другой, затем удалите.'
              : 'Ничего делать не нужно.',
        );
      case 'profileNotInEnabledState':
        return ExplainedError(title, 'Профиль уже выключен.',
            'Ничего делать не нужно.');
      case 'disallowedByPolicy':
      case 'disallowedByEnterpriseRule':
        return ExplainedError(
          title,
          'Оператор запретил это действие правилами профиля (PPR).',
          'Это ограничение оператора, обойти его нельзя.',
        );
      case 'catBusy':
        return ExplainedError(title, _catBusy.reason, _catBusy.advice);
      case 'nothingToDelete':
        return ExplainedError(title, 'На карте нечего удалять.',
            'Ничего делать не нужно.');
      case 'noResetOptionsSelected':
        return ExplainedError(title, 'Не выбрано, что именно сбрасывать.',
            'Отметьте хотя бы один пункт.');
      default:
        return ExplainedError(
          title,
          'Карта вернула ошибку «$result».',
          'Переподключите ридер и повторите.',
        );
    }
  }

  // ISO 7816 status words.
  static ExplainedError _sw(int sw1, int sw2) {
    final code = '${sw1.toRadixString(16).padLeft(2, '0')}'
            '${sw2.toRadixString(16).padLeft(2, '0')}'
        .toUpperCase();
    final title = 'Карта отклонила команду (SW $code).';
    if (sw1 == 0x6A && sw2 == 0x82) return _noIsdr;
    if (sw1 == 0x68 && sw2 == 0x81) return _cardBusy;
    if (sw1 == 0x6A && sw2 == 0x80) {
      return ExplainedError(title, 'Карта не поняла переданные данные.',
          'Уменьшите «Размер сегмента APDU» в настройках и повторите.');
    }
    if (sw1 == 0x6A && sw2 == 0x88) {
      return ExplainedError(title, 'Карта не поддерживает эту команду.',
          'Функция недоступна на вашей модели eSIM.');
    }
    if (sw1 == 0x67 || (sw1 == 0x6F && sw2 == 0x00)) {
      return ExplainedError(
        title,
        'Карта не приняла блок данных такого размера.',
        'Уменьшите «Размер сегмента APDU» в настройках (например, до 120) '
            'и повторите.',
      );
    }
    if (sw1 == 0x69 && sw2 == 0x82) {
      return ExplainedError(title, 'Нет прав на выполнение команды.',
          'Переподключите ридер и повторите.');
    }
    return ExplainedError(title, 'Карта вернула код ошибки $code.',
        'Переподключите ридер и повторите.');
  }

  static ExplainedError _httpStatus(int status) {
    if (status == 403 || status == 451) {
      return ExplainedError(
        'Сервер оператора запретил доступ (HTTP $status).',
        'Сервер отклоняет запросы из вашей страны или сети.',
        'Подключите VPN (например, Германия или Польша) для NekokoLPA2 и '
            'повторите.',
      );
    }
    if (status == 404) {
      return const ExplainedError(
        'Сервер оператора не найден (HTTP 404).',
        'По этому адресу нет сервера SM-DP+ — возможно, ошибка в коде '
            'активации или неправильно настроен прокси.',
        'Проверьте адрес SM-DP+ и настройки прокси.',
      );
    }
    if (status == 407) {
      return const ExplainedError(
        'Прокси требует авторизацию (HTTP 407).',
        'Настроенный прокси не пропускает запрос без логина.',
        'Проверьте настройки прокси.',
      );
    }
    if (status >= 500) {
      return ExplainedError(
        'Сбой сервера оператора (HTTP $status).',
        'Сервер SM-DP+ временно не работает.',
        'Повторите через несколько минут.',
      );
    }
    return ExplainedError(
      'Сервер оператора вернул ошибку HTTP $status.',
      'Запрос не был принят сервером.',
      'Проверьте код активации и настройки прокси, затем повторите.',
    );
  }

  static ExplainedError? _app(AppException e) {
    switch (e.code) {
      case AppErrorCode.ERROR_CARD_NOT_PRESENT:
        return const ExplainedError(
          'Карта не обнаружена.',
          'В ридере нет карты, или она плохо контактирует.',
          'Вставьте eSIM-карту в ридер до упора и повторите.',
        );
      case AppErrorCode.ERROR_CARD_UNSUPPORTED:
      case AppErrorCode.ERROR_APPLICATION_NOT_FOUND:
        return _noIsdr;
      case AppErrorCode.ERROR_CONDITION_OF_USE_NOT_SATISFIED:
        return explain(ConditionOfUseNotSatisfiedException(0x69, 0x85, ''));
      case AppErrorCode.ERROR_CHANNEL_OPEN_FAILED:
      case AppErrorCode.ERROR_OMAPI_CHANNEL_OPEN_FAILED:
        return const ExplainedError(
          'Не удалось открыть канал к карте.',
          'Карта занята другой программой или исчерпаны логические каналы.',
          'Закройте другие программы для работы с картой, переподключите '
              'ридер и повторите.',
        );
      case AppErrorCode.ERROR_TRANSACTION_FAILED:
        return _readerLost;
      case AppErrorCode.ERROR_REMOTE_TIMEOUT:
      case AppErrorCode.ERROR_BLUETOOTH_TIMEOUT:
        return const ExplainedError(
          'Ридер не отвечает.',
          'Ридер не ответил за отведённое время.',
          'Переподключите ридер и повторите.',
        );
      case AppErrorCode.ERROR_REMOTE_WRONG_PASSWORD:
      case AppErrorCode.ERROR_REMOTE_AUTH_FAILED:
        return const ExplainedError(
          'Удалённый ридер не принял пароль.',
          'Неверный пароль доступа к удалённому ридеру.',
          'Проверьте пароль в настройках удалённого ридера.',
        );
      case AppErrorCode.ERROR_REMOTE_CONNECTION_FAILED:
        return _network;
      default:
        return e.message != null ? explainText(e.message!) : null;
    }
  }

  static String _cap(String s) =>
      s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
}
