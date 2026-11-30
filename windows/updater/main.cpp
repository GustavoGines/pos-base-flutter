#include <windows.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>

#include <algorithm>
#include <cctype>
#include <cstdint>
#include <cstdio>
#include <filesystem>
#include <string>
#include <vector>

#include "zip_reader.h"

namespace fs = std::filesystem;

namespace {

std::string WideToUtf8(const std::wstring& wstr) {
  if (wstr.empty()) return std::string();
  const int needed = ::WideCharToMultiByte(
      CP_UTF8, 0, wstr.data(), static_cast<int>(wstr.size()), nullptr, 0,
      nullptr, nullptr);
  if (needed <= 0) return std::string();
  std::string out(static_cast<size_t>(needed), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, wstr.data(), static_cast<int>(wstr.size()),
                        out.data(), needed, nullptr, nullptr);
  return out;
}

std::wstring Utf8ToWide(const std::string& str) {
  if (str.empty()) return std::wstring();
  int needed = ::MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, str.data(), static_cast<int>(str.size()),
      nullptr, 0);
  UINT codepage = CP_UTF8;
  DWORD flags = MB_ERR_INVALID_CHARS;
  if (needed <= 0) {
    codepage = CP_ACP;
    flags = 0;
    needed = ::MultiByteToWideChar(codepage, flags, str.data(),
                                   static_cast<int>(str.size()), nullptr, 0);
  }
  if (needed <= 0) return std::wstring();
  std::wstring out(static_cast<size_t>(needed), L'\0');
  ::MultiByteToWideChar(codepage, flags, str.data(),
                        static_cast<int>(str.size()), out.data(), needed);
  return out;
}

std::wstring TrimWide(const std::wstring& s) {
  size_t a = 0;
  while (a < s.size() && (s[a] == L' ' || s[a] == L'\t' || s[a] == L'\r' ||
                          s[a] == L'\n')) {
    ++a;
  }
  size_t b = s.size();
  while (b > a && (s[b - 1] == L' ' || s[b - 1] == L'\t' ||
                   s[b - 1] == L'\r' || s[b - 1] == L'\n')) {
    --b;
  }
  return s.substr(a, b - a);
}

std::string ToLowerAscii(std::string s) {
  for (char& ch : s) {
    if (ch >= 'A' && ch <= 'Z') {
      ch = static_cast<char>(ch - 'A' + 'a');
    }
  }
  return s;
}

class UpdaterLogger {
 public:
  explicit UpdaterLogger(const fs::path& target_dir) {
    log_path_ = target_dir / L"updater_log.txt";
    wchar_t prog_data[MAX_PATH] = {0};
    if (::GetEnvironmentVariableW(L"ProgramData", prog_data, MAX_PATH) > 0) {
      std::error_code ec;
      fs::path hist_dir = fs::path(prog_data) / L"Dev4U" / L"Caja4U" / L"logs";
      fs::create_directories(hist_dir, ec);
      history_path_ = hist_dir / L"updater_history.log";
    }
  }

  void WriteHeader(const std::string& component,
                   const std::string& version,
                   const std::wstring& zip_path,
                   const std::wstring& target_dir) {
    const std::string sep(60, '=');
    SYSTEMTIME st{};
    ::GetLocalTime(&st);
    char time_buf[64] = {0};
    std::snprintf(time_buf, sizeof(time_buf), "%04u-%02u-%02u %02u:%02u:%02u",
                  st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute,
                  st.wSecond);

    std::string hdr = sep + "\r\n" +
                      "Caja4U — Native Win32 Updater (C++17 MSVC)\r\n" +
                      "Fecha/Hora : " + time_buf + "\r\n" +
                      "Componente : " + component + "\r\n" +
                      "Versión    : " + version + "\r\n" +
                      "ZIP        : " + WideToUtf8(zip_path) + "\r\n" +
                      "Destino    : " + WideToUtf8(target_dir) + "\r\n" +
                      sep + "\r\n\r\n";
    WriteBytes(log_path_, hdr, false);
    if (!history_path_.empty()) {
      WriteBytes(history_path_, "\r\n" + hdr, true);
    }
  }

  void Info(const std::string& msg) { AppendLine("[INFO ]", msg); }
  void Error(const std::string& msg) { AppendLine("[ERROR]", msg); }

