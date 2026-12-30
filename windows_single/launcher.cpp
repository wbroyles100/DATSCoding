// The app as one file. Unpacks the app into a folder beside itself the first
// time, checks it on every start, starts it, and exits.
#include "payload.h"

#include <shlobj.h>

#include <algorithm>

namespace {

constexpr wchar_t kName[] = L"DATS Coding";
constexpr wchar_t kFolder[] = L"DATSCoding-files";
constexpr wchar_t kExe[] = L"dats_coding.exe";
// Only folders with this file in them were made here, and may be removed.
constexpr wchar_t kMarker[] = L".dats_coding_single";

struct Entry {
  std::wstring path;
  uint64_t size;
  Hash hash;
};

struct Payload {
  std::vector<Entry> files;
  uint64_t total = 0;
  const BYTE* packed = nullptr;
  size_t packed_size = 0;
  std::wstring id;
};

struct Failure {
  std::wstring text;
  DWORD error;
};

[[noreturn]] void Fail(const std::wstring& text, DWORD error = GetLastError()) {
  throw Failure{text, error};
}

std::wstring Hex(const BYTE* p, size_t n) {
  std::wstring s;
  for (size_t i = 0; i < n; i++) {
    s += L"0123456789abcdef"[p[i] >> 4];
    s += L"0123456789abcdef"[p[i] & 15];
  }
  return s;
}

Payload ReadPayload() {
  const std::wstring damaged = L"This file is damaged. Copy it again.";
  HRSRC r = FindResourceW(nullptr, L"PAYLOAD", MAKEINTRESOURCEW(10));
  HGLOBAL g = r ? LoadResource(nullptr, r) : nullptr;
  auto p = static_cast<const BYTE*>(g ? LockResource(g) : nullptr);
  if (!p) Fail(damaged);
  const BYTE* start = p;
  const BYTE* end = p + SizeofResource(nullptr, r);
  auto take = [&](void* to, size_t n) {
    if (static_cast<size_t>(end - p) < n) Fail(damaged, 0);
    memcpy(to, p, n);
    p += n;
  };
  Payload out;
  char magic[8];
  uint32_t count;
  take(magic, 8);
  if (memcmp(magic, kMagic, 8) != 0) Fail(damaged, 0);
  take(&count, 4);
  take(&out.total, 8);
  uint64_t sum = 0;
  bool exe = false;
  for (uint32_t i = 0; i < count; i++) {
    uint16_t n;
    take(&n, 2);
    std::string name(n, '\0');
    take(name.data(), n);
    Entry e;
    e.path = Wide(name);
    take(&e.size, 8);
    take(e.hash.data(), 32);
    if (!SafePath(e.path) || e.size > out.total - sum) Fail(damaged, 0);
    sum += e.size;
    exe = exe || e.path == kExe;
    out.files.push_back(e);
  }
  if (sum != out.total || !exe) Fail(damaged, 0);
  // The list holds the hash of every file, so its own hash names the version.
  Sha256 sha;
  Hash id;
  sha.Add(start, p - start);
  if (!sha.Finish(&id)) Fail(L"Windows could not check the app.", 0);
  out.id = Hex(id.data(), 8);  // Short, because of the limit on paths.
  out.packed = p;
  out.packed_size = end - p;
  return out;
}

std::wstring Native(const std::wstring& dir, std::wstring path) {
  std::replace(path.begin(), path.end(), L'/', L'\\');
  return dir + L"\\" + path;
}

bool Exists(const std::wstring& path) {
  return GetFileAttributesW(path.c_str()) != INVALID_FILE_ATTRIBUTES;
}

bool FileGood(const std::wstring& path, const Entry& e) {
  Handle f(CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_DELETE, nullptr,
                       OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, nullptr));
  LARGE_INTEGER size;
  if (!f.ok() || !GetFileSizeEx(f.h, &size) || static_cast<uint64_t>(size.QuadPart) != e.size) return false;
  Sha256 sha;
  static BYTE buf[1 << 18];
  DWORD n;
  while (true) {
    if (!ReadFile(f.h, buf, sizeof buf, &n, nullptr)) return false;
    if (n == 0) break;
    sha.Add(buf, n);
  }
  Hash h;
  return sha.Finish(&h) && h == e.hash;
}

template <typename F>
void ForEach(const std::wstring& dir, F f) {
  WIN32_FIND_DATAW d;
  HANDLE h = FindFirstFileW((dir + L"\\*").c_str(), &d);
  if (h == INVALID_HANDLE_VALUE) return;
  do {
    std::wstring n = d.cFileName;
    if (n != L"." && n != L"..") f(n, d.dwFileAttributes);
  } while (FindNextFileW(h, &d));
  FindClose(h);
}

