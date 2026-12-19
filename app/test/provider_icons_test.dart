import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/shared/provider_card.dart';
import 'package:tokmori/shared/provider_meta.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

/// Width and height from a PNG's IHDR.
(int, int) pngSize(Uint8List b) {
  final d = ByteData.sublistView(b);
  return (d.getUint32(16), d.getUint32(20));
}

void main() {
  test('every provider has a bundled 16x16 icon in both themes', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('- assets/providers/'));
    for (final id in ProviderId.values) {
      for (final b in Brightness.values) {
        final path = providerIconAsset(id, b);
        final file = File(path);
        expect(file.existsSync(), isTrue, reason: path);
        expect(pngSize(file.readAsBytesSync()), (16, 16), reason: path);
      }
    }
  });

  test('pixel icons: the whole multiple nearest the target (ties down, '
      'at least 1x)', () {
    // Card titles, the strip and settings rows (target 21): 1x at 100 %,
    // 2x at 125 % and 150 %, 3x at 200 %.
    final title = {1.0: 16.0, 1.25: 25.6, 1.5: 21.333, 2.0: 24.0, 3.0: 21.333};
    // Compact cards and the strip's small form (target 16).
    final small = {1.0: 16.0, 1.25: 12.8, 1.5: 10.667, 2.0: 16.0, 3.0: 16.0};
    for (final (target, table) in [
      (providerIconTitle, title),
      (providerIconSmall, small),
    ]) {
      table.forEach((dpr, logical) {
        expect(
          pixelIconSize(target, dpr),
          closeTo(logical, 0.01),
          reason: '$target@$dpr',
        );
      });
    }
    expect(pixelIconSize(providerIconTitle, 1.5) * 1.5, 32, reason: '2x');
    expect(pixelIconSize(4, 1), 16, reason: 'at least 1:1');
    for (final dpr in [1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]) {
      for (final target in [providerIconTitle, providerIconSmall]) {
        final px = pixelIconSize(target, dpr) * dpr;
        expect(px % 16, closeTo(0, 1e-6), reason: '$target@$dpr');
      }
    }
  });

  test('only Codex changes ink in the dark theme', () {
    for (final id in ProviderId.values) {
      final light = providerIconAsset(id, Brightness.light);
      final dark = providerIconAsset(id, Brightness.dark);
      if (id == ProviderId.codex) {
        expect(light, 'assets/providers/codex.png');
        expect(dark, 'assets/providers/codex_dark.png');
      } else {
        expect(dark, light);
      }
    }
  });

  for (final b in Brightness.values) {
    testWidgets('card title: the pixel icon, unsmoothed, 2x at 150 % ($b)', (
      t,
    ) async {
      t.view.devicePixelRatio = 1.5;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: tokTheme(b),
          home: Scaffold(
            body: SizedBox(
              width: 300,
              height: 420,
              child: ProviderCard(
                provider: ProviderId.codex,
                snapshot: codexSnap(),
                now: fixedNow,
                ringSize: 180,
              ),
            ),
          ),
        ),
      );
      final image = t.widget<Image>(find.byType(Image));
      expect(image.filterQuality, FilterQuality.none);
      expect(image.width! * 1.5, closeTo(32, 1e-6), reason: '32 physical');
      // Scaled up to its size, not left at 16 px.
      expect(image.fit, BoxFit.fill);
      expect(t.getSize(find.byType(Image)).width, closeTo(21.333, 0.01));
      // Centred on the title text, in a title row of 28.
      final icon = t.getRect(find.byType(Image));
      final name = t.getRect(
        find.textContaining('Codex', findRichText: true).first,
      );
      expect(icon.center.dy, closeTo(name.center.dy, 1));
      expect(image.semanticLabel, 'ChatGPT Codex');
      expect(
        (image.image as AssetImage).assetName,
        b == Brightness.dark
            ? 'assets/providers/codex_dark.png'
            : 'assets/providers/codex.png',
      );
    });
  }

  testWidgets('a picture that cannot load falls back to the Material icon', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        home: DefaultAssetBundle(
          bundle: _NoAssets(),
          child: const Center(child: ProviderIcon(ProviderId.claude, size: 16)),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byIcon(providerIcon(ProviderId.claude)), findsOneWidget);
  });
}

class _NoAssets extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      throw FlutterError('no asset $key');
}
