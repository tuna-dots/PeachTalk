import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

final class CopilotInstallException implements Exception {
  const CopilotInstallException(this.message);

  final String message;

  @override
  String toString() => message;
}

typedef CopilotArchive = ({String name, String hash, int size});
typedef CopilotExtractor = Future<void> Function(File archive, File executable);

final class CopilotInstaller {
  CopilotInstaller({Directory? installRoot})
    : this._(
        installRoot,
        Abi.current(),
        http.Client.new,
        null,
        _extractExecutable,
      );

  CopilotInstaller.forTesting({
    required Directory installRoot,
    required Abi abi,
    required http.Client Function() makeClient,
    required CopilotArchive archive,
    required CopilotExtractor extract,
  }) : this._(installRoot, abi, makeClient, archive, extract);

  CopilotInstaller._(
    this._installRoot,
    this._abi,
    this._makeClient,
    this._archiveOverride,
    this._extract,
  );

  // Digests and sizes from github/copilot-cli release v1.0.129.
  static const version = '1.0.129';
  static const _archives = <Abi, CopilotArchive>{
    Abi.windowsX64: (
      name: 'copilot-win32-x64.zip',
      hash: '28efe3638a107a8046ac2ca6ee93d05f1e9fa65051748d2fc0b2d62df94b3eae',
      size: 160369635,
    ),
    Abi.windowsArm64: (
      name: 'copilot-win32-arm64.zip',
      hash: '38eafa7874dab54bb5558056cce5fb1c1247f7197f7aeef54d9f633ce874c8a0',
      size: 163368998,
    ),
    Abi.macosX64: (
      name: 'copilot-darwin-x64.tar.gz',
      hash: '43244295147a8cd36826374d5869d2b81bbf54feab27632fc54ac0dc0c6dc4db',
      size: 181439134,
    ),
    Abi.macosArm64: (
      name: 'copilot-darwin-arm64.tar.gz',
      hash: '27bfe735803d9b3aabfe1d56a56467e25b651314219c57f7c4657742d6cf1397',
      size: 172653518,
    ),
  };

  final Directory? _installRoot;
  final Abi _abi;
  final http.Client Function() _makeClient;
  final CopilotArchive? _archiveOverride;
  final CopilotExtractor _extract;
  Future<String>? _installing;

  Future<Directory> _versionRoot() async => Directory(
    p.join(
      (_installRoot ?? await getApplicationSupportDirectory()).absolute.path,
      'copilot',
      version,
    ),
  );

  String get _executableName =>
      _abi == Abi.windowsX64 || _abi == Abi.windowsArm64
      ? 'copilot.exe'
      : 'copilot';

  Directory _installDirectory(Directory versionRoot) =>
      Directory(p.join(versionRoot.path, _abi.toString()));

  Future<String?> findInstalled() async {
    if (!_archives.containsKey(_abi)) return null;
    final directory = _installDirectory(await _versionRoot());
    final executable = File(p.join(directory.path, _executableName));
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        await FileSystemEntity.type(executable.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await executable.length() == 0) {
      return null;
    }
    return executable.path;
  }

  Future<String> install({required void Function(double) onProgress}) =>
      _installing ??= _install(onProgress).whenComplete(() {
        _installing = null;
      });

  Future<String> _install(void Function(double) onProgress) async {
    final asset = _archiveOverride ?? _archives[_abi];
    if (asset == null) {
      throw const CopilotInstallException(
        '이 기기에서는 GitHub Copilot CLI 자동 설치를 지원하지 않습니다.',
      );
    }

    Directory? staging;
    Directory? versionRoot;
    try {
      final existing = await findInstalled();
      if (existing != null) {
        onProgress(1);
        return existing;
      }

      versionRoot = await (await _versionRoot()).create(recursive: true);
      final installDirectory = _installDirectory(versionRoot);
      staging = await versionRoot.createTemp('.install-');
      final archive = File(p.join(staging.path, asset.name));
      onProgress(0);
      await _download(asset, archive, onProgress);
      final digest = await sha256.bind(archive.openRead()).first;
      if (digest.toString() != asset.hash) {
        throw const CopilotInstallException(
          '다운로드한 Copilot CLI의 SHA-256 검증에 실패했습니다. 다시 시도해 주세요.',
        );
      }

      final payload = await Directory(p.join(staging.path, 'payload')).create();
      final executable = File(p.join(payload.path, _executableName));
      onProgress(0.93);
      await _extract(archive, executable);
      if (!await executable.exists() || await executable.length() == 0) {
        throw const CopilotInstallException(
          '공식 설치 파일에서 Copilot CLI 실행 파일을 확인하지 못했습니다.',
        );
      }

      try {
        await payload.rename(installDirectory.path);
      } on FileSystemException {
        // A second process can finish installing while the download is running.
        if (await findInstalled() == null) rethrow;
      }
      onProgress(1);
      return p.join(installDirectory.path, _executableName);
    } on CopilotInstallException {
      rethrow;
    } on FileSystemException {
      throw const CopilotInstallException(
        'Copilot CLI 파일을 저장할 수 없습니다. 디스크 공간과 폴더 권한을 확인해 주세요.',
      );
    } on ProcessException {
      throw const CopilotInstallException(
        'Copilot CLI 압축을 풀 수 없습니다. 시스템 압축 도구를 확인해 주세요.',
      );
    } finally {
      if (staging != null && versionRoot != null) {
        try {
          final root = p.normalize(await versionRoot.resolveSymbolicLinks());
          final target = p.normalize(await staging.resolveSymbolicLinks());
          if (p.equals(p.dirname(target), root) &&
              p.basename(target).startsWith('.install-')) {
            await staging.delete(recursive: true);
          }
        } on FileSystemException {
          // Preserve the download or extraction error if cleanup also fails.
        }
      }
    }
  }