// Links are not followed, neither here nor below.
bool IsFolder(DWORD attributes) {
  return (attributes & FILE_ATTRIBUTE_DIRECTORY) && !(attributes & FILE_ATTRIBUTE_REPARSE_POINT);
}

// Programs and libraries that do not belong here. Windows could load them into
// the app, and the folder may be in a shared place such as Downloads.
std::vector<std::wstring> Strangers(const std::wstring& dir, const Payload& p, const std::wstring& under = L"") {
  std::vector<std::wstring> found;
  ForEach(under.empty() ? dir : Native(dir, under), [&](const std::wstring& n, DWORD a) {
    const std::wstring path = under.empty() ? n : under + L"/" + n;
    const size_t dot = n.rfind(L'.');
    const std::wstring ext = dot == std::wstring::npos ? L"" : n.substr(dot);
    bool loads = false;
    for (const wchar_t* e : {L".exe", L".dll", L".local", L".manifest", L".config"})
      loads = loads || _wcsicmp(ext.c_str(), e) == 0;
    const bool ours = std::any_of(p.files.begin(), p.files.end(),
                                  [&](const Entry& e) { return _wcsicmp(e.path.c_str(), path.c_str()) == 0; });
    if (!ours && (loads || (a & FILE_ATTRIBUTE_REPARSE_POINT))) {
      found.push_back(path);
    } else if (IsFolder(a)) {
      for (const std::wstring& s : Strangers(dir, p, path)) found.push_back(s);
    }
  });
  return found;
}

bool AllGood(const std::wstring& dir, const Payload& p) {
  return Strangers(dir, p).empty() && std::all_of(p.files.begin(), p.files.end(),
                     [&](const Entry& e) { return FileGood(Native(dir, e.path), e); });
}

[[noreturn]] void CannotWrite(const std::wstring& path) {
  const DWORD error = GetLastError();
  Fail(L"The app unpacks its files beside itself, but Windows does not allow writing here:\n\n" + path +
           L"\n\nMove DATSCoding.exe to a folder where you can save files, such as a new folder on your "
           L"Desktop, and start it there.",
       error);
}

void WriteWhole(const std::wstring& path, const BYTE* data, size_t size) {
  Handle f(CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr));
  if (!f.ok()) CannotWrite(path);
  while (size > 0) {
    DWORD n = static_cast<DWORD>(std::min<size_t>(size, 1 << 24)), done = 0;
    if (!WriteFile(f.h, data, n, &done, nullptr) || done == 0) CannotWrite(path);
    data += done;
    size -= done;
  }
}

bool InUse(const std::wstring& dir) {
  bool used = false;
  ForEach(dir, [&](const std::wstring& n, DWORD a) {
    if (used) return;
    std::wstring path = dir + L"\\" + n;
    if (IsFolder(a)) {
      used = InUse(path);
    } else if (!(a & FILE_ATTRIBUTE_REPARSE_POINT)) {
      // Windows does not allow writing to a program that is running.
      Handle f(CreateFileW(path.c_str(), GENERIC_WRITE | DELETE, 0, nullptr, OPEN_EXISTING, 0, nullptr));
      used = !f.ok();
    }
  });
  return used;
}

void RemoveTree(const std::wstring& dir) {
  ForEach(dir, [&](const std::wstring& n, DWORD a) {
    std::wstring path = dir + L"\\" + n;
    if (IsFolder(a)) {
      RemoveTree(path);
    } else if (a & FILE_ATTRIBUTE_DIRECTORY) {
      RemoveDirectoryW(path.c_str());
    } else if (n != kMarker) {
      DeleteFileW(path.c_str());
    }
  });
  // Last, so that a folder that is left half removed can still be recognised.
  DeleteFileW((dir + L"\\" + kMarker).c_str());
  RemoveDirectoryW(dir.c_str());
}

// Virus scanners can hold on to new files for a moment.
bool Move(const std::wstring& from, const std::wstring& to, int tries, DWORD flags = 0) {
  while (!MoveFileExW(from.c_str(), to.c_str(), flags)) {
    if (--tries <= 0) return false;
    Sleep(200);
  }
  return true;
}

void MakeFolders(const std::wstring& path) {
  int e = SHCreateDirectoryExW(nullptr, path.c_str(), nullptr);
  if (e != ERROR_SUCCESS && e != ERROR_ALREADY_EXISTS && e != ERROR_FILE_EXISTS) {
    SetLastError(e);
    CannotWrite(path);
  }
}

