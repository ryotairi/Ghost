// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Russian (`ru`).
class AppLocalizationsRu extends AppLocalizations {
  AppLocalizationsRu([String locale = 'ru']) : super(locale);

  @override
  String get navDashboard => 'Обзор';

  @override
  String get navProfiles => 'Профили';

  @override
  String get navGroups => 'Группы';

  @override
  String get navConnections => 'Соединения';

  @override
  String get navLogs => 'Логи';

  @override
  String get navSettings => 'Настройки';

  @override
  String get commonCancel => 'Отмена';

  @override
  String get commonSave => 'Сохранить';

  @override
  String get commonAdd => 'Добавить';

  @override
  String get dashboardStatusDisconnected => 'Отключено';

  @override
  String get dashboardStatusConnecting => 'Подключение...';

  @override
  String get dashboardStatusConnected => 'Подключено';

  @override
  String get dashboardCheckConnection => 'Проверить соединение';

  @override
  String dashboardConnectionResult(String ip, String country) {
    return '$ip · $country';
  }

  @override
  String dashboardConnectionCheckFailed(String error) {
    return 'Не удалось проверить соединение: $error';
  }

  @override
  String get dashboardUpload => 'Отдача';

  @override
  String get dashboardDownload => 'Загрузка';

  @override
  String get dashboardDisconnect => 'Отключить';

  @override
  String get dashboardStarting => 'Запуск...';

  @override
  String get dashboardConnect => 'Подключить';

  @override
  String dashboardUptime(String duration) {
    return '$duration';
  }

  @override
  String get dashboardWaitingForSingbox => 'Ожидание готовности sing-box...';

  @override
  String get dashboardTapConnectHint =>
      'Нажмите кнопку питания, чтобы запустить активный профиль.';

  @override
  String dashboardTotalLabel(String total) {
    return 'итого $total';
  }

  @override
  String get dashboardSession => 'Сессия';

  @override
  String get dashboardSessionUptime => 'Аптайм';

  @override
  String get dashboardConnectionsLabel => 'соединение(я)';

  @override
  String get dashboardSessionTotals => 'итого отдача / загрузка';

  @override
  String get dashboardNoActiveProfile =>
      'Нет активного профиля. Добавьте его на странице «Профили» и вернитесь.';

  @override
  String dashboardActiveProfile(String name) {
    return 'Активный профиль: $name';
  }

  @override
  String get dashboardStats => 'Статистика';

  @override
  String get dashboardManageProfiles => 'Управление профилями';

  @override
  String get profilesAdd => 'Добавить профиль';

  @override
  String get profilesScanQr => 'Сканировать QR-код';

  @override
  String get profilesScanUnsupported => 'Сканирование QR доступно на Android.';

  @override
  String get profilesScanInvalid =>
      'QR-код не содержит поддерживаемую подписку или прокси-ссылку.';

  @override
  String get profilesShare => 'Поделиться';

  @override
  String get profilesShareLink => 'Поделиться ссылкой';

  @override
  String get profilesCopyLink => 'Копировать ссылку';

  @override
  String get profilesShowQr => 'Показать QR';

  @override
  String get profilesLinkCopied => 'Ссылка скопирована';

  @override
  String get profilesShareUnavailable =>
      'Этот профиль нельзя экспортировать как одиночную прокси-ссылку.';

  @override
  String get profilesQrUnavailable =>
      'Ссылка слишком велика для QR-кода или создание QR недоступно.';

  @override
  String get profilesEmpty => 'Пока нет профилей.';

  @override
  String get profilesEmptyHint => 'Добавьте профиль, чтобы подключаться.';

  @override
  String get profilesDeleteConfirmTitle => 'Удалить профиль?';

  @override
  String profilesDeleteConfirmBody(String name) {
    return 'Профиль «$name» будет удалён навсегда.';
  }

  @override
  String profilesActiveSnackbar(String name) {
    return 'Профиль «$name» теперь активный';
  }

  @override
  String get profilesSetActive => 'Сделать активным';

  @override
  String profilesUpdated(String date) {
    return 'обновлён $date';
  }

  @override
  String profilesRemoteUrl(String url) {
    return 'источник: $url';
  }

  @override
  String get profilesActionsTooltip => 'Действия с профилем';

