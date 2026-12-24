// PC side of the phone sync: Settings "모바일 연결" and the uploads. Every
// test gives a fake runner; the real gh never runs.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/debug_hooks.dart';
import 'package:tokmori/desktop/mobile_link_section.dart';
import 'package:tokmori/desktop/settings_page.dart';
import 'package:tokmori/main.dart';
import 'package:tokmori/mobile_link_state.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

const gistId = '0123456789abcdef0123456789abcdef';
const marker = 'a0b1c2d3a0b1c2d3a0b1c2d3a0b1c2d3';

/// The app's pretend `gh`, recording each call; [fail] makes it fail.
class FakeGh extends DebugGh {
  final methods = <String>[];
  final bodies = <String?>[];

  /// Instead of the pretend GitHub's answer.
  FutureOr<ProcessOutput?> Function(String method) answer = (_) => null;

  /// Runs before the answer is given, after GitHub did its part.
  Future<void> Function(String method) delay = (_) async {};

  /// GitHub does its part, but gh runs out of time.
  bool loseAnswers = false;

  @override
  Future<ProcessOutput> run(
    String executable,
    List<String> args, {
    Duration timeout = Duration.zero,
    Map<String, String>? environment,
    String? stdin,
    String? workingDirectory,
    bool Function(String line)? stopWhen,
    bool Function(String name)? keepVariable,
  }) async {
    if (executable != 'gh') throw StateError('not gh');
    final method = args[args.indexOf('--method') + 1];
    methods.add(method);
    bodies.add(stdin);
    final given = await answer(method);
    if (given != null) return given;
    final o = await super.run(executable, args, stdin: stdin);
    await delay(method);
    return loseAnswers
        ? const ProcessOutput(
            exitCode: -1,
            stdout: '',
            stderr: '',
            timedOut: true,
          )
        : o;
  }

  void fail(String stderr, {int code = 1, String? on}) => answer = (m) =>
      on == null || on == m
      ? ProcessOutput(exitCode: code, stdout: '', stderr: stderr)
      : null;

  void work() => answer = (_) => null;

  /// The payload GitHub holds.
  SyncPayload get payload {
    final file = (gist!['files'] as List).single as Map;
    return (decodeSyncPayload(
      file['content'] as String,
      now: fixedNow,
    ) as SyncPayloadRead).payload;
  }

  /// A Gist made by an earlier run, and its link on disk.
  Future<void> linked(
    SharedPreferences prefs, {
    LinkPhase phase = LinkPhase.linked,
    bool withId = true,
    UploadRecord uploads = const UploadRecord(),
  }) async {
    gist = {
      'id': gistId,
      'public': false,
      'description': gistDescription,
      'files': [
        {
          'filename': syncFileName,
          'truncated': false,
          'content': SyncPayload.of(
            const [],
            uploadedAt: fixedNow,
          ).encode(marker: marker),
        },
      ],
    };
    await prefs.setString(
      MobileLinkRecord.prefsKey,
      jsonEncode(
        MobileLinkRecord(
          phase: phase,
          marker: marker,
          gistId: withId ? gistId : null,
          uploads: uploads,
        ).toJson(),
      ),
    );
  }
}

/// A disk that refuses every write while it is [full], and takes the time
/// [slow] says.
class _FullDisk extends Fake implements SharedPreferences {
  _FullDisk(this.disk);
  final SharedPreferences disk;
  bool full = true;
  Future<void> slow = Future.value();

  Future<bool> _write(Future<bool> Function() write) async {
    await slow;
    return full ? false : write();
  }

  @override
  bool containsKey(String key) => disk.containsKey(key);
  @override
  Object? get(String key) => disk.get(key);
  @override
  String? getString(String key) => disk.getString(key);
  @override
  Future<bool> setString(String key, String value) =>
      _write(() => disk.setString(key, value));
  @override
  Future<bool> remove(String key) => _write(() => disk.remove(key));
}