void Unpack(const Payload& p, const std::wstring& root, const std::wstring& dir) {
  ULARGE_INTEGER room;
  if (GetDiskFreeSpaceExW(root.c_str(), &room, nullptr, nullptr) && room.QuadPart < p.total + (16u << 20))
    Fail(L"", ERROR_DISK_FULL);

  // No one else unpacks here now, so what has these names is left over.
  std::wstring temp, old;
  for (int i = 0;; i++) {
    temp = dir + L".t" + std::to_wstring(i);
    old = dir + L".o" + std::to_wstring(i);
    if (!Exists(temp) && !Exists(old)) break;
  }
  MakeFolders(temp);
  try {
    WriteWhole(temp + L"\\" + kMarker, reinterpret_cast<const BYTE*>("DATS Coding\r\n"), 13);
    {
      Bytes all(static_cast<size_t>(p.total));
      DECOMPRESSOR_HANDLE d;
      SIZE_T got = 0;
      if (!CreateDecompressor(kAlgorithm, nullptr, &d)) Fail(L"Windows could not unpack the app.");
      BOOL ok = Decompress(d, p.packed, p.packed_size, all.data(), all.size(), &got);
      DWORD error = GetLastError();
      CloseDecompressor(d);
      if (!ok || got != all.size()) Fail(L"This file is damaged. Copy it again.", ok ? 0 : error);
      size_t at = 0;
      for (const Entry& e : p.files) {
        std::wstring path = Native(temp, e.path);
        MakeFolders(path.substr(0, path.rfind(L'\\')));
        WriteWhole(path, all.data() + at, static_cast<size_t>(e.size));
        at += static_cast<size_t>(e.size);
      }
    }
    if (!AllGood(temp, p))
      Fail(L"The unpacked files were changed or removed right away. Your antivirus program may have done that.", 0);

    if (Exists(dir)) {
      // An incomplete copy: put it aside, or if it is in use, mend it.
      if (InUse(dir) || !Move(dir, old, 3)) {
        for (const std::wstring& s : Strangers(dir, p)) {
          const std::wstring path = Native(dir, s);
          const DWORD a = GetFileAttributesW(path.c_str());
          if (IsFolder(a)) RemoveTree(path);
          else if (a & FILE_ATTRIBUTE_DIRECTORY) RemoveDirectoryW(path.c_str());
          else DeleteFileW(path.c_str());
        }
        for (const Entry& e : p.files) {
          std::wstring to = Native(dir, e.path);
          if (FileGood(to, e)) continue;
          MakeFolders(to.substr(0, to.rfind(L'\\')));
          Move(Native(temp, e.path), to, 3, MOVEFILE_REPLACE_EXISTING);
        }
        if (!AllGood(dir, p))
          Fail(L"The app needs to repair its files, but they are in use. Close DATS Coding, then start it again.", 0);
        RemoveTree(temp);
        return;
      }
      RemoveTree(old);
    }
    if (!Move(temp, dir, 25)) CannotWrite(dir);
  } catch (...) {
    RemoveTree(temp);
    throw;
  }
}

void RemoveOlder(const std::wstring& root, const std::wstring& id) {
  std::vector<std::wstring> old;
  ForEach(root, [&](const std::wstring& n, DWORD a) {
    if (IsFolder(a) && n != id && Exists(root + L"\\" + n + L"\\" + kMarker)) old.push_back(root + L"\\" + n);
  });
  for (const std::wstring& dir : old) {
    if (!InUse(dir)) RemoveTree(dir);
  }
}

// The full path of the folder that this program is in, whatever its length.
std::wstring OwnFolder() {
  std::wstring s(MAX_PATH, L'\0');
  while (true) {
    DWORD n = GetModuleFileNameW(nullptr, s.data(), static_cast<DWORD>(s.size()));
    if (n == 0) Fail(L"Windows did not say where this program is.");
    if (n < s.size()) {
      s.resize(n);
      break;
    }
    s.resize(s.size() * 2);
  }
  if (s.rfind(L"\\\\?\\UNC\\", 0) == 0) s = L"\\\\" + s.substr(8);
  else if (s.rfind(L"\\\\?\\", 0) == 0) s = s.substr(4);
  return s.substr(0, s.rfind(L'\\'));
}

// The app itself cannot be started from very long paths.
void CheckLength(const std::wstring& dir, const Payload& p) {
  size_t longest = 0;
  for (const Entry& e : p.files) longest = std::max(longest, e.path.size());
  if (dir.size() + 4 + longest + 2 > MAX_PATH)
    Fail(L"The path of this folder is too long for the app:\n\n" + dir.substr(0, dir.find(kFolder)) +
             L"\n\nMove DATSCoding.exe to a folder with a shorter path, such as a new folder on your Desktop, "
             L"and start it there.",
         0);
}