  @override
  String get profilesActiveMenu => 'Активный профиль';

  @override
  String get profilesEdit => 'Изменить';

  @override
  String get profilesDelete => 'Удалить';

  @override
  String get profilesRemoteUrlMode => 'Удалённый URL';

  @override
  String get profilesPasteJson => 'Вставить JSON';

  @override
  String get profilesName => 'Название';

  @override
  String get profilesConfigUrl => 'URL конфигурации';

  @override
  String get profilesConfigUrlHint =>
      'https://example.com/config.json или happ://crypt/...';

  @override
  String get profilesEncryptedLinkDetected => 'Обнаружена зашифрованная ссылка';

  @override
  String get profilesDecryptLink => 'Расшифровать';

  @override
  String get profilesConfigLabel =>
      'Конфигурация (sing-box JSON или share-ссылки)';

  @override
  String get profilesConfigHint => '{ \"outbounds\": [ ... ] } or vless://...';

  @override
  String get profilesInvalidConfig =>
      'Конфигурация не является корректным JSON-конфигом sing-box или подпиской.';

  @override
  String get profilesJsonEmpty => 'JSON-объект пуст';

  @override
  String get profilesJsonObjectExpected => 'Ожидался JSON-объект';

  @override
  String profilesInvalidFetched(String detail) {
    return 'Загруженное содержимое не является корректной конфигурацией или подпиской:\n$detail';
  }

  @override
  String get profilesRemoteRawUnsupported =>
      'Удалённая подписка должна содержать поддерживаемый прокси. Полные конфиги sing-box можно импортировать только вручную.';

  @override
  String profilesFetchFailed(String error) {
    return 'Ошибка загрузки: $error';
  }

  @override
  String get profilesNameRequired => 'Введите название профиля.';

  @override
  String profilesAddedSnackbar(String name) {
    return 'Профиль «$name» добавлен';
  }

  @override
  String profilesInvalidEditorConfig(String reason) {
    return 'Некорректная конфигурация: $reason';
  }

  @override
  String get profilesNameEmpty => 'Название не может быть пустым.';

  @override
  String profilesSavedSnackbar(String name) {
    return 'Профиль «$name» сохранён';
  }

  @override
  String get profilesDeletedSnackbar => 'Профиль удалён';

  @override
  String get profilesEditorTitle => 'Редактирование профиля';

  @override
  String get profilesDiscardTooltip => 'Отменить изменения';

  @override
  String profilesFetchedFrom(String url) {
    return 'Загружено из: $url';
  }

  @override
  String get profilesUpdateSubscription => 'Обновить подписку';

  @override
  String profilesUpdating(String name) {
    return 'Обновление $name...';
  }

  @override
  String profilesUpdateOk(String name) {
    return 'Обновлено: $name';
  }

  @override
  String profilesUpdateFailed(String error) {
    return 'Не удалось обновить: $error';
  }

  @override
  String get profilesCryptUnsupported =>
      'Этот тип шифрованных ссылок пока не поддерживается.';

  @override
  String get profilesCryptInvalid => 'Не удалось расшифровать ссылку подписки.';

  @override
  String get profilesUpdateAll => 'Обновить все подписки';

  @override
  String get profilesUpdatingAll => 'Обновление подписок...';

  @override
  String profilesUpdateAllResult(int updated, int total) {
    return 'Обновлено $updated из $total подписок';
  }

  @override
  String get profilesNoSubscriptions => 'Нет подписок для обновления';

  @override
  String get subscriptionUpdateModeDialogTitle => 'Как обновить?';

  @override
  String get subscriptionUpdateModeDirect => 'Напрямую';

  @override
  String get subscriptionUpdateModeWhitelist => '🇷🇺 При белых списках';

  @override
  String get subscriptionUpdateWhitelistHelpTooltip =>
      'Что такое режим белых списков?';

  @override
  String get subscriptionUpdateWhitelistHelpTitle => 'При белых списках';

  @override
  String get subscriptionUpdateWhitelistHelpText =>
      'Для России. Трафик идёт через Яндекс Переводчик; ссылка на подписку, данные устройства и серверы подписки зашифрованы и скрыты от Яндекса.';

