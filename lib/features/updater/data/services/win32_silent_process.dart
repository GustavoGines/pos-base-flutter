import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

// ── Constantes ABI Win32 (Windows 10 / 11 x64) ──────────────────────────
const int _kInvalidHandleValue = -1;
const int _kTrue = 1;
const int _kTokenQuery = 0x0008;
const int _kTokenElevationClass = 20;
const int _kGenericRead = 0x80000000;
const int _kGenericWrite = 0x40000000;
const int _kFileShareRead = 0x00000001;
const int _kFileShareWrite = 0x00000002;
const int _kCreateAlways = 2;
const int _kOpenExisting = 3;
const int _kFileAttributeNormal = 0x00000080;
const int _kFileAttributeTemporary = 0x00000100;
const int _kStartfUseShowWindow = 0x00000001;
const int _kStartfUseStdHandles = 0x00000100;
const int _kSwHide = 0;
const int _kCreateUnicodeEnvironment = 0x00000400;
const int _kCreateNoWindow = 0x08000000;
const int _kWaitObject0 = 0x00000000;
const int _kSeeMaskNoCloseProcess = 0x00000040;

// ── Estructuras FFI nativas Win32 ───────────────────────────────────────
final class _SecurityAttributes extends Struct {
  @Uint32()
  external int nLength;

  external Pointer<Void> lpSecurityDescriptor;

  @Int32()
  external int bInheritHandle;
}

final class _StartupInfoW extends Struct {
  @Uint32()
  external int cb;

  external Pointer<Utf16> lpReserved;
  external Pointer<Utf16> lpDesktop;
  external Pointer<Utf16> lpTitle;

  @Uint32()
  external int dwX;

  @Uint32()
  external int dwY;

  @Uint32()
  external int dwXSize;

  @Uint32()
  external int dwYSize;

  @Uint32()
  external int dwXCountChars;

  @Uint32()
  external int dwYCountChars;

  @Uint32()
  external int dwFillAttribute;

  @Uint32()
  external int dwFlags;

  @Uint16()
  external int wShowWindow;

  @Uint16()
  external int cbReserved2;

  external Pointer<Uint8> lpReserved2;

  @IntPtr()
  external int hStdInput;

  @IntPtr()
  external int hStdOutput;

  @IntPtr()
  external int hStdError;
}

final class _ProcessInformation extends Struct {
  @IntPtr()
  external int hProcess;

  @IntPtr()
  external int hThread;

  @Uint32()
  external int dwProcessId;

  @Uint32()
  external int dwThreadId;
}

final class _ShellExecuteInfoW extends Struct {
  @Uint32()
  external int cbSize;

  @Uint32()
  external int fMask;

  @IntPtr()
  external int hwnd;

  external Pointer<Utf16> lpVerb;
  external Pointer<Utf16> lpFile;
  external Pointer<Utf16> lpParameters;
  external Pointer<Utf16> lpDirectory;

  @Int32()
  external int nShow;

  @IntPtr()
  external int hInstApp;

  external Pointer<Void> lpIDList;
  external Pointer<Utf16> lpClass;

  @IntPtr()
  external int hkeyClass;

  @Uint32()
  external int dwHotKey;

  @IntPtr()
  external int hIconOrMonitor;

  @IntPtr()
  external int hProcess;
}

final class _TokenElevation extends Struct {
  @Uint32()
  external int tokenIsElevated;
}

// ── Bindings perezosos de DLLs del sistema (solo en Windows) ────────────
class _Win32Bindings {
  static _Win32Bindings? _instance;
  static _Win32Bindings get instance => _instance ??= _Win32Bindings._();

  final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');
  final DynamicLibrary _shell32 = DynamicLibrary.open('shell32.dll');
  final DynamicLibrary _advapi32 = DynamicLibrary.open('advapi32.dll');

  late final int Function() getCurrentProcess = _kernel32
      .lookupFunction<IntPtr Function(), int Function()>('GetCurrentProcess');

  late final int Function() getLastError = _kernel32
      .lookupFunction<Uint32 Function(), int Function()>('GetLastError');

  late final int Function(int hObject) closeHandle = _kernel32
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');

  late final int Function(
    Pointer<Utf16> lpFileName,
    int dwDesiredAccess,
    int dwShareMode,
    Pointer<_SecurityAttributes> lpSecurityAttributes,
    int dwCreationDisposition,
    int dwFlagsAndAttributes,
    int hTemplateFile,
  ) createFileW = _kernel32.lookupFunction<
      IntPtr Function(
        Pointer<Utf16>,
        Uint32,
        Uint32,
        Pointer<_SecurityAttributes>,
        Uint32,
        Uint32,
        IntPtr,
      ),
      int Function(
        Pointer<Utf16>,
        int,
        int,
        Pointer<_SecurityAttributes>,
        int,
        int,
        int,
      )>('CreateFileW');

