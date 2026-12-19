import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/desktop/debug_hooks.dart';
import 'package:tokmori/desktop/update_controller.dart';
import 'package:tokmori_core/tokmori_core.dart';

class _Named implements UsageCollector {
  _Named(this.id);
  @override
  final ProviderId id;
  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) =>
      throw UnimplementedError();
}

void main() {
  final all = [for (final id in ProviderId.values) _Named(id)];

  test('fake DeepSeek: only when asked for, only in debug builds', () {
    const on = {'TOKMORI_DEBUG_FAKE_DEEPSEEK': '1'};
    expect(debugFakeDeepSeek(all, const {}, debug: true), isNull);
    expect(debugFakeDeepSeek(all, on, debug: false), isNull);
    final list = debugFakeDeepSeek(all, on, debug: true)!;
    expect(list.map((c) => c.id), ProviderId.values);
    for (final c in list) {
      expect(
        c is DebugDeepSeekCollector,
        c.id == ProviderId.deepseek,
        reason: '${c.id}',
      );
    }
  });

  test('fake OpenCode: only when asked for, only in debug builds', () async {
    const on = {'TOKMORI_DEBUG_FAKE_OPENCODE': '1'};
    expect(debugFakeOpenCode(all, const {}, debug: true), isNull);
    expect(debugFakeOpenCode(all, on, debug: false), isNull);
    final list = debugFakeOpenCode(all, on, debug: true)!;
    expect(list.map((c) => c.id), ProviderId.values);
    for (final c in list) {
      expect(
        c is DebugOpenCodeCollector,
        c.id == ProviderId.opencodeGo,
        reason: '${c.id}',
      );
    }
    final s = await DebugOpenCodeCollector().collect();
    expect(s.windows.map((w) => w.id), ['5h', '7d', '30d']);
  });

  test('fake DeepSeek collector gives fixed balances', () async {
    final s = await DebugDeepSeekCollector().collect();
    expect(s.status, SnapshotStatus.ok);
    expect(s.balances.single.total, '110.00');
  });

  test('update ready: only a plain version, only in debug builds', () {
    const env = {'TOKMORI_DEBUG_UPDATE_READY': '0.3.9'};
    expect(debugUpdateReady(env, debug: true), '0.3.9');
    expect(debugUpdateReady(env, debug: false), isNull);
    expect(debugUpdateReady(const {}, debug: true), isNull);
    expect(
      debugUpdateReady(const {'TOKMORI_DEBUG_UPDATE_READY': 'x'}, debug: true),
      isNull,
    );
  });

  test('a debug ready update is offered and installs nothing', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(
      overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
    );
    addTearDown(c.dispose);
    final n = c.read(updateProvider.notifier)..debugShowReady('0.3.9', '0.3.0');
    expect(n.offeredVersion, '0.3.9');
    await n.installNow();
    expect(c.read(updateProvider).phase, UpdatePhase.ready);
  });

  test('sample data: only with an absolute folder, only in debug builds; '
      'every service fake, no plan names', () async {
    const on = {'TOKMORI_DEBUG_SAMPLE': r'C:\sample'};
    expect(debugSampleDir(const {}, debug: true), isNull);
    expect(debugSampleDir(on, debug: false), isNull);
    expect(
      debugSampleDir(const {'TOKMORI_DEBUG_SAMPLE': 'rel'}, debug: true),
      isNull,
    );
    expect(debugSampleDir(on, debug: true), r'C:\sample');
    final list = debugSampleCollectors();
    expect(list.map((c) => c.id), ProviderId.values);
    for (final c in list) {
      final s = await c.collect();
      expect(s.status, SnapshotStatus.ok, reason: '${c.id}');
      expect(s.plan, isNull, reason: '${c.id}');
    }
  });

  test('sample data: nothing goes out; the OpenCode check answers by the '
      "key's ending", () async {
    final client = debugSampleHttpClient();
    Future<int> check(String key) async => (await client.get(
      Uri.parse(openCodeGoUsageUrl),
      headers: {'Authorization': 'Bearer $key'},
    )).statusCode;
    expect(await check('FAKE-oc-403'), 403);
    expect(await check('FAKE-oc-401'), 401);
    expect(await check('FAKE-oc'), 401, reason: 'never a working key');
    await expectLater(
      client.get(Uri.parse('https://api.github.com/repos/x/y/releases')),
      throwsA(isA<http.ClientException>()),
    );
    // The key dialog's two "그래도 저장" states.
    final collector = OpenCodeGoCollector(
      client: client,
      keys: _NoKeys(),
      consent: ConsentGate()..set(true),
      userAgent: 'test',
    );
    expect(await collector.check('FAKE-oc-401'), OpenCodeGoCheck.rejected);
    expect(await collector.check('FAKE-oc-403'), OpenCodeGoCheck.notSubscribed);
  });
}

class _NoKeys implements OpenCodeGoKeySource {
  @override
  Future<OpenCodeGoKey> lookupKey({bool Function()? proceed}) =>
      throw StateError('no key is read in this test');
}
