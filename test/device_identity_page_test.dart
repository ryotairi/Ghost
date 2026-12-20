// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

// Widget tests for the device identity page (lib/pages/
// settings_device_identity_page.dart).
//
// Coverage: the generated HWID renders as a 32-hex subtitle, the copy
// action hands the HWID to the (mocked) clipboard and confirms with a
// snackbar, the reset flow draws a new HWID and persists it through the
// real store, the model override field persists typed values (and clears
// back to null on empty text), the OS-version hint shows the real resolved
// value, and the User-Agent template chips persist their literals - the
// Ghost template's resolved line shows the app version substituted in.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_proxy/backend/device_identity.dart';
import 'package:ghost_proxy/l10n/app_localizations.dart';
import 'package:ghost_proxy/pages/settings_device_identity_page.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences preferences;
  late DeviceIdentityStore store;
  late DeviceIdentityController controller;

  /// Seeds the store with a known HWID, builds the controller with the
  /// injected resolvers (Pixel 9 / Android / 15, app version 1.0.2) and
  /// pumps the page inside the provider stack + en localizations. The tall
  /// viewport keeps all three sections built and on screen.
  Future<void> pumpPage(WidgetTester tester) async {
    final double physicalHeight = tester.view.physicalSize.height;
    final double physicalWidth = tester.view.physicalSize.width;
    final double ratio = tester.view.devicePixelRatio;
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.physicalSize = Size(physicalWidth, physicalHeight);
      tester.view.devicePixelRatio = ratio;
    });

    SharedPreferences.setMockInitialValues(<String, Object>{
      DeviceIdentityStore.storageKey:
          '{"hwid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa11"}',
    });
    preferences = await SharedPreferences.getInstance();
    store = DeviceIdentityStore(preferences: preferences);
    controller = DeviceIdentityController(
      store: store,
      deviceInfoResolver: () async =>
          const RealDeviceInfo(model: 'Pixel 9', os: 'Android', osVersion: '15'),
      appVersionResolver: () async => '1.0.2',
    );
    await controller.load();
    await tester.pumpWidget(
      MultiProvider(
        providers: <SingleChildWidget>[
          ChangeNotifierProvider<DeviceIdentityController>.value(
            value: controller,
          ),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SettingsDeviceIdentityPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  setUp(() {
    // The clipboard channel is unbound in widget tests; intercept the
    // platform channel instead so the copy action is observable.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (
      MethodCall call,
    ) async {
      return null;
    });
  });

  testWidgets('the HWID tile renders the generated 32-hex id', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);

    expect(find.text('Hardware ID'), findsOneWidget);
    expect(find.text('HWID'), findsOneWidget);
    final String hwid = controller.identity.hwid;
    expect(hwid, 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa11');
    // The subtitle shows the persisted HWID itself.
    expect(find.text(hwid), findsOneWidget);
  });

  testWidgets('copy hands the HWID to the clipboard and confirms', (
    WidgetTester tester,
  ) async {
    final List<MethodCall> clipboardCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (
      MethodCall call,
    ) async {
      if (call.method == 'Clipboard.setData') {
        clipboardCalls.add(call);
      }
      return null;
    });

    await pumpPage(tester);

    await tester.tap(find.byIcon(Icons.copy));
    await tester.pumpAndSettle();

    expect(clipboardCalls, hasLength(1));
    expect(
      (clipboardCalls.first.arguments! as Map<String, Object?>)['text'],
      controller.identity.hwid,
    );
    expect(find.text('HWID copied'), findsOneWidget);
  });

  testWidgets('reset draws a new HWID and persists it', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);

    final String originalHwid = controller.identity.hwid;
    await tester.tap(find.text('Reset'));
    await tester.pumpAndSettle();

    // The confirm dialog appears with its warning.
    expect(find.text('Reset HWID?'), findsOneWidget);
    expect(find.textContaining('as a new one'), findsOneWidget);

    // Confirm inside the dialog (the page's own Reset button is still
    // mounted behind it, so scope the finder).
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('Reset')),
    );
    await tester.pumpAndSettle();

    // A brand-new random id replaced the old one and was persisted.
    final String newHwid = controller.identity.hwid;
    expect(newHwid, isNot(originalHwid));
    expect(newHwid, matches(RegExp(r'^[0-9a-f]{32}$')));
    // The overrides survive a reset.
    expect(controller.identity.isEmpty, isTrue);
    expect(store.load().hwid, newHwid);
    expect(find.text(newHwid), findsOneWidget);
    expect(find.text('HWID reset'), findsOneWidget);
  });

  testWidgets('the model override persists typed text and clears on empty', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);

    final Finder modelField = find.widgetWithText(TextField, 'Device model');
    await tester.enterText(modelField, '  Fake Model X  ');
    await tester.pumpAndSettle();

    // The trimmed override is persisted through the controller (and the
    // store behind it).
    expect(controller.identity.modelOverride, 'Fake Model X');
    expect(store.load().modelOverride, 'Fake Model X');

    // Clearing the field stores null again (the real value wins again).
    await tester.enterText(modelField, '   ');
    await tester.pumpAndSettle();
    expect(controller.identity.modelOverride, isNull);
    expect(store.load().modelOverride, isNull);
  });

  testWidgets('the real device values show up as the field hints', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);

    expect(
      tester
          .widget<TextField>(
            find.widgetWithText(TextField, 'Device model'),
          )
          .decoration!
          .hintText,
      'Pixel 9',
    );
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, 'Device OS'))
          .decoration!
          .hintText,
      'Android',
    );
    // The OS version hint shows the real resolved value '15'.
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, 'OS version'))
          .decoration!
          .hintText,
      '15',
    );
  });

  testWidgets('the Happ template chip persists its literal UA', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);

    expect(find.text('Templates'), findsOneWidget);

    await tester.tap(find.text('Happ/4.13.0'));
    await tester.pumpAndSettle();

    expect(controller.identity.userAgentOverride, 'Happ/4.13.0');
    expect(
      tester
          .widget<TextField>(
            find.widgetWithText(TextField, 'Subscription User-Agent'),
          )
          .controller!
          .text,
      'Happ/4.13.0',
    );
    // The resolved line under the field shows the override verbatim.
    expect(find.text('Sends: Happ/4.13.0'), findsOneWidget);
  });

  testWidgets(
    'the Ghost template chip persists the placeholder and resolves it',
    (WidgetTester tester) async {
      await pumpPage(tester);

      await tester.tap(find.text('Ghost/<version>'));
      await tester.pumpAndSettle();

      // The literal placeholder string is stored as the override; the
      // resolved line substitutes the app version.
      expect(controller.identity.userAgentOverride, 'Ghost/<version>');
      expect(controller.effectiveUserAgent, 'Ghost/1.0.2');
      expect(find.text('Sends: Ghost/1.0.2'), findsOneWidget);
    },
  );

  testWidgets('manual typing overrides the UA and an empty field clears it', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester);

    final Finder uaField = find.widgetWithText(
      TextField,
      'Subscription User-Agent',
    );
    await tester.enterText(uaField, 'v2rayNG/1.9.16');
    await tester.pumpAndSettle();
    expect(controller.identity.userAgentOverride, 'v2rayNG/1.9.16');
    expect(controller.effectiveUserAgent, 'v2rayNG/1.9.16');

    await tester.enterText(uaField, '');
    await tester.pumpAndSettle();
    expect(controller.identity.userAgentOverride, isNull);
    expect(controller.effectiveUserAgent, 'Ghost/1.0.2');
  });
}
