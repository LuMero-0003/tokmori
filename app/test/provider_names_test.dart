import 'package:flutter_test/flutter_test.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/provider_meta.dart';
import 'package:tokmori_core/tokmori_core.dart';

void main() {
  test('Antigravity is shown as Gemini; the full name and ids stay', () {
    expect(providerName(ProviderId.antigravity), 'Gemini');
    expect(providerFullName(ProviderId.antigravity), 'Gemini Antigravity');
    expect(providerInitial(ProviderId.antigravity), 'G');
    // The tool to install or sign in to is still named.
    expect(providerTool(ProviderId.antigravity), contains('Antigravity'));
    // Stored settings keep the id: no migration.
    final json = const Settings().toJson();
    expect(json['enabled'], contains('antigravity'));
  });

  test('widget initials do not clash', () {
    final initials = ProviderId.values.map(providerInitial).toList();
    expect(initials.toSet().length, initials.length);
  });
}