  @override
  String get subscriptionUpdateWhitelistHelpClose => 'Понятно';

  @override
  String get groupsTestAllTooltip => 'Проверить все задержки';

  @override
  String get groupsRefreshTooltip => 'Обновить';

  @override
  String get groupsEmpty => 'В активной конфигурации нет прокси-групп.';

  @override
  String groupsLoadFailed(String error) {
    return 'Не удалось загрузить прокси: $error';
  }

  @override
  String groupsSelectionFailed(String error) {
    return 'Не удалось выбрать: $error';
  }

  @override
  String groupsSubtitle(String type, String selection, int count) {
    return '$type - $selection - узлов: $count';
  }

  @override
  String get groupsTimeout => 'таймаут';

  @override
  String get groupsTestGroupTooltip => 'Проверить задержки группы';

  @override
  String get groupsTestDelayTooltip => 'Проверить задержку';

  @override
  String get groupsNothingSelected => 'ничего не выбрано';

  @override
  String get groupsConnectToInspect =>
      'Подключитесь, чтобы просмотреть прокси-группы.';

  @override
  String get groupsClashApiHint =>
      'Clash API доступен только во время работы sing-box.';

  @override
  String get groupsRetry => 'Повторить';

  @override
  String get serverSelectionHint =>
      'Выберите сервер. Для каждой подписки создаётся отдельная группа; обычные профили собраны в группе «Без группы».';

  @override
  String serverSelectionGroupSubtitle(String selected, int count) {
    return '$selected - узлов: $count';
  }

  @override
  String get serverSelectionEmpty => 'Пока нет серверов для выбора.';

  @override
  String get serverSelectionEmptyHint =>
      'Добавьте конфигурацию или подписку на странице «Профили».';

  @override
  String get serverSortTooltip => 'Сортировка серверов';

  @override
  String get serverSortOrigin => 'Порядок провайдера';

  @override
  String get serverSortPing => 'По пингу';

  @override
  String get serverSortName => 'По названию';

  @override
  String get serverSelectionUngrouped => 'Без группы';

  @override
  String connectionsRefreshFailed(String error) {
    return 'Не удалось обновить: $error';
  }

  @override
  String connectionsCloseFailed(String error) {
    return 'Не удалось закрыть: $error';
  }

  @override
  String connectionsCloseAllFailed(String error) {
    return 'Не удалось закрыть все: $error';
  }

  @override
  String get connectionsRefreshTooltip => 'Обновить сейчас';

  @override
  String get connectionsCloseAllTooltip => 'Закрыть все соединения';

  @override
  String get connectionsEmpty => 'Нет активных соединений.';

  @override
  String connectionsActiveCount(int count) {
    return 'активных: $count';
  }

  @override
  String connectionsTotals(String up, String down) {
    return 'отдача $up / загрузка $down';
  }

  @override
  String get connectionsUnknownHost => 'неизвестный хост';

  @override
  String get connectionsCloseTooltip => 'Закрыть соединение';

  @override
  String connectionsChains(String chains) {
    return 'цепочка: $chains';
  }

  @override
  String connectionsRule(String rule) {
    return 'правило: $rule';
  }

  @override
  String get connectionsConnectToInspect =>
      'Подключитесь, чтобы просмотреть активные соединения.';

  @override
  String get connectionsSingboxHint =>
      'Список соединений предоставляется запущенным sing-box.';

  @override
  String get logsExitSelectMode => 'Выйти из режима выделения текста';

  @override
  String get logsSelectAll => 'Выделить весь текст';

  @override
  String get logsCopyAllTooltip => 'Скопировать все логи';

  @override
  String get logsCopied => 'Логи скопированы';

  @override
  String get logsAutoScrollOn => 'Автопрокрутка: вкл';

  @override
  String get logsAutoScrollOff => 'Автопрокрутка: выкл';

  @override
  String get logsClearTooltip => 'Очистить логи';

  @override
  String get logsFilterAll => 'все';

  @override
  String get logsFilterProcess => 'процесс';

  @override
  String get logsFilterDebug => 'отладка';

  @override
  String get logsFilterInfo => 'инфо';

  @override
  String get logsFilterWarning => 'предупреждение';

  @override
  String get logsFilterError => 'ошибка';

