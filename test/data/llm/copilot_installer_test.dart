import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:peachtalk/data/llm/copilot_installer.dart';

void main() {
  late Directory root;
  final archiveBytes = utf8.encode('mock archive');
  final digest = sha256.convert(archiveBytes).toString();

  setUp(() async {
    root = await Directory.systemTemp.createTemp('peachtalk-copilot-test-');
  });

  tearDown(() async {
    final target = p.normalize(root.absolute.path);
    final parent = p.normalize(Directory.systemTemp.absolute.path);
    if (p.dirname(target) == parent &&
        p.basename(target).startsWith('peachtalk-copilot-test-')) {
      await root.delete(recursive: true);
    }
  });

  CopilotInstaller installer({
    Abi abi = Abi.windowsX64,
    String? hash,
    required Future<http.Response> Function(http.Request) respond,
    required CopilotExtractor extract,
  }) => CopilotInstaller.forTesting(
    installRoot: root,
    abi: abi,
    makeClient: () => MockClient(respond),
    archive: (
      name: 'copilot-fixture.zip',
      hash: hash ?? digest,
      size: archiveBytes.length,
    ),
    extract: extract,
  );

  test('verifies the file, follows a GitHub redirect and reuses the install', () async {
    var requests = 0;
    var extractions = 0;
    final rates = <double>[];
    final subject = installer(
      respond: (request) async {
        requests++;
        expect(request.followRedirects, isFalse);
        if (requests == 1) {
          expect(request.url.host, 'github.com');
          expect(
            request.url.path,
            '/github/copilot-cli/releases/download/v${CopilotInstaller.version}/copilot-fixture.zip',
          );
          return http.Response(
            '',
            302,
            headers: {
              'location':
                  'https://release-assets.githubusercontent.com/copilot.zip',
            },
          );
        }
        expect(request.url.host, 'release-assets.githubusercontent.com');
        return http.Response.bytes(archiveBytes, HttpStatus.ok);
      },
      extract: (archive, executable) async {
        extractions++;
        expect(await archive.readAsBytes(), archiveBytes);
        await executable.writeAsString('mock executable');
      },
    );

    expect(await subject.findInstalled(), isNull);
    final exe = await subject.install(onProgress: rates.add);
    expect(
      exe,
      p.join(
        root.absolute.path,
        'copilot',
        CopilotInstaller.version,
        Abi.windowsX64.toString(),
        'copilot.exe',
      ),
    );
    expect(await subject.findInstalled(), exe);
    expect(await subject.install(onProgress: rates.add), exe);
    expect(requests, 2);
    expect(extractions, 1);
    expect(rates.first, 0);
    expect(rates.last, 1);
    expect(rates, orderedEquals(rates.toList()..sort()));
    expect(await Directory(p.dirname(exe)).list().toList(), hasLength(1));
  });

  test(
    'rejects a wrong SHA-256 before extraction and removes the staging folder',
    () async {
      final subject = installer(
        hash: 'wrong',
        respond: (_) async => http.Response.bytes(archiveBytes, HttpStatus.ok),
        extract: (_, _) async =>
            fail('Unverified downloads must not be extracted.'),
      );

      await expectLater(
        subject.install(onProgress: (_) {}),
        throwsA(
          isA<CopilotInstallException>().having(
            (error) => error.message,
            'message',
            contains('SHA-256'),
          ),
        ),
      );
      expect(await subject.findInstalled(), isNull);
      expect(
        await Directory(p.join(root.path, 'copilot', CopilotInstaller.version))
            .list()
            .toList(),
        isEmpty,
      );
    },
  );

  test('rejects redirects outside GitHub', () async {
    var requests = 0;
    final subject = installer(
      respond: (_) async {
        requests++;
        return http.Response(
          '',
          302,
          headers: {'location': 'https://example.com/copilot.zip'},
        );
      },
      extract: (_, _) async =>
          fail('Unverified downloads must not be extracted.'),
    );
    await expectLater(
      subject.install(onProgress: (_) {}),
      throwsA(isA<CopilotInstallException>()),
    );
    expect(requests, 1);
  });
}
