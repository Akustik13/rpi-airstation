/// Чому немає зв'язку зі станцією: розрізняємо «немає інтернету», «сервер недоступний»
/// і «сервер працює, але станція офлайн» (LWT `/status` = offline або давній retained state.ts).
enum LinkProblem { noInternet, server, stationOffline }

class LinkDiag {
  const LinkDiag(this.problem, {this.since, this.host = '', this.now});
  final LinkProblem problem;

  /// Коли станція востаннє дала дані (state.ts), якщо відомо.
  final DateTime? since;
  final String host;

  /// «Зараз» для тексту «з …» (у тестах фіксоване; інакше годинник телефона).
  final DateTime? now;

  /// Станція вважається офлайн, якщо її останні дані старші за це.
  static const staleAfter = Duration(minutes: 3);

  /// [brokerUp] — телефон зміг підключитися до сервера (MQTT); [peerStatus] — retained `/status`;
  /// [stateTs] — `ts` з останнього стану станції (секунди); [dnsOk] — адреса сервера резолвиться.
  static LinkDiag? of({
    required bool brokerUp,
    String? peerStatus,
    num? stateTs,
    bool dnsOk = true,
    String host = '',
    DateTime? now,
  }) {
    final since = stateTs == null || stateTs <= 0
        ? null
        : DateTime.fromMillisecondsSinceEpoch((stateTs * 1000).round());
    if (brokerUp) {
      final stale = since != null && (now ?? DateTime.now()).difference(since) > staleAfter;
      if (peerStatus == 'offline' || stale) return LinkDiag(LinkProblem.stationOffline, since: since, host: host, now: now);
      return null;
    }
    return LinkDiag(dnsOk ? LinkProblem.server : LinkProblem.noInternet, host: host);
  }

  /// «з 14:05» сьогодні або «з 16.12 14:05».
  static String sinceText(DateTime? t, {DateTime? now}) {
    if (t == null) return '';
    final n = now ?? DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final hm = '${two(t.hour)}:${two(t.minute)}';
    return t.year == n.year && t.month == n.month && t.day == n.day ? 'з $hm' : 'з ${two(t.day)}.${two(t.month)} $hm';
  }

  String get title => switch (problem) {
    LinkProblem.stationOffline => 'Станція офлайн ${sinceText(since, now: now)}'.trim(),
    LinkProblem.server => 'Сервер недоступний',
    LinkProblem.noInternet => 'Немає інтернету на телефоні',
  };

  String get detail => switch (problem) {
    LinkProblem.stationOffline =>
      'Сервер працює, але станція не на зв\'язку: перевірте живлення і Wi-Fi станції. Показано її останні дані.',
    LinkProblem.server =>
      'Телефон в інтернеті, але сервер${host.isEmpty ? '' : ' $host'} не відповідає (вимкнений NAS чи роутер?).',
    LinkProblem.noInternet => 'Перевірте Wi-Fi чи мобільний інтернет. Поруч зі станцією спробую Bluetooth.',
  };
}