  @override
  String get logsStreaming => 'Стриминг логов API';

  @override
  String get logsNotStreaming =>
      'Нет стриминга - подключитесь, чтобы получать логи API';

  @override
  String logsEntriesCount(int count) {
    return 'записей: $count';
  }

  @override
  String get logsEmpty => 'Записей с этим фильтром пока нет.';

  @override
  String get settingsSavedSnackbar =>
      'Настройки сохранены - применятся при следующем подключении';

  @override
  String get settingsTabGeneral => 'Общие';

  @override
  String get settingsTabApps => 'Приложения';

  @override
  String get settingsTabRoutes => 'Маршруты';

  @override
  String get settingsSectionInbound => 'Локальный входящий прокси';

  @override
  String get settingsInboundSubtitle =>
      'Локальные прокси, к которым подключаются ваши приложения - каждый тип может работать одновременно на своём порту';

  @override
  String get settingsListenAddress => 'Адрес прослушивания';

  @override
  String get settingsListenAddressError =>
      'Введите адрес прослушивания (например, 127.0.0.1)';

  @override
  String get settingsPort => 'Порт';

  @override
  String get settingsPortRangeError => 'Порт должен быть от 1 до 65535';

  @override
  String get settingsUsernameLabel => 'Имя пользователя (необязательно)';

  @override
  String get settingsUsernameHelper =>
      'Оставьте пустым, чтобы отключить аутентификацию';

  @override
  String get settingsPasswordLabel => 'Пароль (необязательно)';

  @override
  String get settingsConnectionMode => 'Режим подключения';

  @override
  String get settingsConnectionModeSubtitle =>
      'Как другие приложения попадают в прокси - применяется при следующем подключении';

  @override
  String get settingsConnectionModeTun => 'TUN';

  @override
  String get settingsConnectionModeProxy => 'Прокси';

  @override
  String get settingsConnectionModeTunHint =>
      'Весь трафик через виртуальный интерфейс (VPN)';

  @override
  String get settingsConnectionModeProxyHint =>
      'Приложения сами используют локальные прокси-порты';

  @override
  String get settingsSectionTunnel => 'Туннель';

  @override
  String get settingsTunnelSubtitle =>
      'TCP/IP-стек tun-интерфейса, который открывает туннель - применяется при следующем подключении';

  @override
  String get settingsLinuxTunHint =>
      'В Linux для TUN нужен root: при подключении Ghost спросит пароль sudo (или один раз выдайте бинарнику CAP_NET_ADMIN через setcap)';

  @override
  String get settingsWindowsTunHint =>
      'В Windows для TUN нужно запускать Ghost от имени администратора. Режим «Прокси» работает без прав администратора';

  @override
  String get settingsTunStackLabel => 'Стек TUN';

  @override
  String get settingsTunStackHelper => 'sing-box tun.stack (только режим TUN)';

  @override
  String get settingsTunStackSystemHint => 'system: стек ядра (нужен root)';

  @override
  String get settingsTunStackMixedHint => 'mixed: gvisor TCP + system UDP';

  @override
  String get settingsTunStackGvisorHint =>
      'gvisor: TCP+UDP в пространстве пользователя (рекомендуется)';

  @override
  String get settingsSniffer => 'Сниффер';

  @override
  String get settingsSnifferSubtitle =>
      'Определять протокол и hostname входящих соединений (туннель и локальные прокси)';

  @override
  String get settingsSectionDns => 'DNS';

  @override
  String get settingsDnsSubtitle =>
      'Серверы для секции dns sing-box - применяются, когда у подключённого профиля нет своих';

  @override
  String get settingsDnsTypeLabel => 'Тип';

  @override
  String get settingsDnsAddressLabel => 'Адрес';

  @override
  String get settingsDnsLocalHint => '(системный резолвер)';

  @override
  String get settingsDnsAddressHintIp => '8.8.8.8';

  @override
  String get settingsDnsAddressHintDoh => 'dns.google';

  @override
  String get settingsDnsLocalHelper => 'Используется системный резолвер';

  @override
  String get settingsDnsAddressError => 'Введите адрес DNS-сервера';

  @override
  String get settingsRemoveServerTooltip => 'Удалить сервер';

