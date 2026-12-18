import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../settings.dart';
import '../shared/theme.dart';
import 'updater.dart';

@immutable
class UpdateStatus {
  final String? currentVersion;
  final ReleaseInfo? available;

  /// Why self-update is not possible here (dev build, read-only folder).
  final String? blocked;
  final bool checking;
  final bool installing;
  final String? error;

  const UpdateStatus({
    this.currentVersion,
    this.available,
    this.blocked,
    this.checking = false,
    this.installing = false,
    this.error,
  });

  UpdateStatus copyWith({
    String? currentVersion,
    ReleaseInfo? available,
    String? blocked,
    bool? checking,
    bool? installing,
    String? error,
    bool clearError = false,
  }) => UpdateStatus(
    currentVersion: currentVersion ?? this.currentVersion,
    available: available ?? this.available,
    blocked: blocked ?? this.blocked,
    checking: checking ?? this.checking,
    installing: installing ?? this.installing,
    error: clearError ? null : (error ?? this.error),
  );
}

/// Owns the [Updater]: checks at start and every 24 h and applies the
/// update policy. `onReadyToExit` is called after the swap script started.
class UpdateNotifier extends Notifier<UpdateStatus> {
  Updater? _updater;
  Timer? _daily;
  VoidCallback? _exit;

  @override
  UpdateStatus build() {
    ref.onDispose(() => _daily?.cancel());
    return const UpdateStatus();
  }

  void start(Updater updater, {required VoidCallback onReadyToExit}) {
    _updater = updater;
    _exit = onReadyToExit;
    state = state.copyWith(
      currentVersion: updater.currentVersion,
      blocked: updater.whyCannotInstall(),
    );
    _daily?.cancel();
    _daily = Timer.periodic(const Duration(hours: 24), (_) => checkNow());
    unawaited(checkNow());
  }

  Future<void> checkNow() async {
    final u = _updater;
    if (u == null || state.checking) return;
    state = state.copyWith(checking: true, clearError: true);
    final r = await u.check();
    state = UpdateStatus(
      currentVersion: state.currentVersion,
      available: r,
      blocked: state.blocked,
    );
    if (r != null) maybeAutoInstall(dashboardVisible: _dashboardVisible());
  }

  /// Set by the app: true while the dashboard is on screen.
  bool Function() dashboardVisible = () => true;
  bool _dashboardVisible() => dashboardVisible();

  /// `auto` installs when the dashboard is not on screen; otherwise the
  /// banner stays until the user acts or the window is hidden.
  void maybeAutoInstall({required bool dashboardVisible}) {
    final s = state;
    if (s.available == null || s.blocked != null || s.installing) return;
    if (ref.read(settingsProvider).updatePolicy != UpdatePolicy.auto) return;
    if (dashboardVisible) return;
    unawaited(installNow());
  }

  Future<void> installNow() async {
    final u = _updater;
    final r = state.available;
    if (u == null || r == null || state.installing) return;
    state = state.copyWith(installing: true, clearError: true);
    try {
      await u.install(r);
      _exit?.call();
    } on UpdateException catch (e) {
      state = state.copyWith(installing: false, error: e.message);
    }
  }
}

final updateProvider = NotifierProvider<UpdateNotifier, UpdateStatus>(
  UpdateNotifier.new,
);

/// Dashboard banner for an available update; null when there is none.
class UpdateBanner extends ConsumerWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(updateProvider);
    final r = s.available;
    if (r == null && s.error == null) return const SizedBox.shrink();
    final palette = TokPalette.of(context);
    final text =
        s.error ??
        (s.blocked != null
            ? '새 버전 ${r!.version}이 있어요. ${s.blocked}'
            : '새 버전 ${r!.version}이 있어요');
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: TokColors.accent.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
          child: Row(
            children: [
              const Icon(Icons.system_update_alt_rounded, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: palette.text),
                ),
              ),
              if (r != null && s.blocked == null)
                TextButton(
                  onPressed: s.installing
                      ? null
                      : () => ref.read(updateProvider.notifier).installNow(),
                  child: Text(s.installing ? '설치 중…' : '지금 업데이트'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Version line and "업데이트 확인" for the settings page.
class UpdateSettingsTile extends ConsumerWidget {
  const UpdateSettingsTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(updateProvider);
    final status = s.checking
        ? '확인 중…'
        : s.available != null
        ? '새 버전 ${s.available!.version}'
        : '최신 버전';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text('현재 버전 ${s.currentVersion ?? '-'} · $status')),
          OutlinedButton(
            onPressed: s.checking
                ? null
                : () => ref.read(updateProvider.notifier).checkNow(),
            child: const Text('업데이트 확인'),
          ),
        ],
      ),
    );
  }
}
