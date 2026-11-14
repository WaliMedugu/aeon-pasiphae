import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pasiphae/account.dart';
import 'package:pasiphae/core_api.dart';
import 'package:pasiphae/main.dart';
import 'package:pasiphae/ui/icons.dart';

void main() {
  const channel = MethodChannel('pasiphae/core');
  final calls = <MethodCall>[];

  Future<void> pumpWith(WidgetTester tester, Map<String, Object?> status) async {
    calls.clear();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'status' => status,
        'apps' => [
            {'label': 'WhatsApp', 'pkg': 'com.whatsapp', 'level': null, 'locked': false},
            {'label': 'Bitwarden', 'pkg': 'com.x8bit.bitwarden', 'level': 'blocked', 'locked': true},
          ],
        'audit' => ['{"t":1763100000000,"src":"relay","op":"tap","app":"com.whatsapp","ok":true,"arg":"\\"Send\\""}'],
        'memory' => {'me': ['I sign off with W']},
        'approvals' => <Object>[],
        _ => null,
      };
    });
    await tester.pumpWidget(const PasiphaeApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  const base = {
    'serviceOn': true,
    'paused': false,
    'relayUrl': 'https://pasiphae-relay.example.workers.dev',
    'relayState': 'ONLINE',
    'devLink': true,
    'devLinkEnabled': true,
    'notificationAccess': true,
    'batteryExempt': true,
    'notificationsAllowed': true,
    'notificationPermission': true,
    'defaultTrust': 'ask',
    'pendingApprovals': 0,
    'device': 'Test Phone',
    'android': '15',
  };

  testWidgets('ready state: no setup items, pause available', (tester) async {
    await pumpWith(tester, base);
    expect(find.text('Ready'), findsOneWidget);
    expect(find.text('SETUP'), findsNothing);
    expect(find.text('Pause Pasiphae'), findsOneWidget);
  });

  testWidgets('acting state shows Claude is acting', (tester) async {
    await pumpWith(tester, {...base, 'acting': true});
    expect(find.text('Claude is acting'), findsOneWidget);
  });

  testWidgets('paused state offers resume', (tester) async {
    await pumpWith(tester, {...base, 'paused': true});
    expect(find.text('Paused'), findsOneWidget);
    expect(find.text('Resume Pasiphae'), findsOneWidget);
  });

  testWidgets('now feed shows what Claude did', (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpWith(tester, base);
    expect(find.text('Now'), findsOneWidget);
    expect(find.text('Tapped “Send” in Whatsapp'), findsOneWidget);
  });

  testWidgets('pause calls the core', (tester) async {
    await pumpWith(tester, base);
    await tester.tap(find.text('Pause Pasiphae'));
    await tester.pump();
    expect(calls.any((c) => c.method == 'setPaused' && (c.arguments as Map)['paused'] == true), isTrue);
  });

  testWidgets('fresh install lists every setup step', (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpWith(tester, {
      ...base,
      'serviceOn': false,
      'relayUrl': null,
      'relayState': 'UNPAIRED',
      'notificationAccess': false,
      'batteryExempt': false,
    });
    expect(find.text('Asleep'), findsOneWidget);
    expect(find.text('1 of 5'), findsOneWidget);
    expect(find.text('Wake Pasiphae'), findsOneWidget);
    expect(find.text('Pair with your relay'), findsOneWidget);
  });

  testWidgets('apps tab shows trust levels and locks password managers', (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpWith(tester, base);
    await tester.tap(find.bySemanticsLabel('Apps'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('WhatsApp'), findsOneWidget);
    expect(find.text('Ask me (default)'), findsOneWidget);
    expect(find.byIcon(Ic.lock), findsOneWidget);
  });

  test('audit lines parse', () {
    final e = AuditEntry.tryParse('{"t":1763100000000,"op":"type","app":"com.whatsapp","ok":false,"error":"NEEDS_APPROVAL","text":"hi"}');
    expect(e?.op, 'type');
    expect(e?.error, 'NEEDS_APPROVAL');
    expect(e?.detail, 'hi');
    expect(AuditEntry.tryParse('not json'), isNull);
  });

  test('assistant history drops notes and keeps turns alternating', () {
    final h = Account.cleanHistory(const [
      ChatTurn('assistant', 'left over'),
      ChatTurn('user', 'a'),
      ChatTurn('error', 'Stopped.'),
      ChatTurn('user', 'b'),
      ChatTurn('assistant', 'ok'),
      ChatTurn('user', 'c'),
    ]);
    expect(h.map((m) => m['role']).toList(), ['user', 'assistant', 'user']);
    expect(h.first['text'], 'a${String.fromCharCode(10) * 2}b');
  });

  test('assistant stream events parse', () {
    expect(Account.parseEvent('step', '{"text":"Opening WhatsApp"}'), isA<AssistantStep>());
    final done = Account.parseEvent('done', '{"used":3,"limit":40}') as AssistantDone;
    expect((done.used, done.limit), (3, 40));
    expect(Account.parseEvent('reply', 'not json'), isNull);
    expect(Account.parseEvent(null, '{}'), isNull);
  });

  testWidgets('ask tab on a private relay points to your Claude', (tester) async {
    await pumpWith(tester, base);
    await tester.tap(find.bySemanticsLabel('Ask Pasiphae'));
    await tester.pumpAndSettle();
    expect(find.text('Use your Claude app'), findsOneWidget);
  });
}