  late final int Function(
    Pointer<Utf16> lpApplicationName,
    Pointer<Utf16> lpCommandLine,
    Pointer<_SecurityAttributes> lpProcessAttributes,
    Pointer<_SecurityAttributes> lpThreadAttributes,
    int bInheritHandles,
    int dwCreationFlags,
    Pointer<Void> lpEnvironment,
    Pointer<Utf16> lpCurrentDirectory,
    Pointer<_StartupInfoW> lpStartupInfo,
    Pointer<_ProcessInformation> lpProcessInformation,
  ) createProcessW = _kernel32.lookupFunction<
      Int32 Function(
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<_SecurityAttributes>,
        Pointer<_SecurityAttributes>,
        Int32,
        Uint32,
        Pointer<Void>,
        Pointer<Utf16>,
        Pointer<_StartupInfoW>,
        Pointer<_ProcessInformation>,
      ),
      int Function(
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<_SecurityAttributes>,
        Pointer<_SecurityAttributes>,
        int,
        int,
        Pointer<Void>,
        Pointer<Utf16>,
        Pointer<_StartupInfoW>,
        Pointer<_ProcessInformation>,
      )>('CreateProcessW');

  late final int Function(int hHandle, int dwMilliseconds) waitForSingleObject =
      _kernel32.lookupFunction<Uint32 Function(IntPtr, Uint32),
          int Function(int, int)>('WaitForSingleObject');

  late final int Function(int hProcess, Pointer<Uint32> lpExitCode)
      getExitCodeProcess = _kernel32.lookupFunction<
          Int32 Function(IntPtr, Pointer<Uint32>),
          int Function(int, Pointer<Uint32>)>('GetExitCodeProcess');

  late final int Function(int hProcess, int uExitCode) terminateProcess =
      _kernel32.lookupFunction<Int32 Function(IntPtr, Uint32),
          int Function(int, int)>('TerminateProcess');

  late final int Function(Pointer<_ShellExecuteInfoW> pExecInfo)
      shellExecuteExW = _shell32.lookupFunction<
          Int32 Function(Pointer<_ShellExecuteInfoW>),
          int Function(Pointer<_ShellExecuteInfoW>)>('ShellExecuteExW');

  late final int Function(
    int processHandle,
    int desiredAccess,
    Pointer<IntPtr> tokenHandle,
  ) openProcessToken = _advapi32.lookupFunction<
      Int32 Function(IntPtr, Uint32, Pointer<IntPtr>),
      int Function(int, int, Pointer<IntPtr>)>('OpenProcessToken');

  late final int Function(
    int tokenHandle,
    int tokenInformationClass,
    Pointer<Void> tokenInformation,
    int tokenInformationLength,
    Pointer<Uint32> returnLength,
  ) getTokenInformation = _advapi32.lookupFunction<
      Int32 Function(
        IntPtr,
        Uint32,
        Pointer<Void>,
        Uint32,
        Pointer<Uint32>,
      ),
      int Function(
        int,
        int,
        Pointer<Void>,
        int,
        Pointer<Uint32>,
      )>('GetTokenInformation');

  _Win32Bindings._();
}

/// Resultado de ejecutar un proceso nativo oculto sin ventana de consola.
class SilentProcessResult {
  final int exitCode;
  final String stdout;
  final String stderr;
  final int? win32ErrorCode;

  const SilentProcessResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    this.win32ErrorCode,
  });
}

/// Resultado de lanzar un ejecutable elevado vía `ShellExecuteExW` (`runas`).
class ElevatedLaunchResult {
  final bool launched;
  final bool uacCancelled;
  final int win32ErrorCode;
  final int? exitCode;

  const ElevatedLaunchResult({
    required this.launched,
    this.uacCancelled = false,
    this.win32ErrorCode = 0,
    this.exitCode,
  });
}

/// Ejecutor nativo Win32 FFI (`CreateProcessW` con `CREATE_NO_WINDOW` y `ShellExecuteExW`)
/// que elimina por completo el uso de scripts `.ps1` y `powershell.exe`, garantizando
/// cero parpadeo de consolas negras CMD y cero falsos positivos de heurísticas de scripts.
class Win32SilentProcess {
  static const int kErrorCancelled =
      1223; // ERROR_CANCELLED (usuario pulsó "No" en UAC)