 private:
  void AppendLine(const char* tag, const std::string& msg) {
    SYSTEMTIME st{};
    ::GetLocalTime(&st);
    char ts[32] = {0};
    std::snprintf(ts, sizeof(ts), "%02u:%02u:%02u.%03u", st.wHour, st.wMinute,
                  st.wSecond, st.wMilliseconds);
    const std::string line =
        std::string(tag) + " [" + ts + "] " + msg + "\r\n";
    WriteBytes(log_path_, line, true);
    if (!history_path_.empty()) {
      WriteBytes(history_path_, line, true);
    }
  }

  static void WriteBytes(const fs::path& file_path,
                         const std::string& text,
                         bool append) {
    HANDLE h = ::CreateFileW(
        file_path.c_str(), append ? FILE_APPEND_DATA : GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
        append ? OPEN_ALWAYS : CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h == INVALID_HANDLE_VALUE) return;
    DWORD written = 0;
    ::WriteFile(h, text.data(), static_cast<DWORD>(text.size()), &written,
                nullptr);
    ::CloseHandle(h);
  }

  fs::path log_path_;
  fs::path history_path_;
};

std::string ExtractVersionFromZipName(const fs::path& zip_path) {
  const std::string name = WideToUtf8(zip_path.filename().wstring());
  for (size_t i = 0; i < name.size(); ++i) {
    if ((name[i] == 'v' || name[i] == 'V') && i + 1 < name.size() &&
        std::isdigit(static_cast<unsigned char>(name[i + 1]))) {
      size_t j = i + 1;
      bool has_dot = false;
      while (j < name.size() &&
             (std::isdigit(static_cast<unsigned char>(name[j])) ||
              name[j] == '.')) {
        if (name[j] == '.') has_dot = true;
        ++j;
      }
      std::string ver = name.substr(i + 1, j - (i + 1));
      while (!ver.empty() && ver.back() == '.') {
        ver.pop_back();
      }
      if (has_dot && !ver.empty()) {
        return ver;
      }
    }
  }
  return "desconocida";
}

std::string NormalizeRelPath(const std::string& raw) {
  std::string norm = raw;
  std::replace(norm.begin(), norm.end(), '\\', '/');
  while (norm.rfind("./", 0) == 0) {
    norm.erase(0, 2);
  }
  while (!norm.empty() && norm.front() == '/') {
    norm.erase(0, 1);
  }
  while (norm.size() > 1 && norm.back() == '/') {
    norm.pop_back();
  }
  return norm;
}

bool IsSafeRelativePath(const std::string& norm) {
  if (norm.empty() || norm.find(':') != std::string::npos) {
    return false;
  }
  size_t start = 0;
  while (start < norm.size()) {
    size_t slash = norm.find('/', start);
    const std::string seg =
        (slash == std::string::npos) ? norm.substr(start)
                                     : norm.substr(start, slash - start);
    if (seg == "..") {
      return false;
    }
    if (slash == std::string::npos) break;
    start = slash + 1;
  }
  return true;
}

bool HasResidualBakSuffix(const std::string& filename_lower) {
  auto check_digits_after = [&](const char* marker) -> bool {
    const std::string m(marker);
    const size_t pos = filename_lower.rfind(m);
    if (pos == std::string::npos) return false;
    const size_t digits_start = pos + m.size();
    if (digits_start >= filename_lower.size()) return false;
    for (size_t i = digits_start; i < filename_lower.size(); ++i) {
      if (!std::isdigit(static_cast<unsigned char>(filename_lower[i]))) {
        return false;
      }
    }
    return true;
  };
  return check_digits_after(".bak-") || check_digits_after(".ota_bak_") ||
         check_digits_after(".ota_tmp_");
}

int CleanupOldBakFiles(const fs::path& target_dir) {
  int removed = 0;
  std::error_code ec;
  if (!fs::exists(target_dir, ec)) return 0;
  for (fs::recursive_directory_iterator it(
           target_dir, fs::directory_options::skip_permission_denied, ec),
       end;
       it != end; it.increment(ec)) {
    if (ec) {
      ec.clear();
      continue;
    }
    std::error_code type_ec;
    if (!it->is_regular_file(type_ec)) continue;
    const std::string name_lower =
        ToLowerAscii(WideToUtf8(it->path().filename().wstring()));
    if (HasResidualBakSuffix(name_lower)) {
      std::error_code rm_ec;
      if (fs::remove(it->path(), rm_ec)) {
        ++removed;
      }
    }
  }
  return removed;
}

