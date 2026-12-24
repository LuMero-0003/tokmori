import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../app_config.dart';
import '../settings.dart' show readStringPref, sharedPrefsProvider;
import '../shared/clock_state.dart';
import 'phone_state.dart';

const phoneUpdateKey = 'phone.update';

/// The release asset with the phone app (tool/release_android.ps1).
String androidApkName(String version) => 'tokenmori-$version-android.apk';

/// This app's version, "x.y.z".
final phoneVersionProvider = FutureProvider<String>(
  (ref) async => (await PackageInfo.fromPlatform()).version,
);

/// The version of a release newer than this app; null when there is none
/// that is known of. Asks GitHub at most once a day.
class PhoneUpdate extends Notifier<String?> {
  static const every = Duration(days: 1);

  bool _checking = false;

  @override
  String? build() => null;

  Future<void> checkIfDue() async {
    if (_checking) return;
    _checking = true;
    try {
      await _check();
    } finally {
      _checking = false;
    }
  }

  Future<void> _check() async {
    final prefs = ref.read(sharedPrefsProvider);
    final current = await ref.read(phoneVersionProvider.future);
    if (!ref.mounted) return;
    Object? json;
    try {
      json = jsonDecode(readStringPref(prefs, phoneUpdateKey) ?? 'null');
    } on FormatException {
      json = null;
    }
    final saved = json is Map ? json : const {};
    _show(saved['latest'], current);
    final now = ref.read(clockProvider)().toUtc();
    final checked = readTime(saved['checkedAt']);
    if (checked != null &&
        !checked.isAfter(now) &&
        now.difference(checked) < every) {
      return;
    }
    final sync = ref.read(phoneSyncProvider);
    if (!await sync.reserveRequest()) return;
    if (!ref.mounted) return;
    Object? latest = saved['latest'];
    try {
      final r = await checkLatestReleaseBounded(
        ref.read(httpClientProvider),
        owner: githubOwner,
        repo: githubRepo,
        now: now,
      );
      // A release may be for the PC alone.
      latest = r != null && assetNamed(r, androidApkName(r.version)) != null
          ? r.version
          : null;
    } on ReleaseCheckException catch (e) {
      // Nothing to tell the user: asked again tomorrow. But the Gist is not
      // asked for either while GitHub wants no request.
      if (e.kind == ReleaseCheckFailure.rateLimited) {
        await sync.block(e.retryAfter);
      }
    }
    await prefs.setString(
      phoneUpdateKey,
      jsonEncode({'checkedAt': now.toIso8601String(), 'latest': latest}),
    );
    if (ref.mounted) _show(latest, current);
  }

  void _show(Object? latest, String current) {
    final version = latest is String ? parseReleaseVersion(latest) : null;
    state = version != null && compareVersions(version, current) > 0
        ? version
        : null;
  }
}

final phoneUpdateProvider = NotifierProvider<PhoneUpdate, String?>(
  PhoneUpdate.new,
);
