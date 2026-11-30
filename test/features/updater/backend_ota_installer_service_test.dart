import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_desktop/features/updater/data/services/backend_ota_installer_service.dart';
import 'package:frontend_desktop/features/updater/data/services/update_service.dart';
import 'package:frontend_desktop/features/updater/data/services/win32_silent_process.dart';
import 'package:path/path.dart' as p;

Uint8List _buildTestBackendZip({
  required String version,
  required Map<String, String> files,
  String channel = 'beta',
  String scope = 'full',
  String vendorHash = 'vendor-sha256-v227',
}) {
  final archive = Archive();
  final allEntries = <String, String>{
    ...files,
    'public/version.txt': '$version\n',
  };

  for (final entry in allEntries.entries) {
    final bytes = utf8.encode(entry.value);
    archive.addFile(ArchiveFile(entry.key, bytes.length, bytes));
  }

  final manifestJson = jsonEncode({
    'version': version,
    'component': 'backend',
    'scope': scope,
    'channel': channel,
    'vendor_hash': vendorHash,
    'files': allEntries.keys.toList(),
  });
  final manifestBytes = utf8.encode(manifestJson);
  archive.addFile(
    ArchiveFile('ota_manifest.json', manifestBytes.length, manifestBytes),
  );

  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

void main() {
  group('Formateo seguro de versiones (anti-bug vanterior)', () {
    test('nunca antepone "v" a valores no numéricos, vacíos o 0.0.0', () {
      for (final invalid in <String?>[
        null,
        '',
        '   ',
        '0.0.0',
        'v0.0.0',
        'anterior',
        'versión anterior',
        'desconocida',
      ]) {
        expect(UpdateService.isNumericVersion(invalid), isFalse);
        final tag = UpdateService.formatVersionTag(invalid);
        expect(tag, equals('versión anterior'));
        expect(tag.toLowerCase(), isNot(contains('vanterior')));

        final badge = UpdateService.formatServerBadgeLabel(invalid);
        expect(badge, equals('SERVIDOR DESFASADO'));
        expect(badge.toLowerCase(), isNot(contains('vanterior')));
      }
    });

    test('formatea versiones semver reales con prefijo único "v"', () {
      expect(UpdateService.isNumericVersion('1.8.5'), isTrue);
      expect(UpdateService.isNumericVersion('v2.2.7'), isTrue);
      expect(UpdateService.formatVersionTag('1.8.5'), equals('v1.8.5'));
      expect(UpdateService.formatVersionTag('v2.2.7'), equals('v2.2.7'));
      expect(
        UpdateService.formatServerBadgeLabel('1.8.5'),
        equals('SERVIDOR v1.8.5'),
      );
    });
  });

  group('Win32SilentProcess.buildWindowsCommandLine', () {
    test('escapa rutas con espacios, barras finales y comillas internas', () {
      final cmd = Win32SilentProcess.buildWindowsCommandLine(
        r'C:\Program Files\Sistema POS\updater.exe',
        <String>[
          '--component=frontend',
          r'--target-dir=C:\Program Files\Sistema POS\',
          'valor "con" comillas',
          '',
        ],
      );
      expect(
        cmd,
        contains(r'"C:\Program Files\Sistema POS\updater.exe"'),
      );
      expect(
        cmd,
        contains(r'"--target-dir=C:\Program Files\Sistema POS\\"'),
      );
      expect(cmd, contains(r'"valor \"con\" comillas"'));
      expect(cmd.endsWith('""'), isTrue);
    });

    test(
      'ejecuta procesos reales en Windows mediante CreateProcessW (CREATE_NO_WINDOW) capturando stdout',
      () async {
        if (!Platform.isWindows) return;
        final res = await Win32SilentProcess.runHidden(
          r'C:\Windows\System32\cmd.exe',
          <String>['/d', '/c', 'echo CAJA4U_FFI_OK'],
          environment: const <String, String>{'CAJA4U_TEST_ENV': '1'},
        );
        expect(res.exitCode, equals(0));
        expect(res.stdout, contains('CAJA4U_FFI_OK'));
        expect(Win32SilentProcess.isCurrentProcessElevated(), isA<bool>());
      },
    );
  });

  group('BackendOtaInstallerService (Fase 2 interna sin updater.exe ni .ps1)', () {
    late Directory tempRoot;
    late Directory backendDir;
    late Directory installDir;
    late Directory progDataDir;

    setUp(() {
      tempRoot = Directory.systemTemp.createTempSync('caja4u_ota_v227_test_');
      backendDir = Directory(p.join(tempRoot.path, 'pos-backend'))
        ..createSync(recursive: true);
      installDir = Directory(p.join(tempRoot.path, 'Sistema POS'))
        ..createSync(recursive: true);
      progDataDir = Directory(p.join(tempRoot.path, 'ProgramData'))
        ..createSync(recursive: true);

      Directory(p.join(backendDir.path, 'public')).createSync(recursive: true);
      Directory(p.join(backendDir.path, 'bootstrap', 'cache'))
          .createSync(recursive: true);
      Directory(p.join(backendDir.path, 'storage', 'framework'))
          .createSync(recursive: true);
      Directory(p.join(backendDir.path, 'app')).createSync(recursive: true);

      File(p.join(backendDir.path, 'public', 'version.txt'))
          .writeAsStringSync('1.8.5\n');
      File(p.join(backendDir.path, 'artisan'))
          .writeAsStringSync('#!/usr/bin/env php\n<?php exit(0);\n');
      File(p.join(backendDir.path, '.env')).writeAsStringSync(
        'APP_NAME="Sistema POS"\n'
        'APP_KEY=base64:CLAVE_CLIENTE_INTACTA_12345\n'
        'DB_DATABASE=sistema_pos\n'
        'DB_USERNAME=root\n'
        'DB_PASSWORD=\n'
        'BROADCAST_CONNECTION=log\n'
        'QUEUE_CONNECTION=sync\n',
      );
      File(p.join(backendDir.path, 'bootstrap', 'cache', '.gitignore'))
          .writeAsStringSync('*\n!.gitignore\n');
      File(p.join(backendDir.path, 'bootstrap', 'cache', 'services.php'))
          .writeAsStringSync('<?php return ["Laravel\\\\Pail\\\\PailServiceProvider"];');
      File(p.join(backendDir.path, 'bootstrap', 'cache', 'packages.php'))
          .writeAsStringSync('<?php return ["laravel/pail" => []];');
      File(p.join(backendDir.path, 'bootstrap', 'cache', 'stale.tmp'))
          .writeAsStringSync('tmp');
      File(p.join(backendDir.path, 'storage', 'framework', 'ota_cache_stamp.txt'))
          .writeAsStringSync('old-stamp');
      File(p.join(backendDir.path, 'app', 'ObsoleteV185.php'))
          .writeAsStringSync('<?php // legacy');
      File(p.join(backendDir.path, 'app', 'UnchangedHelper.php'))
          .writeAsStringSync('<?php class UnchangedHelper {}');
      File(p.join(backendDir.path, '.ota_manifest.json')).writeAsStringSync(
        jsonEncode({
          'version': '1.8.5',
          'component': 'backend',
          'scope': 'full',
          'files': ['app/ObsoleteV185.php', 'app/UnchangedHelper.php'],
        }),
      );
      File(p.join(installDir.path, 'ota_pending.json'))
          .writeAsStringSync('{"component":"backend","version":"2.2.7"}');
    });

    tearDown(() {
      try {
        if (tempRoot.existsSync()) {
          tempRoot.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    test(
        'flujo atómico completo con token elevado (0 UAC extra): purga bootstrap/cache antes de artisan, sanea .env, tolera storage:link existente y reactiva tareas',
        () async {
      final zipPath = p.join(tempRoot.path, 'update_backend_v2.2.7.zip');
      File(zipPath).writeAsBytesSync(
        _buildTestBackendZip(
          version: '2.2.7',
          files: <String, String>{
            'artisan': '#!/usr/bin/env php\n<?php // guarded v2.2.7\n',
            'app/UnchangedHelper.php': '<?php class UnchangedHelper {}',
            'app/NewFeatureV227.php': '<?php class NewFeatureV227 {}',
            'vendor/composer/installed.json': '{"packages":[]}',
          },
        ),
      );

      final recordedCommands = <String>[];
      int elevatedCalls = 0;
      bool cacheWasPurgedBeforeFirstArtisanMigrateStep = false;

      final service = BackendOtaInstallerService(
        programDataDir: progDataDir.path,
        isProcessElevated: () => true,
        elevatedCmdRunner: (cmd, {workingDirectory}) async {
          elevatedCalls++;
          return const ElevatedLaunchResult(launched: true, exitCode: 0);
        },
        hiddenRunner: (
          exe,
          args, {
          workingDirectory,
          environment,
          timeout = const Duration(minutes: 5),
        }) async {
          final cmdKey = '${p.basename(exe).toLowerCase()} ${args.join(' ')}';
          recordedCommands.add(cmdKey);

          if (args.contains('optimize:clear')) {
            final servicesPhpExists = File(
              p.join(backendDir.path, 'bootstrap', 'cache', 'services.php'),
            ).existsSync();
            final packagesPhpExists = File(
              p.join(backendDir.path, 'bootstrap', 'cache', 'packages.php'),
            ).existsSync();
            final stampExists = File(
              p.join(
                backendDir.path,
                'storage',
                'framework',
                'ota_cache_stamp.txt',
              ),
            ).existsSync();
            cacheWasPurgedBeforeFirstArtisanMigrateStep =
                !servicesPhpExists && !packagesPhpExists && !stampExists;
          }

          if (p.basename(exe).toLowerCase() == 'mysqldump.exe') {
            final outArg =
                args.firstWhere((a) => a.startsWith('--result-file='));
            final dumpPath = outArg.substring('--result-file='.length);
            File(dumpPath).writeAsStringSync('-- SQL DUMP OK\n');
            return const SilentProcessResult(
              exitCode: 0,
              stdout: '',
              stderr: '',
            );
          }

          if (args.contains('storage:link')) {
            return const SilentProcessResult(
              exitCode: 1,
              stdout: 'The [public/storage] link already exists.',
              stderr: '',
            );
          }

          return const SilentProcessResult(
            exitCode: 0,
            stdout: 'OK',
            stderr: '',
          );
        },
      );

      final progressEvents = <double>[];
      final res = await service.installBackendUpdate(
        zipPath: zipPath,
        targetDir: backendDir.path,
        targetVersion: '2.2.7',
        installPathForCleanup: installDir.path,
        onProgress: ({
          required progress,
          required status,
          required recentLog,
        }) {
          progressEvents.add(progress);
        },
      );

      expect(res.success, isTrue, reason: res.fullLog);
      expect(res.uacCancelled, isFalse);
      expect(elevatedCalls, equals(0), reason: '0 UAC extra cuando ya viene elevado');
      expect(cacheWasPurgedBeforeFirstArtisanMigrateStep, isTrue);
      expect(
        File(p.join(backendDir.path, 'bootstrap', 'cache', '.gitignore'))
            .existsSync(),
        isTrue,
      );
      expect(progressEvents, isNotEmpty);

      // No debe ejecutar `artisan optimize` (que recrearía config.php estático)
      expect(
        recordedCommands.any((c) => RegExp(r'artisan\s+optimize$').hasMatch(c)),
        isFalse,
      );
      expect(
        recordedCommands.any((c) => c.contains('package:discover --ansi')),
        isTrue,
      );
      expect(
        recordedCommands.any((c) => c.contains('migrate --force')),
        isTrue,
      );

      // Archivo nuevo extraído, archivo obsoleto podado y public/version.txt en 2.2.7
      expect(
        File(p.join(backendDir.path, 'app', 'NewFeatureV227.php')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(backendDir.path, 'app', 'ObsoleteV185.php')).existsSync(),
        isFalse,
      );
      expect(
        File(p.join(backendDir.path, 'public', 'version.txt'))
            .readAsStringSync()
            .trim(),
        equals('2.2.7'),
      );

      // .env preserva APP_KEY y promueve Reverb + Queue database
      final envAfter = File(p.join(backendDir.path, '.env')).readAsStringSync();
      expect(envAfter, contains('APP_KEY=base64:CLAVE_CLIENTE_INTACTA_12345'));
      expect(envAfter, contains('BROADCAST_CONNECTION=reverb'));
      expect(envAfter, contains('QUEUE_CONNECTION=database'));

      // Manifiesto persistido con canal beta y vendor_hash leído del ZIP
      final savedManifest = jsonDecode(
        File(p.join(backendDir.path, 'ota_backend_manifest.json'))
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(savedManifest['version'], equals('2.2.7'));
      expect(savedManifest['channel'], equals('beta'));
      expect(savedManifest['vendor_hash'], equals('vendor-sha256-v227'));

      // ZIP temporal y ota_pending.json eliminados
      expect(File(zipPath).existsSync(), isFalse);
      expect(File(p.join(installDir.path, 'ota_pending.json')).existsSync(), isFalse);

      // Tareas BG reactivadas y lanzadas en bloque finally
      for (final t in BackendOtaInstallerService.kScheduledTasksStartOrder) {
        expect(
          recordedCommands.any((c) => c.contains('/Run /TN $t')),
          isTrue,
          reason: 'Faltó reactivar $t',
        );
      }
    });

    test(
        'sesión estándar sin elevar reporta uacCancelled=true (Win32 1223) solo cuando el usuario cancela UAC y conserva version.txt',
        () async {
      final zipPath = p.join(tempRoot.path, 'update_backend_v2.2.7.zip');
      File(zipPath).writeAsBytesSync(
        _buildTestBackendZip(
          version: '2.2.7',
          files: const {'app/NewFeatureV227.php': '<?php'},
        ),
      );

      final service = BackendOtaInstallerService(
        programDataDir: progDataDir.path,
        isProcessElevated: () => false,
        hiddenRunner: (
          exe,
          args, {
          workingDirectory,
          environment,
          timeout = const Duration(minutes: 5),
        }) async {
          if (exe == 'schtasks') {
            return const SilentProcessResult(
              exitCode: 1,
              stdout: '',
              stderr: 'ERROR: Acceso denegado.',
            );
          }
          return const SilentProcessResult(exitCode: 0, stdout: '', stderr: '');
        },
        elevatedCmdRunner: (cmd, {workingDirectory}) async {
          return const ElevatedLaunchResult(
            launched: false,
            uacCancelled: true,
            win32ErrorCode: Win32SilentProcess.kErrorCancelled,
          );
        },
      );

      final res = await service.installBackendUpdate(
        zipPath: zipPath,
        targetDir: backendDir.path,
        targetVersion: '2.2.7',
      );

      expect(res.success, isFalse);
      expect(res.uacCancelled, isTrue);
      expect(res.win32ErrorCode, equals(1223));
      expect(
        File(p.join(backendDir.path, 'public', 'version.txt'))
            .readAsStringSync()
            .trim(),
        equals('1.8.5'),
      );
    });

    test(
        'si migrate --force falla, NO actualiza public/version.txt y el bloque finally igual reactiva las 3 tareas programadas',
        () async {
      final zipPath = p.join(tempRoot.path, 'update_backend_v2.2.7.zip');
      File(zipPath).writeAsBytesSync(
        _buildTestBackendZip(
          version: '2.2.7',
          files: const {'app/NewFeatureV227.php': '<?php'},
        ),
      );

      final recordedCommands = <String>[];
      final service = BackendOtaInstallerService(
        programDataDir: progDataDir.path,
        isProcessElevated: () => true,
        hiddenRunner: (
          exe,
          args, {
          workingDirectory,
          environment,
          timeout = const Duration(minutes: 5),
        }) async {
          recordedCommands.add('$exe ${args.join(' ')}');
          if (args.contains('migrate')) {
            return const SilentProcessResult(
              exitCode: 1,
              stdout: '',
              stderr: 'SQLSTATE[42S22]: Column not found',
            );
          }
          return const SilentProcessResult(exitCode: 0, stdout: '', stderr: '');
        },
      );

      final res = await service.installBackendUpdate(
        zipPath: zipPath,
        targetDir: backendDir.path,
        targetVersion: '2.2.7',
      );

      expect(res.success, isFalse);
      expect(
        File(p.join(backendDir.path, 'public', 'version.txt'))
            .readAsStringSync()
            .trim(),
        equals('1.8.5'),
      );
      for (final t in BackendOtaInstallerService.kScheduledTasksStartOrder) {
        expect(
          recordedCommands.any((c) => c.contains('/Run /TN $t')),
          isTrue,
        );
      }
    });
  });
}