  @override
  String get settingsDnsPortDefault53 => 'Порт по умолчанию 53';

  @override
  String get settingsDnsPortDefault853 => 'Порт по умолчанию 853';

  @override
  String get settingsAddServer => 'Добавить сервер';

  @override
  String get settingsDnsStrategyLabel => 'Стратегия DNS';

  @override
  String get settingsDnsStrategyHelper =>
      'Предпочитаемая версия IP для ответов DNS (dns.strategy)';

  @override
  String get settingsDnsHijack => 'Перехватывать DNS-запросы';

  @override
  String get settingsDnsHijackSubtitle =>
      'Отвечать на DNS-запросы к любому серверу через DNS-серверы, указанные выше';

  @override
  String get settingsSectionConnection => 'Подключение';

  @override
  String get settingsClashApiUrlLabel => 'Clash API URL';

  @override
  String get settingsClashApiSecretLabel => 'Секрет Clash API';

  @override
  String get settingsClashSecretHelper =>
      'Оставьте пустым, если у API нет секрета';

  @override
  String get settingsLogLevelLabel => 'Уровень логирования';

  @override
  String get settingsSystemProxy => 'Включить системный прокси';

  @override
  String get settingsSystemProxySubtitle =>
      'Направляет системный прокси ОС на mixed-порт, пока есть активное подключение';

  @override
  String get settingsSaveButton => 'Сохранить настройки';

  @override
  String get settingsSectionAppearance => 'Оформление';

  @override
  String get settingsThemeSystem => 'Как в системе';

  @override
  String get settingsThemeLight => 'Светлая';

  @override
  String get settingsThemeDark => 'Тёмная';

  @override
  String get settingsSectionAccent => 'Акцентный цвет';

  @override
  String get settingsAccentSubtitle =>
      'Цвет кнопок, выделений и переключателей.';

  @override
  String get settingsAccentSystem => 'Системный';

  @override
  String get settingsAccentViolet => 'Фиолетовый';

  @override
  String get settingsAccentBlue => 'Синий';

  @override
  String get settingsAccentTeal => 'Бирюзовый';

  @override
  String get settingsAccentGreen => 'Зелёный';

  @override
  String get settingsAccentAmber => 'Янтарный';

  @override
  String get settingsAccentOrange => 'Оранжевый';

  @override
  String get settingsAccentRed => 'Красный';

  @override
  String get settingsAccentPink => 'Розовый';

  @override
  String get settingsAccentSystemUnavailable =>
      'Системный акцент доступен на Android 12+; иначе используется фирменный фиолетовый.';

  @override
  String get settingsAmoled => 'Чёрный цвет фона';

  @override
  String get settingsAmoledSubtitle =>
      'Истинно чёрные поверхности в тёмной теме — экономит заряд на OLED-экранах.';

  @override
  String get settingsSectionAbout => 'О приложении';

  @override
  String get settingsGhostClient => 'ghost client';

  @override
  String get settingsGhostClientSubtitle => 'Material 3-клиент для sing-box';

  @override
  String get settingsAboutThisApp => 'О приложении';

  @override
  String get settingsAboutLegalese => 'GUI-клиент для sing-box.';

  @override
  String get settingsCheckUpdates => 'Проверить обновления';

  @override
  String get settingsAutomaticUpdates => 'Автоматическая проверка обновлений';

  @override
  String get settingsAutomaticUpdatesSubtitle =>
      'Проверять релизы Ghost при запуске';

  @override
  String get updateAvailableTitle => 'Доступно обновление';

  @override
  String updateAvailableBody(String latest, String current) {
    return 'Доступна версия Ghost $latest. Установлена версия: $current.';
  }

  @override
  String get updateDownload => 'Скачать';

  @override
  String get updateCheckLatest => 'У вас последняя версия';

  @override
  String get updateCheckFailed => 'Не удалось проверить обновления';

  @override
  String get settingsBackendTitle => 'Бэкенд';

  @override
  String get settingsBackendSubtitle =>
      'Субпроцесс sing-box + клиент Clash REST/WS (lib/backend)';

  @override
  String get settingsClashApiNote =>
      'Некоторые изменения вступят в силу при следующем подключении.';

  @override
  String get settingsRoutesDescription =>
      'Правила вставляются выше собственных правил профиля; для применения переподключитесь.';