  Future<void> _download(
    CopilotArchive asset,
    File archive,
    void Function(double) onProgress,
  ) async {
    final client = _makeClient();
    const timeout = Duration(seconds: 45);
    var url = Uri.https(
      'github.com',
      '/github/copilot-cli/releases/download/v$version/${asset.name}',
    );
    try {
      for (var redirects = 0; redirects < 5; redirects++) {
        final request = http.Request('GET', url)
          ..followRedirects = false
          ..headers['Accept-Encoding'] = 'identity';
        final response = await client.send(request).timeout(timeout);
        if (const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
          final location = response.headers['location'];
          if (location == null) break;
          url = url.resolve(location);
          if (url.scheme != 'https' ||
              url.port != 443 ||
              url.userInfo.isNotEmpty ||
              !const {
                'github.com',
                'release-assets.githubusercontent.com',
                'objects.githubusercontent.com',
              }.contains(url.host)) {
            break;
          }
          await response.stream.drain<void>().timeout(timeout);
          continue;
        }
        if (response.statusCode != HttpStatus.ok) break;
        final length = response.contentLength;
        if (length != null && length != asset.size) break;
        var bytes = 0;
        var reportedPercent = 0;
        final output = archive.openWrite();
        try {
          await output.addStream(
            response.stream.timeout(timeout).map((chunk) {
              bytes += chunk.length;
              if (bytes > asset.size) {
                throw const CopilotInstallException(
                  'Copilot CLI 다운로드 크기가 올바르지 않습니다.',
                );
              }
              final percent = 90 * bytes ~/ asset.size;
              if (percent > reportedPercent) {
                reportedPercent = percent;
                onProgress(percent / 100);
              }
              return chunk;
            }),
          );
        } finally {
          await output.close();
        }
        if (bytes == asset.size) return;
        break;
      }
      throw const CopilotInstallException(
        '공식 Copilot CLI 설치 파일을 내려받지 못했습니다. 잠시 후 다시 시도해 주세요.',
      );
    } on TimeoutException {
      throw const CopilotInstallException('Copilot CLI 다운로드 시간이 초과되었습니다.');
    } on http.ClientException {
      throw const CopilotInstallException(
        'GitHub에 연결하지 못했습니다. 네트워크 연결을 확인해 주세요.',
      );
    } on SocketException {
      throw const CopilotInstallException(
        'GitHub에 연결하지 못했습니다. 네트워크 연결을 확인해 주세요.',
      );
    } finally {
      client.close();
    }
  }

  static Future<void> _extractExecutable(File archive, File executable) async {
    final windowsRoot = Platform.environment['SystemRoot'];
    final tar = Platform.isWindows
        ? windowsRoot == null
              ? null
              : p.join(windowsRoot, 'System32', 'tar.exe')
        : '/usr/bin/tar';
    if (tar == null || !p.isAbsolute(tar) || !await File(tar).exists()) {
      throw const CopilotInstallException(
        'Copilot CLI 압축을 풀려면 시스템 tar가 필요합니다.',
      );
    }
    final name = p.basename(executable.path);
    final list = await Process.run(tar, ['-tf', archive.path]);
    final members = (list.stdout as String).split(RegExp(r'\r?\n'));
    final candidates = members.where(
      (item) => item == name || item == './$name',
    );
    if (list.exitCode != 0 || candidates.length != 1) {
      throw const CopilotInstallException(
        'Copilot CLI 설치 파일의 구성 형식이 올바르지 않습니다.',
      );
    }

    final process = await Process.start(tar, [
      '-xOf',
      archive.path,
      candidates.single,
    ]);
    unawaited(process.stdin.close());
    final output = executable.openWrite();
    try {
      final (code, _, _) = await (
        process.exitCode,
        process.stdout.pipe(output),
        process.stderr.drain<void>(),
      ).wait;
      if (code != 0) {
        throw const CopilotInstallException('Copilot CLI 압축을 풀지 못했습니다.');
      }
    } on ParallelWaitError {
      process.kill();
      throw const CopilotInstallException('Copilot CLI 실행 파일을 저장하지 못했습니다.');
    }
    if (!Platform.isWindows) {
      final chmod = await Process.run('/bin/chmod', ['700', executable.path]);
      if (chmod.exitCode != 0) {
        throw const CopilotInstallException('Copilot CLI 실행 권한을 설정하지 못했습니다.');
      }
    }
  }
}
