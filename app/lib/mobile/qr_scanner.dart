import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Reads a QR code with the camera.
abstract interface class QrScanner {
  /// False: the link page only offers typing and pasting.
  bool get available;

  /// The text of the code; null when the user went back.
  Future<String?> scan(BuildContext context);
}

/// No camera support in this build.
class NoQrScanner implements QrScanner {
  const NoQrScanner();

  @override
  bool get available => false;

  @override
  Future<String?> scan(BuildContext context) async => null;
}

final qrScannerProvider = Provider<QrScanner>((ref) => const NoQrScanner());