  /// Verifica mediante `OpenProcessToken` + `GetTokenInformation(TokenElevation)` si el
  /// proceso actual (`Sistema_POS.exe`) ya corre con token elevado de Administrador.
  static bool isCurrentProcessElevated() {
    if (!Platform.isWindows) return false;
    final win32 = _Win32Bindings.instance;
    final tokenHandle = calloc<IntPtr>();
    final elevation = calloc<_TokenElevation>();
    final returnLength = calloc<Uint32>();
    try {
      final opened = win32.openProcessToken(
        win32.getCurrentProcess(),
        _kTokenQuery,
        tokenHandle,
      );
      if (opened == 0) return false;
      try {
        final ok = win32.getTokenInformation(
          tokenHandle.value,
          _kTokenElevationClass,
          elevation.cast<Void>(),
          sizeOf<_TokenElevation>(),
          returnLength,
        );
        if (ok == 0) return false;
        return elevation.ref.tokenIsElevated != 0;
      } finally {
        win32.closeHandle(tokenHandle.value);
      }
    } catch (_) {
      return false;
    } finally {
      calloc.free(tokenHandle);
      calloc.free(elevation);
      calloc.free(returnLength);
    }
  }

  /// Construye una línea de comandos compatible con las reglas `CommandLineToArgvW` de Windows C/C++.
  static String buildWindowsCommandLine(
    String executable,
    List<String> arguments,
  ) {
    final parts = <String>[
      _quoteWindowsArg(executable),
      ...arguments.map(_quoteWindowsArg),
    ];
    return parts.join(' ');
  }

  static String _quoteWindowsArg(String arg) {
    if (arg.isEmpty) return '""';
    final needsQuotes =
        arg.contains(' ') || arg.contains('\t') || arg.contains('"');
    if (!needsQuotes) return arg;

    final sb = StringBuffer('"');
    int backslashes = 0;
    for (int i = 0; i < arg.length; i++) {
      final ch = arg[i];
      if (ch == '\\') {
        backslashes++;
      } else if (ch == '"') {
        sb.write('\\' * (backslashes * 2 + 1));
        sb.write('"');
        backslashes = 0;
      } else {
        if (backslashes > 0) {
          sb.write('\\' * backslashes);
          backslashes = 0;
        }
        sb.write(ch);
      }
    }
    if (backslashes > 0) {
      sb.write('\\' * (backslashes * 2));
    }
    sb.write('"');
    return sb.toString();
  }

  /// Crea un bloque de entorno UTF-16 terminado en doble NUL (`key=value\0...\0\0`).
  static Pointer<Uint16> _createUnicodeEnvironmentBlock(
    Map<String, String> mergedEnv,
  ) {
    final sortedKeys = mergedEnv.keys.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    final units = <int>[];
    for (final k in sortedKeys) {
      if (k.isEmpty) continue;
      final entry = '$k=${mergedEnv[k] ?? ''}';
      units.addAll(entry.codeUnits);
      units.add(0);
    }
    units.add(0);
    final ptr = calloc<Uint16>(units.length);
    for (int i = 0; i < units.length; i++) {
      ptr[i] = units[i];
    }
    return ptr;
  }