// Stops if the folder is someone else's.
void CheckFolder(const std::wstring& root) {
  const DWORD a = GetFileAttributesW(root.c_str());
  if (a == INVALID_FILE_ATTRIBUTES) return;
  bool ours = IsFolder(a) && Exists(root + L"\\" + kMarker);
  if (IsFolder(a) && !ours) {
    ours = true;  // An empty one is safe to use.
    ForEach(root, [&](const std::wstring&, DWORD) { ours = false; });
  }
  if (!ours)
    Fail(L"The app unpacks its files into this folder, but there is already something else with that name:\n\n" + root +
             L"\n\nIt was left as it is. Rename it, or move DATSCoding.exe to another folder, and start it again.",
         0);
}

void MakeRoot(const std::wstring& root) {
  if (!CreateDirectoryW(root.c_str(), nullptr) && GetLastError() != ERROR_ALREADY_EXISTS) CannotWrite(root);
  const std::wstring marker = root + L"\\" + kMarker;
  if (!Exists(marker)) WriteWhole(marker, reinterpret_cast<const BYTE*>("DATS Coding\r\n"), 13);
}

// What follows the program's own name on the command line, unchanged.
std::wstring Arguments() {
  const wchar_t* c = GetCommandLineW();
  bool quoted = false;
  for (; *c && (quoted || (*c != L' ' && *c != L'\t')); c++) {
    if (*c == L'"') quoted = !quoted;
  }
  return c;
}

void Start(const std::wstring& dir) {
  const std::wstring exe = dir + L"\\" + kExe;
  std::wstring line = L"\"" + exe + L"\"" + Arguments();
  STARTUPINFOW own = {sizeof own}, si = {sizeof si};
  GetStartupInfoW(&own);
  si.dwFlags = own.dwFlags & STARTF_USESHOWWINDOW;
  si.wShowWindow = own.wShowWindow;
  PROCESS_INFORMATION pi;
  if (!CreateProcessW(exe.c_str(), line.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi))
    Fail(L"Windows or your antivirus program did not let the app start:\n" + exe);
  AllowSetForegroundWindow(pi.dwProcessId);
  CloseHandle(pi.hThread);
  CloseHandle(pi.hProcess);
}

std::wstring Explain(const Failure& f) {
  if (f.error == ERROR_DISK_FULL || f.error == ERROR_HANDLE_DISK_FULL)
    return L"There is not enough free disk space beside DATSCoding.exe to unpack the app. It needs about 50 MB.";
  std::wstring text = f.text;
  if (f.error != 0) {
    wchar_t* m = nullptr;
    FormatMessageW(FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS,
                   nullptr, f.error, 0, reinterpret_cast<wchar_t*>(&m), 0, nullptr);
    text += L"\n\n" + (m ? std::wstring(m) : std::wstring()) + L"(Windows error " + std::to_wstring(f.error) + L")";
    LocalFree(m);
  }
  return text;
}

}  // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
  try {
    SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_SYSTEM32);
    Payload p = ReadPayload();
    const std::wstring root = OwnFolder() + L"\\" + kFolder;
    const std::wstring dir = root + L"\\" + p.id;
    CheckLength(dir, p);
    // One at a time in each place, so that two quick starts do not get in each
    // other's way.
    std::wstring key = root;
    CharLowerBuffW(key.data(), static_cast<DWORD>(key.size()));
    Sha256 sha;
    Hash hash;
    sha.Add(reinterpret_cast<const BYTE*>(key.data()), key.size() * sizeof(wchar_t));
    if (!sha.Finish(&hash)) Fail(L"Windows could not check the app.", 0);
    Handle mutex(CreateMutexW(nullptr, FALSE, (L"Local\\DatsCodingSingleFile-" + Hex(hash.data(), 16)).c_str()));
    if (!mutex.ok()) Fail(L"The app could not start.");
    DWORD wait = WaitForSingleObject(mutex.h, 120000);
    if (wait != WAIT_OBJECT_0 && wait != WAIT_ABANDONED)
      Fail(L"The app is still being unpacked. Try again in a moment.", 0);
    CheckFolder(root);
    if (!AllGood(dir, p)) {
      MakeRoot(root);
      Unpack(p, root, dir);
    }
    Start(dir);
    RemoveOlder(root, p.id);
    ReleaseMutex(mutex.h);
    return 0;
  } catch (const Failure& f) {
    MessageBoxW(nullptr, Explain(f).c_str(), kName, MB_OK | MB_ICONERROR | MB_SETFOREGROUND);
  } catch (const std::bad_alloc&) {
    MessageBoxW(nullptr, L"There is not enough free memory to unpack the app.", kName, MB_OK | MB_ICONERROR | MB_SETFOREGROUND);
  }
  return 1;
}