bool ReadAllBytes(const fs::path& path, std::vector<uint8_t>* out) {
  HANDLE h = ::CreateFileW(path.c_str(), GENERIC_READ,
                           FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (h == INVALID_HANDLE_VALUE) return false;

  LARGE_INTEGER sz{};
  if (!::GetFileSizeEx(h, &sz) || sz.QuadPart < 0) {
    ::CloseHandle(h);
    return false;
  }

  out->resize(static_cast<size_t>(sz.QuadPart));
  size_t offset = 0;
  while (offset < out->size()) {
    const DWORD chunk = static_cast<DWORD>(
        std::min<size_t>(out->size() - offset, 16u * 1024u * 1024u));
    DWORD got = 0;
    if (!::ReadFile(h, out->data() + offset, chunk, &got, nullptr) || got == 0) {
      ::CloseHandle(h);
      return false;
    }
    offset += got;
  }
  ::CloseHandle(h);
  return true;
}

bool WriteAllBytesWithFallback(const fs::path& dest_path,
                               const uint8_t* data,
                               size_t size,
                               bool* used_rename_fallback) {
  *used_rename_fallback = false;
  std::error_code ec;
  if (dest_path.has_parent_path()) {
    fs::create_directories(dest_path.parent_path(), ec);
  }

  auto try_write = [&]() -> bool {
    HANDLE h = ::CreateFileW(dest_path.c_str(), GENERIC_WRITE, 0, nullptr,
                             CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h == INVALID_HANDLE_VALUE) return false;
    size_t off = 0;
    while (off < size) {
      const DWORD chunk =
          static_cast<DWORD>(std::min<size_t>(size - off, 16u * 1024u * 1024u));
      DWORD written = 0;
      if (!::WriteFile(h, data + off, chunk, &written, nullptr) ||
          written != chunk) {
        ::CloseHandle(h);
        return false;
      }
      off += written;
    }
    ::FlushFileBuffers(h);
    ::CloseHandle(h);
    return true;
  };

  if (try_write()) return true;

  // Fallback si algún .dll/.exe seguía mapeado: renombrar a .bak-<tick> y escribir limpio
  if (fs::exists(dest_path, ec)) {
    const std::wstring bak_name =
        dest_path.wstring() + L".bak-" + std::to_wstring(::GetTickCount64());
    if (::MoveFileExW(dest_path.c_str(), bak_name.c_str(),
                      MOVEFILE_REPLACE_EXISTING)) {
      *used_rename_fallback = true;
      if (try_write()) {
        ::DeleteFileW(bak_name.c_str());
        return true;
      }
    }
  }
  return false;
}

std::string ExtractJsonStringField(const std::string& json_text,
                                   const std::string& key) {
  const std::string needle = "\"" + key + "\"";
  size_t pos = json_text.find(needle);
  if (pos == std::string::npos) return "";
  pos = json_text.find(':', pos + needle.size());
  if (pos == std::string::npos) return "";
  ++pos;
  while (pos < json_text.size() &&
         (json_text[pos] == ' ' || json_text[pos] == '\t' ||
          json_text[pos] == '\r' || json_text[pos] == '\n')) {
    ++pos;
  }
  if (pos >= json_text.size() || json_text[pos] != '"') return "";
  ++pos;
  std::string val;
  while (pos < json_text.size() && json_text[pos] != '"') {
    if (json_text[pos] == '\\' && pos + 1 < json_text.size()) {
      ++pos;
    }
    val.push_back(json_text[pos++]);
  }
  return val;
}

void WriteOtaResultJson(const fs::path& target_dir,
                        bool success,
                        const std::string& version,
                        const std::string& component,
                        const std::string& channel) {
  std::string json = std::string("{\"status\":\"") +
                     (success ? "SUCCESS" : "FAILED") + "\",\"version\":\"" +
                     version + "\",\"component\":\"" + component + "\"";
  if (!channel.empty()) {
    json += ",\"channel\":\"" + channel + "\"";
  }
  json += "}";
  bool dummy = false;
  WriteAllBytesWithFallback(
      target_dir / L"ota_result.txt",
      reinterpret_cast<const uint8_t*>(json.data()), json.size(), &dummy);
}

void MigrateDesktopShortcutsCom(const fs::path& target_dir,
                                UpdaterLogger* log) {
  const fs::path marker = target_dir / L".branding_caja4u_migrated";
  std::error_code ec;
  if (fs::exists(marker, ec)) return;

  const fs::path exe_path = target_dir / L"Sistema_POS.exe";
  const fs::path ico_candidate = target_dir / L"app_icon.ico";
  const fs::path icon_target =
      fs::exists(ico_candidate, ec) ? ico_candidate : exe_path;

  HRESULT hr = ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  const bool should_uninit = SUCCEEDED(hr);

  const int csidls[] = {CSIDL_DESKTOPDIRECTORY, CSIDL_COMMON_DESKTOPDIRECTORY,
                        CSIDL_PROGRAMS, CSIDL_COMMON_PROGRAMS};
  std::vector<fs::path> folders;
  for (int id : csidls) {
    wchar_t buf[MAX_PATH] = {0};
    if (SUCCEEDED(::SHGetFolderPathW(nullptr, id, nullptr, 0, buf)) &&
        buf[0] != L'\0') {
      folders.emplace_back(buf);
    }
  }

  for (const auto& folder : folders) {
    if (!fs::exists(folder, ec)) continue;
    for (fs::directory_iterator it(folder, ec), end; it != end;
         it.increment(ec)) {
      if (ec || !it->is_regular_file(ec)) continue;
      if (ToLowerAscii(WideToUtf8(it->path().extension().wstring())) !=
          ".lnk") {
        continue;
      }

      IShellLinkW* psl = nullptr;
      if (FAILED(::CoCreateInstance(CLSID_ShellLink, nullptr,
                                    CLSCTX_INPROC_SERVER, IID_IShellLinkW,
                                    reinterpret_cast<void**>(&psl)))) {
        continue;
      }

      IPersistFile* ppf = nullptr;
      if (SUCCEEDED(psl->QueryInterface(IID_IPersistFile,
                                        reinterpret_cast<void**>(&ppf)))) {
        if (SUCCEEDED(ppf->Load(it->path().c_str(), STGM_READWRITE))) {
          wchar_t target_buf[MAX_PATH] = {0};
          if (SUCCEEDED(
                  psl->GetPath(target_buf, MAX_PATH, nullptr, SLGP_RAWPATH))) {
            const std::string target_lower =
                ToLowerAscii(WideToUtf8(target_buf));
            if (target_lower.find("sistema_pos.exe") != std::string::npos) {
              psl->SetDescription(L"Caja4U - Punto de Venta");
              psl->SetIconLocation(icon_target.c_str(), 0);
              ppf->Save(it->path().c_str(), TRUE);

              if (_wcsicmp(it->path().filename().c_str(),
                           L"Sistema POS.lnk") == 0) {
                const fs::path new_lnk =
                    it->path().parent_path() / L"Caja4U.lnk";
                if (!fs::exists(new_lnk, ec)) {
                  ::MoveFileExW(it->path().c_str(), new_lnk.c_str(), 0);
                } else {
                  ::DeleteFileW(it->path().c_str());
                }
              }
            }
          }
        }
        ppf->Release();
      }
      psl->Release();
    }
  }

  ::SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, nullptr, nullptr);

  const std::string done_stamp = "migrated";
  bool dummy = false;
  WriteAllBytesWithFallback(
      marker, reinterpret_cast<const uint8_t*>(done_stamp.data()),
      done_stamp.size(), &dummy);
  log->Info("Accesos directos de escritorio verificados vía COM IShellLinkW.");

  if (should_uninit) {
    ::CoUninitialize();
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE /*instance*/,
                      _In_opt_ HINSTANCE /*prev*/,
                      _In_ wchar_t* /*cmd_line*/,
                      _In_ int /*show_cmd*/) {
  int argc = 0;
  LPWSTR* argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return 1;
  }

  std::wstring component = L"frontend";
  std::wstring target_dir_w;
  std::wstring zip_path_w;
  bool no_relaunch = false;

  for (int i = 1; i < argc; ++i) {
    const std::wstring arg = TrimWide(argv[i]);
    if (arg.rfind(L"--component=", 0) == 0) {
      component = TrimWide(arg.substr(12));
    } else if (arg.rfind(L"--target-dir=", 0) == 0) {
      target_dir_w = TrimWide(arg.substr(13));
    } else if (arg.rfind(L"--zip-path=", 0) == 0) {
      zip_path_w = TrimWide(arg.substr(11));
    } else if (arg == L"--no-relaunch") {
      no_relaunch = true;
    }
  }

  if (target_dir_w.empty() && zip_path_w.empty() && argc >= 3 &&
      argv[1][0] != L'-') {
    zip_path_w = TrimWide(argv[1]);
    target_dir_w = TrimWide(argv[2]);
  }
  ::LocalFree(argv);

  if (target_dir_w.empty() || zip_path_w.empty()) {
    return 1;
  }

  const fs::path target_dir(target_dir_w);
  const fs::path zip_path(zip_path_w);
  const std::string comp_str = ToLowerAscii(WideToUtf8(component));
  const std::string version = ExtractVersionFromZipName(zip_path);

  UpdaterLogger log(target_dir);
  log.WriteHeader(comp_str, version, zip_path_w, target_dir_w);
  log.Info("Updater nativo C++ iniciado correctamente (PID=" +
           std::to_string(::GetCurrentProcessId()) + ").");

  std::error_code ec;
  if (!fs::exists(zip_path, ec)) {
    log.Error("El archivo ZIP no existe en: " + WideToUtf8(zip_path_w));
    WriteOtaResultJson(target_dir, false, version, comp_str, "");
    return 1;
  }

  // 1. Esperar hasta 15s (30 x 500ms) a que Sistema_POS.exe libere su lock de escritura
  const fs::path app_exe = target_dir / L"Sistema_POS.exe";
  if (fs::exists(app_exe, ec)) {
    log.Info("Esperando liberación de Sistema_POS.exe...");
    bool unlocked = false;
    for (int i = 0; i < 30; ++i) {
      HANDLE h = ::CreateFileW(app_exe.c_str(), GENERIC_WRITE, FILE_SHARE_READ,
                               nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                               nullptr);
      if (h != INVALID_HANDLE_VALUE) {
        ::CloseHandle(h);
        unlocked = true;
        log.Info("Sistema_POS.exe desbloqueado tras " +
                 std::to_string(i * 500) + " ms.");
        break;
      }
      ::Sleep(500);
    }
    if (!unlocked) {
      log.Info(
          "Advertencia: Sistema_POS.exe sigue en uso tras 15s — aplicando fallback de renombre.");
    }
  }

  // 2. Limpiar *.bak-* residuales previos
  const int cleaned_baks = CleanupOldBakFiles(target_dir);
  if (cleaned_baks > 0) {
    log.Info("Limpieza preventiva: " + std::to_string(cleaned_baks) +
             " archivo(s) .bak-* eliminado(s).");
  }

  // 3. Auto-renombrado del updater en ejecución a updater_old.exe
  const fs::path updater_exe = target_dir / L"updater.exe";
  const fs::path updater_old = target_dir / L"updater_old.exe";
  if (fs::exists(updater_exe, ec)) {
    if (fs::exists(updater_old, ec)) {
      ::DeleteFileW(updater_old.c_str());
    }
    if (::MoveFileExW(updater_exe.c_str(), updater_old.c_str(),
                      MOVEFILE_REPLACE_EXISTING)) {
      log.Info("updater.exe renombrado a updater_old.exe para self-update.");
    }
  }

  // 4. Leer y extraer ZIP en memoria con verificación CRC-32
  std::vector<uint8_t> zip_bytes;
  if (!ReadAllBytes(zip_path, &zip_bytes)) {
    log.Error("No se pudo leer el archivo ZIP en memoria.");
    if (!fs::exists(updater_exe, ec) && fs::exists(updater_old, ec)) {
      ::MoveFileExW(updater_old.c_str(), updater_exe.c_str(), 0);
    }
    WriteOtaResultJson(target_dir, false, version, comp_str, "");
    return 1;
  }
  log.Info("ZIP leído en memoria (" + std::to_string(zip_bytes.size()) +
           " bytes).");

  std::vector<caja4u_zip::ZipEntryView> entries;
  std::string parse_err;
  if (!caja4u_zip::ParseZipCentralDirectory(zip_bytes.data(), zip_bytes.size(),
                                            &entries, &parse_err)) {
    log.Error("ZIP inválido: " + parse_err);
    if (!fs::exists(updater_exe, ec) && fs::exists(updater_old, ec)) {
      ::MoveFileExW(updater_old.c_str(), updater_exe.c_str(), 0);
    }
    WriteOtaResultJson(target_dir, false, version, comp_str, "");
    return 1;
  }
  log.Info("Entradas en directorio central: " + std::to_string(entries.size()));

  int extracted_count = 0;
  int failed_count = 0;
  std::string manifest_json;
  std::vector<uint8_t> entry_buf;

  for (const auto& entry : entries) {
    const std::string norm = NormalizeRelPath(entry.filename_utf8);
    if (norm.empty()) continue;
    if (!IsSafeRelativePath(norm)) {
      log.Error("Ruta insegura omitida (Zip-Slip): " + entry.filename_utf8);
      continue;
    }

    const fs::path rel_path(Utf8ToWide(norm));
    const fs::path dest_path = target_dir / rel_path;

    if (entry.is_directory) {
      fs::create_directories(dest_path, ec);
      continue;
    }

    std::string dec_err;
    if (!caja4u_zip::DecompressZipEntry(zip_bytes.data(), zip_bytes.size(),
                                        entry, &entry_buf, &dec_err)) {
      log.Error("Error descomprimiendo " + norm + ": " + dec_err);
      ++failed_count;
      continue;
    }

    const std::string lower_norm = ToLowerAscii(norm);
    if (lower_norm == "ota_manifest.json" ||
        lower_norm == ".ota_manifest.json") {
      manifest_json.assign(reinterpret_cast<const char*>(entry_buf.data()),
                           entry_buf.size());
      continue;
    }

    bool used_fallback = false;
    if (WriteAllBytesWithFallback(dest_path, entry_buf.data(), entry_buf.size(),
                                  &used_fallback)) {
      ++extracted_count;
      if (used_fallback) {
        log.Info("  Extraído vía fallback de renombre: " + norm);
      }
    } else {
      log.Error("  No se pudo escribir archivo destino: " + norm);
      ++failed_count;
    }
  }

  // Salvaguarda post-extracción para garantizar que updater.exe exista siempre
  if (!fs::exists(updater_exe, ec) && fs::exists(updater_old, ec)) {
    ::MoveFileExW(updater_old.c_str(), updater_exe.c_str(), 0);
    log.Info("Salvaguarda: updater_old.exe restaurado como updater.exe.");
  }

  const bool ok = (failed_count == 0);
  std::string manifest_channel;
  if (ok && !manifest_json.empty()) {
    manifest_channel = ToLowerAscii(
        ExtractJsonStringField(manifest_json, "channel"));
    bool dummy = false;
    WriteAllBytesWithFallback(
        target_dir / L".ota_manifest.json",
        reinterpret_cast<const uint8_t*>(manifest_json.data()),
        manifest_json.size(), &dummy);
    const fs::path loose_manifest = target_dir / L"ota_manifest.json";
    if (fs::exists(loose_manifest, ec)) {
      ::DeleteFileW(loose_manifest.c_str());
    }
  }

  log.Info("Extracción finalizada: " + std::to_string(extracted_count) +
           " extraídos, " + std::to_string(failed_count) + " fallidos.");

  if (ok) {
    MigrateDesktopShortcutsCom(target_dir, &log);
  }

  // 5. Eliminar ZIP temporal y registrar ota_result.txt
  if (::DeleteFileW(zip_path.c_str())) {
    log.Info("ZIP temporal eliminado correctamente.");
  }
  WriteOtaResultJson(target_dir, ok, version, comp_str, manifest_channel);

  // 6. Relanzar Sistema_POS.exe mediante CreateProcessW
  if (!no_relaunch && fs::exists(app_exe, ec)) {
    log.Info("Relanzando Sistema_POS.exe...");
    std::wstring cmd = L"\"" + app_exe.wstring() + L"\"";
    bool started = false;
    for (int attempt = 1; attempt <= 3; ++attempt) {
      STARTUPINFOW si{};
      si.cb = sizeof(si);
      PROCESS_INFORMATION pi{};
      std::vector<wchar_t> mutable_cmd(cmd.begin(), cmd.end());
      mutable_cmd.push_back(L'\0');

      if (::CreateProcessW(app_exe.c_str(), mutable_cmd.data(), nullptr,
                           nullptr, FALSE, 0, nullptr, target_dir.c_str(), &si,
                           &pi)) {
        ::CloseHandle(pi.hThread);
        ::CloseHandle(pi.hProcess);
        started = true;
        log.Info("Sistema_POS.exe relanzado exitosamente (intento " +
                 std::to_string(attempt) + ").");
        break;
      }
      ::Sleep(static_cast<DWORD>(attempt * 800));
    }
    if (!started) {
      log.Error("No se pudo relanzar Sistema_POS.exe tras 3 intentos.");
    }
  }

  log.Info(ok ? "RESULTADO FINAL: SUCCESS" : "RESULTADO FINAL: FAILED");
  return ok ? 0 : 1;
}