  @override
  String get settingsRoutesAddRule => 'Добавить правило';

  @override
  String get settingsRoutesEnabledTooltip => 'Включено';

  @override
  String get settingsRoutesEditRule => 'Изменить правило';

  @override
  String get settingsRoutesDeleteRule => 'Удалить правило';

  @override
  String get settingsRoutesMoveUp => 'Переместить вверх';

  @override
  String get settingsRoutesMoveDown => 'Переместить вниз';

  @override
  String get settingsRoutesMatchAll => 'совпадает со всем';

  @override
  String settingsRoutesSummaryDomains(String domains) {
    return 'домены: $domains';
  }

  @override
  String settingsRoutesSummaryIp(String ip) {
    return 'IP: $ip';
  }

  @override
  String settingsRoutesSummaryPorts(String ports) {
    return 'порты: $ports';
  }

  @override
  String settingsRoutesSummaryNet(String net) {
    return 'сеть: $net';
  }

  @override
  String settingsRoutesSummaryProto(String proto) {
    return 'протокол: $proto';
  }

  @override
  String settingsRoutesSummaryApps(String apps) {
    return 'приложения: $apps';
  }

  @override
  String get settingsRoutesNameLabel => 'Название (необязательно)';

  @override
  String get settingsRoutesActionProxy => 'Прокси';

  @override
  String get settingsRoutesActionDirect => 'Обход';

  @override
  String get settingsRoutesActionBlock => 'Блок';

  @override
  String get settingsRoutesDomainsLabel => 'Домены';

  @override
  String get settingsRoutesDomainsHint =>
      'example.com, full:exact.com, keyword:ads';

  @override
  String get settingsRoutesDomainsHelper =>
      'Просто домен = совпадение по суффиксу, full: = точное совпадение, keyword: = подстрока';

  @override
  String get settingsRoutesIpCidrsLabel => 'IP CIDRs';

  @override
  String get settingsRoutesIpCidrsHint => '203.0.113.0/24, 2001:db8::/32';

  @override
  String get settingsRoutesPortsLabel => 'Порты';

  @override
  String get settingsRoutesPortsHint => '80,443,8000-9000';

  @override
  String get settingsRoutesNetworkLabel => 'Сеть';

  @override
  String get settingsRoutesProtocolLabel => 'Протокол';

  @override
  String get settingsRoutesAny => 'Все';

  @override
  String get settingsRoutesTcp => 'TCP';

  @override
  String get settingsRoutesUdp => 'UDP';

  @override
  String get settingsRoutesHttp => 'HTTP';

  @override
  String get settingsRoutesTls => 'TLS';

  @override
  String get settingsRoutesQuic => 'QUIC';

  @override
  String get settingsRoutesDns => 'DNS';

  @override
  String get settingsRoutesPackagesLabel => 'Названия пакетов приложений';

  @override
  String get settingsRoutesPackagesHint => 'com.example.app, com.other.app';

  @override
  String get settingsRoutesPackagesHelper =>
      'Только Android - подставляет приложение, из которого идёт соединение';

  @override
  String get settingsRoutesProfileLabel => 'Профиль';

  @override
  String get settingsRoutesProfileActive => 'Активный профиль';

  @override
  String get settingsRoutesWarpLabel => 'Если WARP включён';

  @override
  String get settingsRoutesWarpDefault => 'По умолчанию';

  @override
  String get settingsRoutesWarpOff => 'Выключить';

  @override
  String get settingsRoutesWarpOn => 'Включить';

  @override
  String get settingsRoutesExported => 'Правила экспортированы';

  @override
  String settingsRoutesImported(int count) {
    return 'Импортировано: $count';
  }

  @override
  String settingsRoutesImportFailed(String error) {
    return 'Не удалось импортировать: $error';
  }

  @override
  String settingsRoutesExportFailed(String error) {
    return 'Не удалось экспортировать: $error';
  }

  @override
  String get settingsAppsModeProxyDesc =>
      'Выбранные приложения используют прокси.';

  @override
  String get settingsAppsModeBypassDesc =>
      'Выбранные приложения подключаются напрямую.';

  @override
  String get settingsAppsModeOffDesc => 'Все приложения используют прокси.';

