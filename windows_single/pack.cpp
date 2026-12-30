// Build tool: packs a folder for the launcher.  pack.exe <folder> <output>
#include "payload.h"

#include <algorithm>
#include <cstdio>
#include <filesystem>
#include <fstream>

namespace fs = std::filesystem;

template <typename T>
void Put(Bytes* out, T v) {
  auto p = reinterpret_cast<const BYTE*>(&v);
  out->insert(out->end(), p, p + sizeof v);
}

int wmain(int argc, wchar_t** argv) {
  if (argc != 3) return 2;
  try {
    fs::path root = argv[1];
    std::vector<std::string> names;
    for (auto& e : fs::recursive_directory_iterator(root)) {
      if (e.is_regular_file()) names.push_back(fs::relative(e.path(), root).generic_u8string());
    }
    std::sort(names.begin(), names.end());
    Bytes list, all;
    for (auto& name : names) {
      std::wstring w = Wide(name);
      if (!SafePath(w)) throw std::runtime_error("bad file name: " + name);
      std::ifstream in(root / w, std::ios::binary);
      Bytes data((std::istreambuf_iterator<char>(in)), {});
      if (!in.good() && !in.eof()) throw std::runtime_error("cannot read " + name);
      if (data.size() != fs::file_size(root / w)) throw std::runtime_error("short read: " + name);
      Sha256 sha;
      Hash hash;
      sha.Add(data.data(), data.size());
      if (!sha.Finish(&hash)) throw std::runtime_error("hash failed");
      Put(&list, static_cast<uint16_t>(name.size()));
      list.insert(list.end(), name.begin(), name.end());
      Put(&list, static_cast<uint64_t>(data.size()));
      list.insert(list.end(), hash.begin(), hash.end());
      all.insert(all.end(), data.begin(), data.end());
    }
    COMPRESSOR_HANDLE c;
    SIZE_T size = 0;
    if (!CreateCompressor(kAlgorithm, nullptr, &c)) throw std::runtime_error("compressor");
    Compress(c, all.data(), all.size(), nullptr, 0, &size);
    Bytes packed(size);
    if (!Compress(c, all.data(), all.size(), packed.data(), packed.size(), &size))
      throw std::runtime_error("compress failed");
    CloseCompressor(c);
    Bytes out(kMagic, kMagic + sizeof kMagic);
    Put(&out, static_cast<uint32_t>(names.size()));
    Put(&out, static_cast<uint64_t>(all.size()));
    out.insert(out.end(), list.begin(), list.end());
    out.insert(out.end(), packed.begin(), packed.begin() + size);
    std::ofstream f(argv[2], std::ios::binary);
    f.write(reinterpret_cast<char*>(out.data()), out.size());
    f.close();
    if (!f) throw std::runtime_error("cannot write the output");
    printf("%zu files, %zu bytes, packed to %zu\n", names.size(), all.size(), out.size());
    return 0;
  } catch (const std::exception& e) {
    fprintf(stderr, "pack: %s\n", e.what());
    return 1;
  }
}
