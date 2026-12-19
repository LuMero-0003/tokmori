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

  test('pixel icons cover whole screen pixels', () {
    expect(pixelIconSize(32, 1), 32);
    expect(pixelIconSize(32, 1.5), 32);
    expect(pixelIconSize(24, 1), 16);
    expect(pixelIconSize(24, 1.5), closeTo(21.33, 0.01));
    expect(pixelIconSize(24, 2), 24);
    expect(pixelIconSize(32, 1.25), closeTo(25.6, 0.01));
    expect(pixelIconSize(8, 1), 16, reason: 'at least 1:1');
    for (final dpr in [1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]) {
      for (final box in [24.0, 32.0]) {
        final px = pixelIconSize(box, dpr) * dpr;
        expect(px % 16, closeTo(0, 1e-6), reason: '$box@$dpr');
        expect(pixelIconSize(box, dpr), lessThanOrEqualTo(box + 1e-6));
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
    testWidgets('card title: the pixel icon, unsmoothed, 32 px ($b)', (
      t,
    ) async {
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
      expect(image.width, 32);
      // Scaled up to the box, not left at 16 px.
      expect(image.fit, BoxFit.fill);
      expect(t.getSize(find.byType(ProviderIcon)), const Size(32, 32));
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