  /// Ejecuta un proceso hijo oculto (`CREATE_NO_WINDOW | SW_HIDE`) capturando `stdout` y `stderr`
  /// en archivos temporales heredables para evitar bloqueos de buffers de pipes y sin congelar el UI isolate.
  static Future<SilentProcessResult> runHidden(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration timeout = const Duration(minutes: 10),
  }) async {
    if (!Platform.isWindows) {
      final r = await Process.run(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
      ).timeout(timeout);
      return SilentProcessResult(
        exitCode: r.exitCode,
        stdout: r.stdout.toString(),
        stderr: r.stderr.toString(),
      );
    }

    final win32 = _Win32Bindings.instance;
    final stamp =
        '${DateTime.now().microsecondsSinceEpoch}_${pid}_${arguments.hashCode.abs()}';
    final tempDir = Directory.systemTemp.path;
    final outPath = p.join(tempDir, '_c4u_out_$stamp.tmp');
    final errPath = p.join(tempDir, '_c4u_err_$stamp.tmp');

    final secAttr = calloc<_SecurityAttributes>();
    secAttr.ref.nLength = sizeOf<_SecurityAttributes>();
    secAttr.ref.lpSecurityDescriptor = nullptr;
    secAttr.ref.bInheritHandle = _kTrue;

    final outPathPtr = outPath.toNativeUtf16();
    final errPathPtr = errPath.toNativeUtf16();
    final nulPathPtr = 'NUL'.toNativeUtf16();
    final cmdLineStr = buildWindowsCommandLine(executable, arguments);
    // CreateProcessW puede modificar el buffer lpCommandLine in-place -> copia mutable amplia
    final cmdLinePtr = calloc<Uint16>(cmdLineStr.length + 2);
    for (int i = 0; i < cmdLineStr.length; i++) {
      cmdLinePtr[i] = cmdLineStr.codeUnitAt(i);
    }
    cmdLinePtr[cmdLineStr.length] = 0;

    final Pointer<Utf16> workDirPtr =
        (workingDirectory != null && workingDirectory.trim().isNotEmpty)
            ? workingDirectory.toNativeUtf16()
            : nullptr;

    Pointer<Uint16> envBlockPtr = nullptr;
    if (environment != null && environment.isNotEmpty) {
      final merged = <String, String>{
        ...Platform.environment,
        ...environment,
      };
      envBlockPtr = _createUnicodeEnvironmentBlock(merged);
    }

    final startupInfo = calloc<_StartupInfoW>();
    final procInfo = calloc<_ProcessInformation>();
    int hOut = _kInvalidHandleValue;
    int hErr = _kInvalidHandleValue;
    int hIn = _kInvalidHandleValue;

    try {
      hOut = win32.createFileW(
        outPathPtr,
        _kGenericWrite,
        _kFileShareRead | _kFileShareWrite,
        secAttr,
        _kCreateAlways,
        _kFileAttributeTemporary,
        0,
      );
      hErr = win32.createFileW(
        errPathPtr,
        _kGenericWrite,
        _kFileShareRead | _kFileShareWrite,
        secAttr,
        _kCreateAlways,
        _kFileAttributeTemporary,
        0,
      );
      hIn = win32.createFileW(
        nulPathPtr,
        _kGenericRead,
        _kFileShareRead | _kFileShareWrite,
        secAttr,
        _kOpenExisting,
        _kFileAttributeNormal,
        0,
      );

      startupInfo.ref.cb = sizeOf<_StartupInfoW>();
      startupInfo.ref.dwFlags =
          _kStartfUseShowWindow | _kStartfUseStdHandles;
      startupInfo.ref.wShowWindow = _kSwHide;
      startupInfo.ref.hStdOutput =
          hOut != _kInvalidHandleValue ? hOut : 0;
      startupInfo.ref.hStdError =
          hErr != _kInvalidHandleValue ? hErr : 0;
      startupInfo.ref.hStdInput =
          hIn != _kInvalidHandleValue ? hIn : 0;

      final int flags = _kCreateNoWindow |
          (envBlockPtr != nullptr ? _kCreateUnicodeEnvironment : 0);

      final created = win32.createProcessW(
        nullptr,
        cmdLinePtr.cast<Utf16>(),
        nullptr,
        nullptr,
        _kTrue,
        flags,
        envBlockPtr != nullptr ? envBlockPtr.cast<Void>() : nullptr,
        workDirPtr,
        startupInfo,
        procInfo,
      );

      if (hOut != _kInvalidHandleValue) {
        win32.closeHandle(hOut);
        hOut = _kInvalidHandleValue;
      }
      if (hErr != _kInvalidHandleValue) {
        win32.closeHandle(hErr);
        hErr = _kInvalidHandleValue;
      }
      if (hIn != _kInvalidHandleValue) {
        win32.closeHandle(hIn);
        hIn = _kInvalidHandleValue;
      }

      if (created == 0) {
        final errCode = win32.getLastError();
        return SilentProcessResult(
          exitCode: -1,
          stdout: '',
          stderr:
              'CreateProcessW falló (Win32 code=$errCode) para $executable',
          win32ErrorCode: errCode,
        );
      }

      final int hProcess = procInfo.ref.hProcess;
      final int hThread = procInfo.ref.hThread;
      win32.closeHandle(hThread);

      final deadline = DateTime.now().add(timeout);
      bool timedOut = false;
      while (true) {
        final waitRes = win32.waitForSingleObject(hProcess, 0);
        if (waitRes == _kWaitObject0) {
          break;
        }
        if (DateTime.now().isAfter(deadline)) {
          timedOut = true;
          win32.terminateProcess(hProcess, 124);
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 35));
      }

      final exitCodePtr = calloc<Uint32>();
      int exitCode = -1;
      try {
        if (win32.getExitCodeProcess(hProcess, exitCodePtr) != 0) {
          exitCode = exitCodePtr.value;
        }
      } finally {
        calloc.free(exitCodePtr);
        win32.closeHandle(hProcess);
      }

      String stdoutText = '';
      String stderrText = '';
      try {
        final outFile = File(outPath);
        if (outFile.existsSync()) {
          stdoutText =
              utf8.decode(outFile.readAsBytesSync(), allowMalformed: true);
        }
      } catch (_) {}
      try {
        final errFile = File(errPath);
        if (errFile.existsSync()) {
          stderrText =
              utf8.decode(errFile.readAsBytesSync(), allowMalformed: true);
        }
      } catch (_) {}

      if (timedOut) {
        stderrText =
            '$stderrText\nProceso excedió timeout (${timeout.inSeconds}s).'
                .trim();
      }

      return SilentProcessResult(
        exitCode: exitCode,
        stdout: stdoutText,
        stderr: stderrText,
      );
    } finally {
      if (hOut != _kInvalidHandleValue) win32.closeHandle(hOut);
      if (hErr != _kInvalidHandleValue) win32.closeHandle(hErr);
      if (hIn != _kInvalidHandleValue) win32.closeHandle(hIn);
      calloc.free(secAttr);
      calloc.free(outPathPtr);
      calloc.free(errPathPtr);
      calloc.free(nulPathPtr);
      calloc.free(cmdLinePtr);
      if (workDirPtr != nullptr) calloc.free(workDirPtr);
      if (envBlockPtr != nullptr) calloc.free(envBlockPtr);
      calloc.free(startupInfo);
      calloc.free(procInfo);
      for (final tmp in [outPath, errPath]) {
        try {
          final f = File(tmp);
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
    }
  }

  /// Ejecuta `ShellExecuteExW` (`lpVerb = "runas"`) en un `Isolate.run` auxiliar para no bloquear
  /// la animación de Flutter mientras Windows muestra el cuadro modal de consentimiento UAC.
  /// - Si [waitForExit] es `false` (ej. Fase 1 lanzando `updater.exe` WIN32 GUI), retorna apenas
  ///   el proceso elevado arranca.
  /// - Si [waitForExit] es `true` (ej. helper puntual de `cmd.exe /c schtasks ...` con `SW_HIDE`),
  ///   espera a `WaitForSingleObject` y devuelve `exitCode`.
  static Future<ElevatedLaunchResult> runElevated({
    required String executable,
    required String parameters,
    String? workingDirectory,
    int showCmd = _kSwHide,
    bool waitForExit = false,
    int timeoutMs = 120000,
  }) async {
    if (!Platform.isWindows) {
      return const ElevatedLaunchResult(
        launched: false,
        uacCancelled: false,
        win32ErrorCode: -1,
      );
    }

    return Isolate.run(() {
      final win32 = _Win32Bindings.instance;
      final execInfo = calloc<_ShellExecuteInfoW>();
      final verbPtr = 'runas'.toNativeUtf16();
      final filePtr = executable.toNativeUtf16();
      final paramsPtr = parameters.toNativeUtf16();
      final dirPtr =
          (workingDirectory != null && workingDirectory.trim().isNotEmpty)
              ? workingDirectory.toNativeUtf16()
              : nullptr;

      try {
        execInfo.ref.cbSize = sizeOf<_ShellExecuteInfoW>();
        execInfo.ref.fMask = waitForExit ? _kSeeMaskNoCloseProcess : 0;
        execInfo.ref.hwnd = 0;
        execInfo.ref.lpVerb = verbPtr;
        execInfo.ref.lpFile = filePtr;
        execInfo.ref.lpParameters = paramsPtr;
        execInfo.ref.lpDirectory = dirPtr;
        execInfo.ref.nShow = showCmd;

        final ok = win32.shellExecuteExW(execInfo);
        if (ok == 0) {
          final err = win32.getLastError();
          return ElevatedLaunchResult(
            launched: false,
            uacCancelled: err == kErrorCancelled,
            win32ErrorCode: err,
          );
        }

        int? exitCode;
        if (waitForExit && execInfo.ref.hProcess != 0) {
          final hProc = execInfo.ref.hProcess;
          win32.waitForSingleObject(hProc, timeoutMs);
          final codePtr = calloc<Uint32>();
          try {
            if (win32.getExitCodeProcess(hProc, codePtr) != 0) {
              exitCode = codePtr.value;
            }
          } finally {
            calloc.free(codePtr);
            win32.closeHandle(hProc);
          }
        }

        return ElevatedLaunchResult(
          launched: true,
          uacCancelled: false,
          win32ErrorCode: 0,
          exitCode: exitCode,
        );
      } finally {
        calloc.free(verbPtr);
        calloc.free(filePtr);
        calloc.free(paramsPtr);
        if (dirPtr != nullptr) calloc.free(dirPtr);
        calloc.free(execInfo);
      }
    });
  }
}