  @override
  String get settingsAppsEmptyProxyClause =>
      'в режиме прокси туннель использовали бы все приложения, кроме самого ghost';

  @override
  String get settingsAppsEmptyBypassClause =>
      'в режиме обхода все приложения, кроме самого ghost, подключаются через туннель';

  @override
  String get settingsAppsEmptyOffClause =>
      'ничего не фильтруется, и все приложения, кроме самого ghost, используют туннель';

  @override
  String get settingsAppsDesktopNote =>
      'Раздельное туннелирование относится к Android VPN-сборке - десктопная сборка его игнорирует (настройки остаются редактируемыми).';

  @override
  String get settingsAppsSectionTitle => 'Раздельное туннелирование';

  @override
  String get settingsAppsSubtitle =>
      'Фильтрация Android VPN-туннеля по приложениям - применяется при следующем подключении';

  @override
  String get settingsAppsModeOffLabel => 'Выключено';

  @override
  String get settingsAppsModeProxyLabel => 'Прокси';

  @override
  String get settingsAppsModeBypassLabel => 'Обход';

  @override
  String get settingsAppsEmptyList => 'Приложения не выбраны.';

  @override
  String get settingsAppsAddButton => 'Добавить приложения';

  @override
  String get settingsAppsExportButton => 'Экспорт';

  @override
  String get settingsAppsImportButton => 'Импорт';

  @override
  String get settingsAppsRemoveTooltip => 'Удалить приложение';

  @override
  String settingsAppsCopiedSnackbar(int count) {
    return 'Скопировано ID пакетов: $count';
  }

  @override
  String get settingsAppsClipboardEmpty => 'В буфере обмена нет списка пакетов';

  @override
  String settingsAppsImportedSnackbar(int added, int ignored) {
    return 'Импортировано: $added (пропущено: $ignored)';
  }

  @override
  String get settingsAppsSearchLabel => 'Поиск по установленным приложениям';

  @override
  String settingsAppsLoadFailed(String error) {
    return 'Не удалось загрузить установленные приложения: $error';
  }

  @override
  String get settingsAppsManualButton => 'Ввести ID пакета вручную';

  @override
  String get settingsAppsNotInstalled => '(не установлено)';

  @override
  String get settingsAppsDoneButton => 'Готово';

  @override
  String get settingsAppsNoAppsFound =>
      'Установленные приложения не найдены - введите ID пакета вручную ниже';

  @override
  String settingsAppsNoMatch(String query) {
    return 'Нет приложений по запросу «$query»';
  }

  @override
  String get settingsAppsAddPackageTitle => 'Добавить ID пакета';

  @override
  String get settingsAppsPackageIdLabel => 'ID пакета';

  @override
  String get settingsAppsPackageIdHint => 'com.example.app';

  @override
  String get settingsAppsPackageIdError =>
      'Введите ID пакета вида com.example.app';

  @override
  String get settingsWarpTitle => 'WARP';

  @override
  String get settingsWarpDescription =>
      'Защищать ваш исходящий трафик через Cloudflare WARP.';

  @override
  String get settingsWarpEnable => 'Включить WARP';

  @override
  String get settingsWarpGenerateFirst =>
      'Сначала сгенерируйте конфигурацию WARP.';

  @override
  String get settingsWarpMode => 'Режим WARP';

  @override
  String get settingsWarpTransport => 'Транспорт MASQUE';

  @override
  String get settingsWarpUpstreamNote =>
      'WireGuard и HTTP/3 требуют вышестоящий прокси с поддержкой UDP; HTTP/2 работает и через прокси только с TCP.';

  @override
  String get settingsWarpEndpoint => 'IP-адрес';

  @override
  String get settingsWarpEndpointHelper =>
      'IPv4 или IPv6; пусто - конечная точка Cloudflare по умолчанию';

  @override
  String get settingsWarpEndpointError =>
      'Введите числовой адрес IPv4 или IPv6, либо оставьте поле пустым.';

  @override
  String get settingsWarpPort => 'Порт';

  @override
  String get settingsWarpPortHelper => '1-65535; пусто - автоматический порт';

  @override
  String get settingsWarpPortError => 'Порт должен быть от 1 до 65535';

