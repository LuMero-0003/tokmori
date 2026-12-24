import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:tokmori_core/tokmori_core.dart';

import '../app_config.dart';

class UpdateException implements Exception {
  /// Korean, shown to the user.
  final String message;
  const UpdateException(this.message);

  /// Turns anything thrown while updating into a Korean message.
  factory UpdateException.from(Object e) {
    if (e is UpdateException) return e;
    if (e is DownloadException) {
      return UpdateException(switch (e.kind) {
        DownloadFailure.network => '업데이트를 내려받지 못했어요',
        DownloadFailure.timeout => '업데이트를 내려받는 시간이 너무 오래 걸렸어요',
        DownloadFailure.status => '업데이트를 내려받지 못했어요 (${e.statusCode})',
        DownloadFailure.redirect => '허용되지 않은 주소로 연결돼서 업데이트를 취소했어요',
        DownloadFailure.tooLarge ||
        DownloadFailure.size => '업데이트 파일 크기가 맞지 않아 취소했어요',
      });
    }
    if (e is FormatException) {
      return const UpdateException('업데이트 파일이 손상돼서 설치를 취소했어요');
    }
    if (e is FileSystemException) {
      return const UpdateException('업데이트 파일을 쓰지 못했어요. 디스크 공간과 권한을 확인해 주세요');
    }
    if (e is ProcessException) {
      return const UpdateException('업데이트를 시작하지 못했어요');
    }
    return const UpdateException('업데이트 중 문제가 생겼어요');
  }

  @override
  String toString() => 'UpdateException($message)';
}

/// SHA256SUMS.txt is a few short lines.
const maxChecksumBytes = 64 * 1024;

/// The file [name] of [r] and the list of checksums; throws when one is
/// missing or larger than it may be. Leaves nothing behind.
({ReleaseAsset file, ReleaseAsset sums}) updateAssets(
  ReleaseInfo r,
  String name, {
  required int maxBytes,
}) {
  final file = assetNamed(r, name);
  final sums = assetNamed(r, checksumsAssetName);
  if (file == null || sums == null) {
    throw const UpdateException('릴리스에 업데이트 파일이 없어요');
  }
  if (file.size > maxBytes || sums.size > maxChecksumBytes) {
    throw const UpdateException('업데이트 파일 크기가 맞지 않아 취소했어요');
  }
  return (file: file, sums: sums);
}

/// Downloads the file [name] of [r] to [target] and checks it against the
/// release's SHA256SUMS.txt. Returns its SHA-256; [progress] gets the bytes
/// so far and in all. Throws for anything else than that very file; [target]
/// may be there then, for the caller to delete.
Future<String> downloadVerified(
  http.Client client,
  ReleaseInfo r,
  String name,
  File target, {
  required int maxBytes,
  void Function(int done, int total)? progress,
}) async {
  final (file: asset, sums: sumsAsset) = updateAssets(
    r,
    name,
    maxBytes: maxBytes,
  );
  final sums = BytesBuilder(copy: false);
  await downloadHashed(
    client,
    sumsAsset.url,
    sums.add,
    maxBytes: maxChecksumBytes,
    expectedBytes: sumsAsset.size,
    deadline: const Duration(minutes: 2),
  );
  final expected = sha256For(utf8.decode(sums.takeBytes()), asset.name);
  if (expected == null) {
    throw const UpdateException('업데이트 파일의 체크섬을 찾지 못했어요');
  }

  final sink = target.openSync(mode: FileMode.writeOnly);
  final String actual;
  var done = 0;
  progress?.call(0, asset.size);
  try {
    actual = await downloadHashed(
      client,
      asset.url,
      (chunk) {
        sink.writeFromSync(chunk);
        done += chunk.length;
        progress?.call(done, asset.size);
      },
      maxBytes: maxBytes,
      expectedBytes: asset.size,
    );
  } finally {
    sink.closeSync();
  }
  if (actual != expected) {
    throw const UpdateException('업데이트 파일 검증에 실패해서 설치를 취소했어요');
  }
  return actual;
}
