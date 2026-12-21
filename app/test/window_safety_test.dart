import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/desktop/window_controller.dart';
import 'package:tokmori/settings.dart';

import 'window_fakes.dart';

/// No saved value may keep the app invisible (GPT review 2, critical 1).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final primary = monitor(const Rect.fromLTWH(0, 0, 1920, 1080));
  final left = monitor(const Rect.fromLTWH(-1920, 0, 1920, 1080));

  group('implausible saved coordinates are not read', () {
    test('legacy bounds', () {
      final s = Settings.fromJson({
        'bounds': {
          'dashboard': [1e200, 0, 900, 560],
          'widget': [0, 0, -5, 120],
          'other': [10, 10, 1e9, 120],
        },
      });
      expect(s.bounds, isEmpty);
      expect(
        Settings.fromJson({
          'bounds': {
            'widget': [-3000, 200, 400, 150],
          },
        }).bounds['widget'],
        [-3000, 200, 400, 150],
      );
    });

    test('layout places', () {
      final s = Settings.fromJson({
        'layoutBounds': {
          'far': {
            'widget': [0, 1e200, 0, 312, 112, 96],
          },
          'index': {
            'widget': [99, 0, 0, 312, 112, 96],
          },
          'dpi': {
            'widget': [0, 0, 0, 312, 112, 0],
          },
          'size': {
            'widget': [0, 0, 0, 312, 1e9, 96],
          },
          'seq': {
            'widget': [0, 0, 0, 312, 112, 96, -1],
          },
          'ok': {
            'widget': [1, -40, 20, 312, 112, 144],
          },
          'okSeq': {
            'widget': [1, -40, 20, 312, 112, 144, 3],
          },
        },
      });
      expect(s.layoutBounds.keys, ['ok', 'okSeq']);
    });
  });

  test('the nearest monitor is always one of them, however far away', () {
    for (final r in [
      const Rect.fromLTWH(1e200, 0, 900, 560),
      const Rect.fromLTWH(-1e300, -1e300, 10, 10),
      Rect.fromLTWH(double.maxFinite / 2, 0, 1, 1),
    ]) {
      final i = monitorIndexFor(r, [left, primary]);
      expect(i, inInclusiveRange(0, 1));
    }
    expect(
      legacyOnPrimary(const Rect.fromLTWH(1e200, 0, 10, 10), [left, primary]),
      isNull,
    );
  });

  test('a placement that throws still ends in a visible window', () async {
    final desk = FakeDesk(monitors: [left, primary]);
    final t = makeController(desk);
    addTearDown(t.c.dispose);
    desk.placeThrows = StateError('broken');
    await expectLater(t.c.place(WindowMode.widget), throwsStateError);
    expect(desk.visible, isFalse);
    desk.placeThrows = null;
    await t.c.showAtDefault();
    expect(desk.visible, isTrue);
    expect(primary.work.contains(desk.visibleRect.center), isTrue);
  });

  group('extreme or broken saved places still end in a visible window', () {
    for (final (name, s) in [
      (
        'legacy',
        const Settings(
          bounds: {
            'dashboard': [1e200, 0, 900, 560],
            'widget': [1e200, -1e200, 400, 150],
          },
        ),
      ),
      (
        'layout',
        const Settings(
          layoutBounds: {
            'x': {
              'widget': [7, 1e200, 0, 312, 112, 96],
              'dashboard': [0, 0, 0, 1e200, 1e200, 96],
            },
          },
        ),
      ),
    ]) {
      for (final m in WindowMode.values) {
        test('$name, $m', () async {
          final desk = FakeDesk(monitors: [left, primary]);
          final t = makeController(desk, initial: s);
          addTearDown(t.c.dispose);
          await shown(t.c, m);
          expect(desk.visible, isTrue);
          final work = primary.work.expandToInclude(left.work).inflate(0.5);
          expect(work.contains(desk.visibleRect.topLeft), isTrue);
          expect(work.contains(desk.visibleRect.bottomRight), isTrue);
        });
      }
    }
  });
}