  @override
  String get settingsWarpSni => 'SNI для MASQUE (необязательно)';

  @override
  String get settingsWarpGenerate => 'Сгенерировать';

  @override
  String get settingsWarpRegenerate => 'Сбросить';

  @override
  String get settingsWarpGenerated =>
      'Конфигурация WARP готова. Учётные данные Cloudflare будут сгенерированы и сохранены при следующем подключении через прокси.';

  @override
  String get settingsWarpApplyNote =>
      'Применится при следующем переподключении.';

  @override
  String get settingsDeviceIdentity => 'Идентификация устройства';

  @override
  String get settingsDeviceHwidSection => 'Идентификатор устройства';

  @override
  String get settingsDeviceHwid => 'HWID';

  @override
  String get settingsDeviceHwidSubtitle =>
      'Сгенерирован на этом устройстве. Передаётся, только если включено в подписке.';

  @override
  String get settingsDeviceHwidCopy => 'Скопировать HWID';

  @override
  String get settingsDeviceHwidCopied => 'HWID скопирован';

  @override
  String get settingsDeviceHwidReset => 'Сбросить';

  @override
  String get settingsDeviceHwidResetTitle => 'Сбросить HWID?';

  @override
  String get settingsDeviceHwidResetBody =>
      'Сервер подписки будет считать это устройство новым. Подписки, привязанные к старому HWID, могут перестать работать.';

  @override
  String get settingsDeviceHwidResetDone => 'HWID сброшен';

  @override
  String get settingsDeviceSection => 'Значения устройства';

  @override
  String get settingsDeviceModel => 'Модель устройства';

  @override
  String get settingsDeviceOs => 'ОС устройства';

  @override
  String get settingsDeviceOsVersion => 'Версия ОС';

  @override
  String get settingsDeviceOverrideHint =>
      'Оставьте пустым, чтобы передавать реальное значение.';

  @override
  String get settingsDeviceUserAgentSection => 'User-Agent';

  @override
  String get settingsDeviceUserAgent => 'User-Agent подписки';

  @override
  String get settingsDeviceUserAgentHelper =>
      'Пусто — используется Ghost/<версия приложения>.';

  @override
  String get settingsDeviceUserAgentTemplates => 'Шаблоны';

  @override
  String settingsDeviceUserAgentResolved(String value) {
    return 'Отправляется: $value';
  }

  @override
  String get profilesMenuPortal => 'Веб-портал';

  @override
  String get profilesMenuSupport => 'Поддержка';

  @override
  String get profilesOpenUrlFailed => 'Не удалось открыть ссылку';

  @override
  String profilesTrafficUsed(String used) {
    return 'Использовано $used';
  }

  @override
  String profilesTrafficOfTotal(String used, String total) {
    return '$used из $total';
  }

  @override
  String profilesDaysLeft(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'осталось $count дней',
      many: 'осталось $count дней',
      few: 'осталось $count дня',
      one: 'остался $count день',
    );
    return '$_temp0';
  }

  @override
  String get profilesExpiresToday => 'Истекает сегодня';

  @override
  String get profilesExpired => 'Истёк';

  @override
  String get profileSendHwid => 'Отправлять HWID при обновлении';

  @override
  String get profileSendHwidSubtitle =>
      'Добавляет заголовок HWID при обновлении подписки. Отключите, если провайдер его не требует.';

  @override
  String get settingsTelegramChannel => 'Telegram-канал';

  @override
  String get onboardingTelegramTitle => 'Будьте на связи';

  @override
  String get onboardingTelegramBody =>
      'Подписывайтесь на наш Telegram-канал: новости, советы и помощь.';

  @override
  String get onboardingTelegramJoin => 'Открыть Telegram';

  @override
  String get commonNotNow => 'Позже';

  @override
  String get dashboardSubscription => 'Подписка';

  @override
  String get linuxSudoTitle => 'Нужны права root';

  @override
  String get linuxSudoMessage =>
      'Режим TUN в Linux требует прав root для создания туннельного интерфейса. Введите пароль sudo, чтобы подключиться.';

  @override
  String get linuxSudoPasswordLabel => 'Пароль sudo';

  @override
  String get linuxSudoConfirm => 'Подключить';
}
