// The packed app: a list of files, then all of their contents compressed as
// one block. pack.cpp writes it and launcher.cpp reads it.
//
//   "DATS1\0\0\0"   u32 number of files   u64 total size
//   for each file:  u16 length of path, path (UTF-8, with "/"), u64 size,
//                   SHA-256
//   compressed contents, in the same order
#pragma once
#include <windows.h>
#include <bcrypt.h>
#include <compressapi.h>

#include <array>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

using Bytes = std::vector<BYTE>;
using Hash = std::array<BYTE, 32>;

constexpr char kMagic[8] = {'D', 'A', 'T', 'S', '1', 0, 0, 0};
constexpr DWORD kAlgorithm = COMPRESS_ALGORITHM_LZMS;

struct Handle {
  HANDLE h;
  explicit Handle(HANDLE v = INVALID_HANDLE_VALUE) : h(v) {}
  ~Handle() { if (ok()) CloseHandle(h); }
  Handle(const Handle&) = delete;
  Handle& operator=(const Handle&) = delete;
  bool ok() const { return h != INVALID_HANDLE_VALUE && h != nullptr; }
};

class Sha256 {
 public:
  Sha256() { BCryptCreateHash(BCRYPT_SHA256_ALG_HANDLE, &h_, nullptr, 0, nullptr, 0, 0); }
  ~Sha256() { if (h_) BCryptDestroyHash(h_); }
  Sha256(const Sha256&) = delete;
  Sha256& operator=(const Sha256&) = delete;
  void Add(const BYTE* p, size_t n) {
    ok_ = ok_ && h_ && BCryptHashData(h_, const_cast<BYTE*>(p), static_cast<ULONG>(n), 0) == 0;
  }
  bool Finish(Hash* out) {
    return ok_ && h_ && BCryptFinishHash(h_, out->data(), 32, 0) == 0;
  }

 private:
  BCRYPT_HASH_HANDLE h_ = nullptr;
  bool ok_ = true;
};

inline std::wstring Wide(const std::string& s) {
  int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s.data(), static_cast<int>(s.size()), nullptr, 0);
  std::wstring w(n, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), w.data(), n);
  return w;
}

// Only plain relative paths, so that nothing can land outside the folder.
inline bool SafePath(const std::wstring& p) {
  if (p.empty() || p.size() > 200) return false;
  size_t from = 0;
  while (true) {
    size_t to = p.find(L'/', from);
    std::wstring part = p.substr(from, to == std::wstring::npos ? to : to - from);
    if (part.empty() || part.back() == L'.' || part.back() == L' ') return false;
    for (wchar_t c : part) {
      if (c < 32 || wcschr(L"\\:*?\"<>|", c)) return false;
    }
    if (to == std::wstring::npos) return true;
    from = to + 1;
  }
}