void main() {
  late FakeGh gh;
  late SharedPreferences prefs;
  setUp(() async {
    gh = FakeGh();
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  /// Time for the policy is the test's fake time.
  List<Object> overrides(
    WidgetTester t, {
    Map<ProviderId, ProviderSnapshot>? snaps,
    http.Client? client,
    Stream<Map<ProviderId, ProviderSnapshot>>? feed,
  }) {
    final start = t.binding.clock.now();
    return [
      gistClientProvider.overrideWithValue(GistClient(run: gh.run)),
      uploadPolicyProvider.overrideWithValue(
        (last, now) => UploadPolicy(
          monotonic: () => t.binding.clock.now().difference(start),
          last: last,
          now: now,
        ),
      ),
      sharedPrefsProvider.overrideWithValue(prefs),
      clockProvider.overrideWithValue(() => fixedNow),
      httpClientProvider.overrideWithValue(
        client ?? MockClient((_) async => http.Response('', 404)),
      ),
      snapshotsProvider.overrideWith(
        (ref) =>
            feed ?? Stream.value(snaps ?? {ProviderId.claude: claudeSnap()}),
      ),
    ];
  }

  MobileLinkRecord? onDisk() => MobileLinkRecord.read(prefs, fixedNow);

  group('state', () {
    Future<ProviderContainer> container(
      WidgetTester t, {
      Map<ProviderId, ProviderSnapshot>? snaps,
      http.Client? client,
    }) async {
      final c = ProviderContainer(
        overrides: overrides(t, snaps: snaps, client: client).cast(),
      );
      addTearDown(c.dispose);
      c.listen(snapshotsProvider, (_, _) {});
      await t.pump();
      return c;
    }

    MobileLink link(ProviderContainer c) => c.read(mobileLinkProvider.notifier);
    MobileLinkState state(ProviderContainer c) => c.read(mobileLinkProvider);

    http.Client readable() => MockClient(
      (_) async =>
          http.Response('{"files":{"tokenmori.json":{"content":"{}"}}}', 200),
    );

    testWidgets('not linked: nothing is ever asked of gh', (t) async {
      final c = await container(t);
      link(c)
        ..resume()
        ..onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(const Duration(hours: 1));
      expect(gh.methods, isEmpty);
    });

    testWidgets('without a client given (every other test) nothing runs', (
      t,
    ) async {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final r = await c.read(gistClientProvider).find(marker);
      expect((r as GistFailed).reason, GistFailure.ghMissing);
    });

    testWidgets('linking creates the Gist and keeps its id and mark', (
      t,
    ) async {
      final c = await container(
        t,
        snaps: {
          ProviderId.claude: claudeSnap(),
          ProviderId.codex: codexSnap().copyWith(
            status: SnapshotStatus.stale,
            cached: true,
          ),
        },
      );
      MobileLinkRecord? before;
      gh.answer = (_) {
        before = onDisk();
        return null;
      };
      await link(c).link();
      expect(before!.phase, LinkPhase.creating, reason: 'on disk first');
      expect(gh.methods, ['POST']);
      expect(state(c).phase, LinkPhase.linked);
      expect(state(c).gistId, DebugGh.id);
      expect(state(c).uploadedAt, fixedNow);
      expect(onDisk()!.gistId, DebugGh.id);
      expect(onDisk()!.marker, before!.marker);
      expect(gh.payload.uploadedAt, fixedNow);
      expect(gh.payload.providers[ProviderId.claude]!.windows, isNotEmpty);
      expect(gh.payload.providers[ProviderId.codex]!.windows, isEmpty);
      // The first content is up: only the heartbeat follows.
      await t.pump(const Duration(minutes: 14));
      expect(gh.methods, ['POST']);
      await t.pump(const Duration(minutes: 1));
      expect(gh.methods, ['POST', 'GET', 'PATCH']);
    });

    testWidgets('a failure that made nothing keeps nothing and says why', (
      t,
    ) async {
      gh.fail('gh: Not Found (HTTP 404)');
      final c = await container(t);
      await link(c).link();
      expect(state(c).phase, isNull);
      expect(state(c).busy, isFalse);
      expect(state(c).failure, GistFailure.missingScope);
      expect(onDisk(), isNull);
    });

    testWidgets('a lost answer: the Gist is found again, not made twice', (
      t,
    ) async {
      final c = await container(t);
      gh.loseAnswers = true;
      await link(c).link();
      expect(state(c).phase, LinkPhase.creating);
      expect(state(c).failure, GistFailure.network);
      expect(state(c).gistId, isNull);
      // The next start takes it up.
      gh.loseAnswers = false;
      final next = await container(t);
      link(next).resume();
      await t.pump();
      expect(state(next).phase, LinkPhase.linked);
      expect(onDisk()!.gistId, DebugGh.id);
      expect(gh.methods.where((m) => m == 'POST'), hasLength(1));
    });

    testWidgets('a creation that nothing is found of is never made again '
        'unasked', (t) async {
      final c = await container(t);
      gh.fail('error connecting to api.github.com');
      await link(c).link();
      expect(state(c).phase, LinkPhase.creating);
      gh.work();
      await link(c).retry();
      expect(gh.methods, ['POST', 'GET']);
      expect(state(c).phase, LinkPhase.creating);
      expect(state(c).failure, GistFailure.unconfirmed);
      final pending = onDisk()!;
      expect(pending.phase, LinkPhase.creating);
      // The next start neither.
      c.dispose();
      final next = await container(t);
      link(next).resume();
      await t.pump(const Duration(hours: 5));
      expect(gh.methods, ['POST', 'GET', 'GET']);
      expect(onDisk()!.marker, pending.marker);
      // Only when the user says so, as another link.
      await link(next).startOver();
      expect(gh.methods, ['POST', 'GET', 'GET', 'POST']);
      expect(state(next).phase, LinkPhase.linked);
      expect(onDisk()!.marker, isNot(pending.marker));
    });

    testWidgets('starting over keeps the earlier try when the new one cannot '
        'be saved', (t) async {
      await gh.linked(prefs, phase: LinkPhase.creating, withId: false);
      prefs = _FullDisk(prefs);
      final c = await container(t);
      await link(c).startOver();
      expect(gh.methods, isEmpty);
      expect(state(c).phase, LinkPhase.creating);
      expect(state(c).unsaved, isTrue);
      expect(onDisk()!.marker, marker);
    });

    testWidgets('cancelling a creation: deleted when it is found, else not '
        'said to be gone', (t) async {
      final c = await container(t);
      gh.loseAnswers = true;
      await link(c).link();
      gh.loseAnswers = false;
      expect(await link(c).unlink(), isTrue);
      expect(gh.gist, isNull);
      expect(onDisk(), isNull);

      gh.methods.clear();
      gh.fail('error connecting to api.github.com');
      await link(c).link();
      gh.work();
      expect(await link(c).unlink(), isFalse);
      expect(state(c).phase, LinkPhase.unlinking);
      expect(state(c).failure, GistFailure.unconfirmed);
      expect(onDisk()!.phase, LinkPhase.unlinking);
      await t.pump(const Duration(hours: 5));
      expect(gh.methods, ['POST', 'GET'], reason: 'asked again by the user');
      await link(c).dropHere();
      expect(onDisk(), isNull);
    });

    testWidgets('a creation found again goes on from what it holds', (t) async {
      gh.loseAnswers = true;
      final c = await container(t);
      await link(c).link();
      expect(gh.payload.providers.keys, [ProviderId.claude]);
      c.dispose();
      gh.loseAnswers = false;
      // Turned off before it is found.
      await writeSettings(prefs, const Settings(enabled: {}));
      final next = await container(t, snaps: const {});
      link(next).resume();
      await t.pump();
      expect(state(next).phase, LinkPhase.linked);
      expect(state(next).uploadedAt, fixedNow);
      expect(onDisk()!.uploads.payload!.providers.keys, [ProviderId.claude]);
      expect(onDisk()!.uploads.triedAt, fixedNow);
      await t.pump(UploadPolicy.minGap);
      expect(gh.methods.last, 'PATCH');
      expect(gh.payload.providers, isEmpty);
    });

    testWidgets('a Gist found again whose values cannot be read is not taken '
        'over', (t) async {
      await gh.linked(prefs, phase: LinkPhase.creating, withId: false);
      gh.gist!['files'][0]['content'] = jsonEncode({'marker': marker});
      final c = await container(t);
      link(c).resume();
      await t.pump();
      expect(state(c).failure, GistFailure.unconfirmed);
      expect(onDisk()!.phase, LinkPhase.creating);
    });

    testWidgets('an upload is on disk as tried before it begins', (t) async {
      await gh.linked(prefs);
      final c = await container(t);
      DateTime? tried;
      gh.answer = (_) {
        tried ??= onDisk()!.uploads.triedAt;
        return null;
      };
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(UploadPolicy.settle);
      expect(tried, fixedNow);
    });

    testWidgets('a disk that refuses: no Gist is made, and it is said', (
      t,
    ) async {
      prefs = _FullDisk(prefs);
      final c = await container(t);
      await link(c).link();
      expect(gh.methods, isEmpty);
      expect(state(c).phase, isNull);
      expect(state(c).unsaved, isTrue);
    });

    testWidgets('linked: a change goes up, the Gist checked before each', (
      t,
    ) async {
      await gh.linked(prefs);
      final c = await container(t);
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(UploadPolicy.settle);
      expect(gh.methods, ['GET', 'PATCH']);
      await link(c).link();
      expect(gh.methods, hasLength(2), reason: 'linked already');
      link(c).onSnapshots({ProviderId.claude: claudeSnap(fiveHour: 50)});
      await t.pump(const Duration(seconds: 49));
      expect(gh.methods, hasLength(2));
      await t.pump(const Duration(seconds: 11));
      expect(gh.methods, ['GET', 'PATCH', 'GET', 'PATCH']);
      final w = gh.payload.providers[ProviderId.claude]!.windows;
      expect(w.first.usedPercent, 50);
      expect(
        onDisk()!
            .uploads
            .payload!
            .providers[ProviderId.claude]!
            .windows
            .first
            .usedPercent,
        50,
      );
    });

    for (final (what, change) in <(String, void Function(Map))>[
      ('made public', (g) => g['public'] = true),
      ('described otherwise', (g) => g['description'] = 'my notes'),
      (
        'given a second file',
        (g) => (g['files'] as List).add(<String, dynamic>{}),
      ),
      ('given another content', (g) => g['files'][0]['content'] = '{}'),
    ]) {
      testWidgets('$what between two uploads: not written again', (t) async {
        await gh.linked(prefs);
        final c = await container(t);
        link(c).onSnapshots({ProviderId.claude: claudeSnap()});
        await t.pump(UploadPolicy.settle);
        expect(state(c).failure, isNull);
        change(gh.gist!);
        final before = jsonEncode(gh.gist);
        link(c).onSnapshots({ProviderId.claude: claudeSnap(fiveHour: 50)});
        await t.pump(const Duration(minutes: 1));
        expect(gh.methods, ['GET', 'PATCH', 'GET']);
        expect(state(c).failure, GistFailure.notOurs);
        expect(jsonEncode(gh.gist), before);
      });
    }

    testWidgets('a Gist that is not ours is neither written nor deleted', (
      t,
    ) async {
      await gh.linked(prefs);
      gh.gist!['description'] = 'my notes';
      final before = jsonEncode(gh.gist);
      final c = await container(t);
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(UploadPolicy.settle);
      expect(state(c).failure, GistFailure.notOurs);
      await t.pump(const Duration(hours: 5));
      expect(gh.methods, ['GET'], reason: 'the uploads have stopped');
      expect(await link(c).unlink(), isFalse);
      expect(state(c).failure, GistFailure.notOurs);
      await t.pump(const Duration(hours: 5));
      expect(gh.methods, ['GET', 'GET']);
      expect(jsonEncode(gh.gist), before);
      await link(c).dropHere();
      expect(state(c).phase, isNull);
      expect(onDisk(), isNull);
      expect(gh.methods, ['GET', 'GET']);
    });

    testWidgets('a failure is shown, backed off and cleared by a success', (
      t,
    ) async {
      await gh.linked(prefs);
      final c = await container(t);
      gh.fail('error connecting to api.github.com');
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(UploadPolicy.settle);
      expect(state(c).failure, GistFailure.network);
      expect(onDisk()!.uploads.failures, 1);
      await t.pump(const Duration(seconds: 119));
      expect(gh.methods, hasLength(1));
      gh.work();
      await t.pump(const Duration(seconds: 1));
      expect(gh.methods, ['GET', 'GET', 'PATCH']);
      expect(state(c).failure, isNull);
      expect(state(c).uploadedAt, fixedNow);
    });

    testWidgets('a restart goes on where the last run was', (t) async {
      await gh.linked(
        prefs,
        uploads: UploadRecord(
          payload: SyncPayload.of([
            claudeSnap(),
            codexSnap(),
          ], uploadedAt: fixedNow.subtract(const Duration(minutes: 5))),
          triedAt: fixedNow.subtract(const Duration(minutes: 5)),
        ),
      );
      final c = await container(t);
      expect(
        state(c).uploadedAt,
        fixedNow.subtract(const Duration(minutes: 5)),
      );
      link(c)
        ..resume()
        ..onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(const Duration(minutes: 9));
      expect(gh.methods, isEmpty, reason: 'nothing new');
      // Turned off: goes, although only a saved value is there.
      await c
          .read(settingsProvider.notifier)
          .update(
            (s) =>
                s.copyWith(enabled: {...s.enabled}..remove(ProviderId.codex)),
          );
      await t.pump(UploadPolicy.settle);
      expect(gh.payload.providers.keys, [ProviderId.claude]);
    });

    testWidgets('unlinking waits for the upload under way, then deletes', (
      t,
    ) async {
      await gh.linked(prefs);
      final c = await container(t);
      final slow = Completer<void>();
      gh.delay = (m) => m == 'PATCH' ? slow.future : Future.value();
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(UploadPolicy.settle);
      final done = link(c).unlink();
      await t.pump();
      expect(gh.methods, ['GET', 'PATCH']);
      expect(state(c).busy, isTrue);
      expect(onDisk()!.phase, LinkPhase.unlinking);
      slow.complete();
      expect(await done, isTrue);
      expect(gh.methods, ['GET', 'PATCH', 'GET', 'DELETE']);
      expect(state(c).phase, isNull);
      expect(onDisk(), isNull);
      link(c).onSnapshots({ProviderId.claude: claudeSnap(fiveHour: 9)});
      await t.pump(const Duration(hours: 1));
      expect(gh.methods, hasLength(4));
    });

    testWidgets('unlinking while the Gist is looked at: nothing goes up', (
      t,
    ) async {
      await gh.linked(prefs);
      final before = jsonEncode(gh.gist);
      final c = await container(t);
      final slow = Completer<void>();
      gh.delay = (_) => slow.future;
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(UploadPolicy.settle);
      expect(gh.methods, ['GET']);
      final done = link(c).unlink();
      await t.pump();
      // The deletion fails, so what is up there stays readable.
      gh.fail('error connecting to api.github.com');
      slow.complete();
      expect(await done, isFalse);
      expect(gh.methods, ['GET', 'GET']);
      expect(jsonEncode(gh.gist), before);
      expect(state(c).phase, LinkPhase.unlinking);
      expect(state(c).busy, isFalse);
    });

    testWidgets('quitting while the Gist is looked at: nothing goes up', (
      t,
    ) async {
      await gh.linked(prefs);
      final c = await container(t);
      final slow = Completer<void>();
      gh.delay = (_) => slow.future;
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(UploadPolicy.settle);
      unawaited(link(c).stop());
      slow.complete();
      await t.pump();
      expect(gh.methods, ['GET']);
    });

    testWidgets('a Gist that cannot be deleted: no upload any more, deleting '
        'is tried again, also after a restart', (t) async {
      await gh.linked(prefs);
      final c = await container(t);
      gh.fail('error connecting to api.github.com');
      expect(await link(c).unlink(), isFalse);
      expect(state(c).phase, LinkPhase.unlinking);
      expect(state(c).failure, GistFailure.network);
      expect(onDisk()!.phase, LinkPhase.unlinking);
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(const Duration(minutes: 1));
      expect(gh.methods, ['GET']);
      await t.pump(const Duration(minutes: 1));
      expect(gh.methods, ['GET', 'GET']);
      c.dispose();
      gh.work();
      final next = await container(t);
      link(next).resume();
      await t.pump();
      expect(gh.gist, isNull);
      expect(state(next).phase, isNull);
      expect(onDisk(), isNull);
      expect(gh.methods, isNot(contains('PATCH')));
    });

    testWidgets('an unlinking that cannot be saved is said until it is saved', (
      t,
    ) async {
      await gh.linked(prefs);
      final disk = _FullDisk(prefs);
      prefs = disk;
      final c = await container(t);
      gh.fail('error connecting to api.github.com');
      expect(await link(c).unlink(), isFalse);
      expect(state(c).phase, LinkPhase.unlinking);
      expect(state(c).failure, GistFailure.network);
      expect(state(c).unsaved, isTrue);
      expect(onDisk()!.phase, LinkPhase.linked, reason: 'what a restart sees');
      await t.pump(const Duration(minutes: 2));
      expect(state(c).unsaved, isTrue, reason: 'still so');
      disk.full = false;
      await t.pump(const Duration(minutes: 4));
      expect(state(c).unsaved, isFalse);
      expect(state(c).failure, GistFailure.network);
      expect(onDisk()!.phase, LinkPhase.unlinking);
    });

    testWidgets('an unlinking not saved ends with the deletion; one of a Gist '
        'that is not ours goes on being saved', (t) async {
      await gh.linked(prefs);
      final disk = _FullDisk(prefs);
      prefs = disk;
      gh.gist!['public'] = true;
      final c = await container(t);
      expect(await link(c).unlink(), isFalse);
      expect(state(c).failure, GistFailure.notOurs);
      expect(state(c).unsaved, isTrue);
      disk.full = false;
      await t.pump(const Duration(minutes: 2));
      expect(state(c).unsaved, isFalse);
      expect(onDisk()!.phase, LinkPhase.unlinking);
      expect(gh.gist, isNotNull);
      final asked = gh.methods.length;
      await t.pump(const Duration(hours: 5));
      expect(gh.methods, hasLength(asked));
    });

    testWidgets('a link that cannot be dropped is kept, without uploads', (
      t,
    ) async {
      await gh.linked(prefs);
      final disk = _FullDisk(prefs);
      prefs = disk;
      final c = await container(t);
      await link(c).dropHere();
      expect(state(c).phase, LinkPhase.unlinking);
      expect(state(c).unsaved, isTrue);
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(const Duration(hours: 1));
      expect(gh.methods, isEmpty);
      disk.full = false;
      await link(c).dropHere();
      expect(state(c).phase, isNull);
      expect(state(c).unsaved, isFalse);
      expect(onDisk(), isNull);
    });

    testWidgets('quitting waits for the unlinking to be saved', (t) async {
      await gh.linked(prefs);
      final disk = _FullDisk(prefs)..full = false;
      prefs = disk;
      final c = await container(t);
      final slow = Completer<void>();
      disk.slow = slow.future;
      unawaited(link(c).unlink());
      await t.pump();
      var stopped = false;
      unawaited(link(c).stop().then((_) => stopped = true));
      await t.pump(const Duration(seconds: 1));
      expect(stopped, isFalse);
      slow.complete();
      await t.pump();
      expect(stopped, isTrue);
      expect(onDisk()!.phase, LinkPhase.unlinking);
      expect(gh.methods, isEmpty, reason: 'left to the next start');
    });

    testWidgets('dropping the link during an upload forgets its result', (
      t,
    ) async {
      await gh.linked(prefs);
      final c = await container(t);
      final slow = Completer<void>();
      gh.delay = (_) => slow.future;
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(UploadPolicy.settle);
      await link(c).dropHere();
      slow.complete();
      await t.pump();
      expect(gh.methods, ['GET'], reason: 'checked, then not written');
      expect(state(c).phase, isNull);
      expect(onDisk(), isNull);
    });

    testWidgets('"not found" ends the link only when nobody can read it', (
      t,
    ) async {
      // Still readable: it belongs to another account than gh's.
      await gh.linked(prefs);
      gh.fail('gh: Not Found (HTTP 404)', on: 'DELETE');
      final other = await container(t, client: readable());
      expect(await link(other).unlink(), isFalse);
      expect(state(other).failure, GistFailure.gone);
      expect(onDisk()!.gistId, gistId);
      other.dispose();
      // Really gone.
      await gh.linked(prefs);
      gh.gist = null;
      final gone = await container(t);
      expect(await link(gone).unlink(), isTrue);
      expect(onDisk(), isNull);
    });

    testWidgets('stop: nothing is started any more', (t) async {
      await gh.linked(prefs);
      final c = await container(t);
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await link(c).stop();
      link(c).onSnapshots({ProviderId.claude: claudeSnap(fiveHour: 60)});
      await t.pump(const Duration(hours: 1));
      expect(gh.methods, isEmpty);
    });

    for (final (after, name) in [
      (const Duration(seconds: 2), 'in time: the link is kept'),
      (const Duration(seconds: 20), 'too late: the next start finds it'),
    ]) {
      testWidgets('quitting while the Gist is made, answered $name', (t) async {
        final c = await container(t);
        gh.delay = (_) => Future.delayed(after);
        unawaited(link(c).link());
        await t.pump();
        var stopped = false;
        unawaited(link(c).stop().then((_) => stopped = true));
        await t.pump(const Duration(seconds: 1));
        expect(stopped, isFalse);
        await t.pump(const Duration(seconds: 4));
        expect(stopped, isTrue, reason: 'five seconds at most');
        // The process ends here.
        c.dispose();
        await t.pump(const Duration(seconds: 20));
        gh.delay = (_) async {};
        final inTime = after < MobileLink.quitWait;
        expect(onDisk()!.phase, inTime ? LinkPhase.linked : LinkPhase.creating);
        final next = await container(t);
        link(next).resume();
        await t.pump();
        expect(state(next).gistId, DebugGh.id);
        expect(gh.methods.where((m) => m == 'POST'), hasLength(1));
      });
    }

    testWidgets('the saved link: anything odd is no link', (t) async {
      final good = MobileLinkRecord(
        phase: LinkPhase.linked,
        marker: marker,
        gistId: gistId,
      ).toJson();
      Future<MobileLinkRecord?> read(Object? json) async {
        await prefs.setString(MobileLinkRecord.prefsKey, jsonEncode(json));
        return onDisk();
      }

      expect((await read(good))!.gistId, gistId);
      expect((await read({...good, 'uploads': 3}))!.gistId, gistId);
      for (final bad in [
        null,
        3,
        {...good, 'gistId': null},
        {...good, 'gistId': '../user'},
        {...good, 'gistId': 5},
        {...good, 'marker': 'x'},
        {...good, 'phase': 'x'},
      ]) {
        expect(await read(bad), isNull, reason: '$bad');
      }
      await prefs.setString(MobileLinkRecord.prefsKey, '{{{');
      expect(onDisk(), isNull);
    });
  });

  group('which gh a run uses', () {
    var ran = 0;
    setUp(() => ran = 0);
    Future<ProcessOutput> real(
      String executable,
      List<String> args, {
      Duration timeout = Duration.zero,
      Map<String, String>? environment,
      String? stdin,
      String? workingDirectory,
      bool Function(String line)? stopWhen,
      bool Function(String name)? keepVariable,
    }) async {
      ran++;
      return const ProcessOutput(exitCode: 1, stdout: '', stderr: '');
    }

    for (final (name, sample, fake, debug, env, usesReal) in [
      ('release', false, false, false, <String, String>{}, true),
      ('debug', false, false, true, <String, String>{}, false),
      (
        'debug, asked for',
        false,
        false,
        true,
        {'TOKMORI_DEBUG_REAL_GH': '1'},
        true,
      ),
      ('sample data', true, false, true, {'TOKMORI_DEBUG_REAL_GH': '1'}, false),
      (
        'fake services',
        false,
        true,
        true,
        {'TOKMORI_DEBUG_REAL_GH': '1'},
        false,
      ),
    ]) {
      testWidgets(name, (t) async {
        await gh.linked(prefs);
        final before = prefs.getString(MobileLinkRecord.prefsKey);
        final c = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            clockProvider.overrideWithValue(() => fixedNow),
            snapshotsProvider.overrideWith(
              (ref) => Stream.value({ProviderId.claude: claudeSnap()}),
            ),
            ...mobileLinkOverrides(
              env,
              sample: sample,
              fakeServices: fake,
              realRunner: real,
              debug: debug,
            ),
          ],
        );
        addTearDown(c.dispose);
        final link = c.read(mobileLinkProvider.notifier);
        if (usesReal && debug) {
          // Only its own link, never the user's.
          expect(c.read(mobileLinkProvider).phase, isNull);
          await link.link();
          expect(ran, 1);
          expect(prefs.getString(MobileLinkRecord.prefsKey), before);
          expect(prefs.getString(debugMobileLinkKey), isNotNull);
          return;
        }
        if (usesReal) {
          expect(c.read(mobileLinkProvider).gistId, gistId);
          await link.unlink();
          expect(ran, 1);
          return;
        }
        // The user's own link is neither shown nor changed.
        expect(c.read(mobileLinkProvider).phase, isNull);
        await link.link();
        expect(
          c.read(mobileLinkProvider).phase,
          sample ? LinkPhase.linked : null,
        );
        await link.unlink();
        expect(ran, 0);
        expect(prefs.getString(MobileLinkRecord.prefsKey), before);
      });
    }
  });

  test('every failure says what to do; no text carries an address', () {
    for (final f in GistFailure.values) {
      final c = gistFailureCopy(f);
      expect(c.title, isNotEmpty);
      expect(c.detail, isNotEmpty);
    }
    expect(
      gistFailureCopy(GistFailure.missingScope).command,
      'gh auth refresh -s gist',
    );
    expect(gistFailureCopy(GistFailure.notLoggedIn).command, 'gh auth login');
  });

  group('settings section', () {
    Future<ProviderContainer> open(
      WidgetTester t, {
      Settings settings = const Settings(mobileLinkExpanded: true),
      Size size = const Size(760, 4000),
      Brightness brightness = Brightness.light,
      double textScale = 1,
    }) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await writeSettings(prefs, settings);
      final poller = UsagePoller(collectors: [FakeCollector(claudeSnap())]);
      addTearDown(poller.dispose);
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            ...overrides(t).cast(),
            pollerProvider.overrideWithValue(poller),
            collectorsProvider.overrideWithValue([]),
            deepSeekHintProvider.overrideWith((ref) async => DeepSeekHint.none),
          ],
          child: MaterialApp(
            theme: tokTheme(brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: const SettingsPage(),
          ),
        ),
      );
      await t.pump(const Duration(seconds: 1));
      return ProviderScope.containerOf(t.element(find.byType(SettingsPage)));
    }

    testWidgets('folded by default; says what goes up and who can read it', (
      t,
    ) async {
      await open(t, settings: const Settings());
      expect(find.text('모바일 연결'), findsOneWidget);
      expect(find.byType(MobileLinkSection), findsNothing);
      await t.tap(find.text('모바일 연결'));
      await t.pumpAndSettle();
      expect(readSettings(prefs).mobileLinkExpanded, isTrue);
      expect(find.textContaining('올리는 것'), findsOneWidget);
      expect(find.textContaining('주소를 아는 사람'), findsOneWidget);
      expect(find.byType(QrImageView), findsNothing);
      expect(gh.methods, isEmpty);
    });

    testWidgets('연결 → QR, code, copy → 연결 해제 with a confirmation', (t) async {
      String? copied;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await open(t);
      await t.tap(find.text('연결'));
      await t.pumpAndSettle();
      expect(find.byType(QrImageView), findsOneWidget);
      expect(find.text(syncLink(DebugGh.id)), findsOneWidget);
      expect(find.textContaining('마지막으로 올린 시각'), findsOneWidget);
      await t.tap(find.text('코드 복사'));
      await t.pump();
      expect(copied, syncLink(DebugGh.id));
      await t.pump(const Duration(seconds: 3));

      await t.tap(find.text('연결 해제'));
      await t.pumpAndSettle();
      await t.tap(find.text('취소'));
      await t.pumpAndSettle();
      expect(gh.methods, ['POST']);
      await t.tap(find.text('연결 해제'));
      await t.pumpAndSettle();
      await t.tap(find.text('해제하기'));
      await t.pumpAndSettle();
      expect(gh.methods, ['POST', 'GET', 'DELETE']);
      expect(find.byType(QrImageView), findsNothing);
      expect(find.text('연결'), findsOneWidget);
    });

    testWidgets('a deletion that fails says so; the link can be dropped here '
        'alone', (t) async {
      await gh.linked(prefs);
      await open(t);
      expect(find.byType(QrImageView), findsOneWidget);
      gh.fail('error connecting to api.github.com');
      await t.tap(find.text('연결 해제'));
      await t.pumpAndSettle();
      await t.tap(find.text('해제하기'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('아직 지우지 못했어요'), findsOneWidget);
      expect(find.text('GitHub에 연결하지 못했어요'), findsOneWidget);
      expect(find.text('다시 시도'), findsOneWidget);
      expect(find.byType(QrImageView), findsNothing);
      await t.tap(find.text('이 PC에서만 연결 끊기'));
      await t.pumpAndSettle();
      expect(find.textContaining('Gist는 지우지 않아요'), findsOneWidget);
      await t.tap(find.text('끊기'));
      await t.pumpAndSettle();
      expect(find.text('연결'), findsOneWidget);
      expect(gh.methods, ['GET']);
      expect(onDisk(), isNull);
    });

    testWidgets('a Gist that is not ours offers only to drop the link', (
      t,
    ) async {
      await gh.linked(prefs);
      gh.gist!['public'] = true;
      final c = await open(t);
      c.read(mobileLinkProvider.notifier).onSnapshots({
        ProviderId.claude: claudeSnap(),
      });
      await t.pump(UploadPolicy.settle);
      await t.pump();
      expect(find.text('연결을 확인할 수 없어요'), findsOneWidget);
      expect(find.text('연결 해제'), findsNothing);
      expect(find.text('이 PC에서만 연결 끊기'), findsOneWidget);
    });

    testWidgets('an unfinished creation: retry or cancel', (t) async {
      gh.fail('error connecting to api.github.com');
      await open(t);
      await t.tap(find.text('연결'));
      await t.pumpAndSettle();
      expect(find.textContaining('연결을 마치지 못했어요'), findsOneWidget);
      expect(find.text('연결 취소'), findsOneWidget);
      gh.work();
      await t.tap(find.text('다시 확인'));
      await t.pumpAndSettle();
      expect(find.text('이전 연결 시도를 확인하지 못했어요'), findsOneWidget);
      expect(find.byType(QrImageView), findsNothing);
      await t.tap(find.text('새로 연결'));
      await t.pumpAndSettle();
      expect(find.textContaining('Gist가 GitHub에 남아 있을 수'), findsOneWidget);
      expect(find.textContaining('gist.github.com'), findsWidgets);
      await t.tap(find.text('취소'));
      await t.pumpAndSettle();
      expect(gh.methods, ['POST', 'GET']);
      await t.tap(find.text('새로 연결'));
      await t.pumpAndSettle();
      await t.tap(find.text('새로 연결').last);
      await t.pumpAndSettle();
      expect(find.byType(QrImageView), findsOneWidget);
    });

    testWidgets('a cancelled creation nobody can find is not called gone', (
      t,
    ) async {
      gh.fail('error connecting to api.github.com');
      await open(t);
      await t.tap(find.text('연결'));
      await t.pumpAndSettle();
      gh.work();
      await t.tap(find.text('연결 취소'));
      await t.pumpAndSettle();
      expect(find.textContaining('있는지 확인하지 못했어요'), findsOneWidget);
      expect(find.text('다시 확인'), findsOneWidget);
      expect(find.text('이 PC에서만 연결 끊기'), findsOneWidget);
    });

    testWidgets('a link that cannot be saved says so', (t) async {
      prefs = _FullDisk(prefs);
      await open(t);
      await t.tap(find.text('모바일 연결'));
      await t.pumpAndSettle();
      await t.tap(find.text('연결'));
      await t.pumpAndSettle();
      expect(find.text('연결 상태를 저장하지 못했어요'), findsOneWidget);
    });

    testWidgets('an unlinking that cannot be saved warns of the uploads', (
      t,
    ) async {
      await gh.linked(prefs);
      prefs = _FullDisk(prefs);
      final c = await open(t);
      await t.tap(find.text('모바일 연결'));
      await t.pumpAndSettle();
      gh.fail('error connecting to api.github.com');
      await c.read(mobileLinkProvider.notifier).unlink();
      await t.pump();
      expect(find.text('연결 해제를 저장하지 못했어요'), findsOneWidget);
      expect(find.textContaining('올리기가 재개될 수 있어요'), findsOneWidget);
      expect(find.text('GitHub에 연결하지 못했어요'), findsOneWidget);
    });

    testWidgets('a failure shows the command to run and a retry', (t) async {
      await gh.linked(prefs);
      final c = await open(t);
      gh.fail('', code: 4);
      c.read(mobileLinkProvider.notifier).onSnapshots({
        ProviderId.claude: claudeSnap(),
      });
      await t.pump(UploadPolicy.settle);
      await t.pump();
      expect(find.text('gh auth login'), findsOneWidget);
      gh.work();
      await t.pump(const Duration(seconds: 65));
      expect(gh.methods, hasLength(1), reason: 'backed off');
      await t.tap(find.text('다시 시도'));
      await t.pump(const Duration(milliseconds: 1));
      await t.pump();
      expect(gh.methods, ['GET', 'GET', 'PATCH']);
      expect(find.text('gh auth login'), findsNothing);
    });

    for (final b in Brightness.values) {
      testWidgets('fits a narrow window with large text, ${b.name}', (t) async {
        for (final phase in [null, ...LinkPhase.values]) {
          await prefs.remove(MobileLinkRecord.prefsKey);
          if (phase != null) await gh.linked(prefs, phase: phase);
          await open(
            t,
            size: const Size(480, 6000),
            brightness: b,
            textScale: 1.6,
          );
          expect(t.takeException(), isNull);
          await t.pumpWidget(const SizedBox());
        }
      });
    }

    testWidgets('the copied diagnostics never name the Gist', (t) async {
      String? copied;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await gh.linked(prefs);
      // A failing link, so that there would be something to tell.
      gh.fail('gists/$gistId\ngh: Not Found (HTTP 404)');
      final c = await open(
        t,
        settings: const Settings(
          mobileLinkExpanded: true,
          diagnosticsExpanded: true,
        ),
      );
      c.read(mobileLinkProvider.notifier).onSnapshots({
        ProviderId.claude: claudeSnap(),
      });
      await t.pump(UploadPolicy.settle);
      await t.pump();
      expect(c.read(mobileLinkProvider).failure, GistFailure.gone);
      await t.tap(find.text('진단 정보 복사'));
      await t.pump();
      expect(copied, startsWith('토큰모리 진단'));
      expect(copied, isNot(contains(gistId)));
      expect(copied, isNot(contains(marker)));
      await t.pump(const Duration(seconds: 3));
    });
  });

  testWidgets('the app feeds each new snapshot to the uploads', (t) async {
    await writeSettings(prefs, const Settings(showMori: false));
    await gh.linked(prefs);
    final feed =
        StreamController<Map<ProviderId, ProviderSnapshot>>.broadcast();
    addTearDown(feed.close);
    final poller = UsagePoller(collectors: [FakeCollector(claudeSnap())]);
    addTearDown(poller.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          ...overrides(t, feed: feed.stream).cast(),
          pollerProvider.overrideWithValue(poller),
        ],
        child: const TokmoriApp(),
      ),
    );
    feed.add({ProviderId.claude: claudeSnap()});
    await t.pump();
    await t.pump(UploadPolicy.settle);
    expect(gh.methods, ['GET', 'PATCH']);
    await t.pumpWidget(const SizedBox());
  });
}
