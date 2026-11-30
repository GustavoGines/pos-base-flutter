#include "zip_reader.h"

#include <algorithm>
#include <array>
#include <cstring>

namespace caja4u_zip {
namespace {

uint16_t ReadLe16(const uint8_t* p) {
  return static_cast<uint16_t>(p[0]) |
         (static_cast<uint16_t>(p[1]) << 8);
}

uint32_t ReadLe32(const uint8_t* p) {
  return static_cast<uint32_t>(p[0]) |
         (static_cast<uint32_t>(p[1]) << 8) |
         (static_cast<uint32_t>(p[2]) << 16) |
         (static_cast<uint32_t>(p[3]) << 24);
}

uint64_t ReadLe64(const uint8_t* p) {
  return static_cast<uint64_t>(ReadLe32(p)) |
         (static_cast<uint64_t>(ReadLe32(p + 4)) << 32);
}

const std::array<uint32_t, 256>& GetCrc32Table() {
  static const std::array<uint32_t, 256> kTable = []() {
    std::array<uint32_t, 256> table{};
    for (uint32_t i = 0; i < 256; ++i) {
      uint32_t c = i;
      for (int bit = 0; bit < 8; ++bit) {
        c = (c & 1u) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
      }
      table[i] = c;
    }
    return table;
  }();
  return kTable;
}

constexpr int kMaxBits = 15;
constexpr int kMaxLitLenCodes = 288;
constexpr int kMaxDistCodes = 32;

struct HuffmanTable {
  std::array<int, kMaxBits + 1> count{};
  std::array<int, kMaxLitLenCodes> symbol{};
};

bool BuildHuffmanTable(const uint8_t* lengths,
                       int num_codes,
                       HuffmanTable* table) {
  table->count.fill(0);
  table->symbol.fill(0);

  for (int i = 0; i < num_codes; ++i) {
    if (lengths[i] > kMaxBits) {
      return false;
    }
    table->count[lengths[i]]++;
  }
  if (table->count[0] == num_codes) {
    return true;  // Empty table (e.g. distance tree with 0 codes)
  }

  int left = 1;
  for (int len = 1; len <= kMaxBits; ++len) {
    left <<= 1;
    left -= table->count[len];
    if (left < 0) {
      return false;  // Over-subscribed Huffman tree
    }
  }

  std::array<int, kMaxBits + 1> offsets{};
  offsets[1] = 0;
  for (int len = 1; len < kMaxBits; ++len) {
    offsets[len + 1] = offsets[len] + table->count[len];
  }

  for (int sym = 0; sym < num_codes; ++sym) {
    const uint8_t len = lengths[sym];
    if (len != 0) {
      table->symbol[offsets[len]++] = sym;
    }
  }
  return true;
}

class BitReader {
 public:
  BitReader(const uint8_t* data, size_t size)
      : data_(data), size_(size), pos_(0), bit_buf_(0), bit_count_(0) {}

  bool ReadBits(int n, uint32_t* out) {
    while (bit_count_ < n) {
      if (pos_ >= size_) {
        return false;
      }
      bit_buf_ |= static_cast<uint64_t>(data_[pos_++]) << bit_count_;
      bit_count_ += 8;
    }
    *out = static_cast<uint32_t>(bit_buf_ & ((1ull << n) - 1ull));
    bit_buf_ >>= n;
    bit_count_ -= n;
    return true;
  }

  void AlignToByte() {
    const int drop = bit_count_ & 7;
    bit_buf_ >>= drop;
    bit_count_ -= drop;
  }

  bool ReadAlignedBytes(uint8_t* dst, size_t count) {
    AlignToByte();
    while (count > 0 && bit_count_ >= 8) {
      *dst++ = static_cast<uint8_t>(bit_buf_ & 0xFFu);
      bit_buf_ >>= 8;
      bit_count_ -= 8;
      --count;
    }
    if (pos_ + count > size_) {
      return false;
    }
    if (count > 0) {
      std::memcpy(dst, data_ + pos_, count);
      pos_ += count;
    }
    return true;
  }

  bool DecodeSymbol(const HuffmanTable& huff, int* out_sym) {
    int code = 0;
    int first = 0;
    int index = 0;
    for (int len = 1; len <= kMaxBits; ++len) {
      uint32_t bit = 0;
      if (!ReadBits(1, &bit)) {
        return false;
      }
      code |= static_cast<int>(bit);
      const int count = huff.count[len];
      if (code - count < first) {
        *out_sym = huff.symbol[index + (code - first)];
        return true;
      }
      index += count;
      first += count;
      first <<= 1;
      code <<= 1;
    }
    return false;
  }

 private:
  const uint8_t* data_;
  size_t size_;
  size_t pos_;
  uint64_t bit_buf_;
  int bit_count_;
};

bool InflateRawDeflate(const uint8_t* src,
                       size_t src_len,
                       size_t expected_uncompressed_size,
                       std::vector<uint8_t>* out,
                       std::string* out_error) {
  static constexpr std::array<uint16_t, 29> kLenBase = {
      3,  4,  5,  6,  7,  8,  9,  10, 11,  13,  15,  17,  19,  23, 27,
      31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258};
  static constexpr std::array<uint8_t, 29> kLenExtra = {
      0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2,
      2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0};
  static constexpr std::array<uint16_t, 30> kDistBase = {
      1,    2,    3,    4,    5,    7,    9,    13,    17,    25,
      33,   49,   65,   97,   129,  193,  257,  385,   513,   769,
      1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577};
  static constexpr std::array<uint8_t, 30> kDistExtra = {
      0, 0, 0, 0, 1, 1, 2, 2,  3,  3,  4,  4,  5,  5,  6,
      6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13};
  static constexpr std::array<uint8_t, 19> kCodeLengthOrder = {
      16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15};

  out->clear();
  out->reserve(expected_uncompressed_size);

  BitReader br(src, src_len);
  bool is_final_block = false;

  while (!is_final_block) {
    uint32_t bfinal = 0;
    uint32_t btype = 0;
    if (!br.ReadBits(1, &bfinal) || !br.ReadBits(2, &btype)) {
      *out_error = "Flujo DEFLATE truncado en cabecera de bloque.";
      return false;
    }
    is_final_block = (bfinal != 0);

    if (btype == 0) {
      // Stored block
      uint8_t hdr[4] = {0};
      if (!br.ReadAlignedBytes(hdr, 4)) {
        *out_error = "Bloque sin comprimir truncado.";
        return false;
      }
      const uint16_t len = ReadLe16(hdr);
      const uint16_t nlen = ReadLe16(hdr + 2);
      if (static_cast<uint16_t>(~nlen) != len) {
        *out_error = "Complemento NLEN inválido en bloque DEFLATE.";
        return false;
      }
      const size_t old_sz = out->size();
      out->resize(old_sz + len);
      if (len > 0 && !br.ReadAlignedBytes(out->data() + old_sz, len)) {
        *out_error = "Datos truncados en bloque almacenado.";
        return false;
      }
    } else if (btype == 1 || btype == 2) {
      HuffmanTable lit_len_table{};
      HuffmanTable dist_table{};

      if (btype == 1) {
        std::array<uint8_t, kMaxLitLenCodes> fixed_lit{};
        for (int i = 0; i <= 143; ++i) fixed_lit[i] = 8;
        for (int i = 144; i <= 255; ++i) fixed_lit[i] = 9;
        for (int i = 256; i <= 279; ++i) fixed_lit[i] = 7;
        for (int i = 280; i <= 287; ++i) fixed_lit[i] = 8;

        std::array<uint8_t, kMaxDistCodes> fixed_dist{};
        fixed_dist.fill(5);

        BuildHuffmanTable(fixed_lit.data(), kMaxLitLenCodes, &lit_len_table);
        BuildHuffmanTable(fixed_dist.data(), kMaxDistCodes, &dist_table);
      } else {
        uint32_t hlit_raw = 0;
        uint32_t hdist_raw = 0;
        uint32_t hclen_raw = 0;
        if (!br.ReadBits(5, &hlit_raw) || !br.ReadBits(5, &hdist_raw) ||
            !br.ReadBits(4, &hclen_raw)) {
          *out_error = "Cabecera Huffman dinámica truncada.";
          return false;
        }
        const int hlit = static_cast<int>(hlit_raw) + 257;
        const int hdist = static_cast<int>(hdist_raw) + 1;
        const int hclen = static_cast<int>(hclen_raw) + 4;
        if (hlit > 286 || hdist > 30) {
          *out_error = "Parámetros HLIT/HDIST fuera de rango.";
          return false;
        }

        std::array<uint8_t, 19> code_lengths{};
        for (int i = 0; i < hclen; ++i) {
          uint32_t cl = 0;
          if (!br.ReadBits(3, &cl)) {
            *out_error = "Longitudes de árbol de códigos truncadas.";
            return false;
          }
          code_lengths[kCodeLengthOrder[i]] = static_cast<uint8_t>(cl);
        }

        HuffmanTable code_len_table{};
        if (!BuildHuffmanTable(code_lengths.data(), 19, &code_len_table)) {
          *out_error = "Árbol de longitudes de código inválido.";
          return false;
        }

        std::array<uint8_t, kMaxLitLenCodes + kMaxDistCodes> unpacked{};
        const int total_codes = hlit + hdist;
        int idx = 0;
        while (idx < total_codes) {
          int sym = 0;
          if (!br.DecodeSymbol(code_len_table, &sym)) {
            *out_error = "Error decodificando símbolo de árbol dinámico.";
            return false;
          }
          if (sym < 16) {
            unpacked[idx++] = static_cast<uint8_t>(sym);
          } else {
            uint8_t repeat_val = 0;
            int repeat_count = 0;
            if (sym == 16) {
              if (idx == 0) {
                *out_error = "Repetición inválida al inicio del árbol.";
                return false;
              }
              uint32_t extra = 0;
              if (!br.ReadBits(2, &extra)) return false;
              repeat_val = unpacked[idx - 1];
              repeat_count = 3 + static_cast<int>(extra);
            } else if (sym == 17) {
              uint32_t extra = 0;
              if (!br.ReadBits(3, &extra)) return false;
              repeat_count = 3 + static_cast<int>(extra);
            } else if (sym == 18) {
              uint32_t extra = 0;
              if (!br.ReadBits(7, &extra)) return false;
              repeat_count = 11 + static_cast<int>(extra);
            } else {
              return false;
            }
            if (idx + repeat_count > total_codes) {
              *out_error = "Desborde de repetición en árbol Huffman.";
              return false;
            }
            for (int r = 0; r < repeat_count; ++r) {
              unpacked[idx++] = repeat_val;
            }
          }
        }

        if (!BuildHuffmanTable(unpacked.data(), hlit, &lit_len_table) ||
            !BuildHuffmanTable(unpacked.data() + hlit, hdist, &dist_table)) {
          *out_error = "Árbol Huffman dinámico corrupto.";
          return false;
        }
      }

      while (true) {
        int sym = 0;
        if (!br.DecodeSymbol(lit_len_table, &sym)) {
          *out_error = "Error decodificando flujo literal/longitud.";
          return false;
        }
        if (sym < 256) {
          out->push_back(static_cast<uint8_t>(sym));
        } else if (sym == 256) {
          break;  // End of block
        } else {
          const int len_idx = sym - 257;
          if (len_idx < 0 || len_idx >= 29) {
            *out_error = "Código de longitud inválido.";
            return false;
          }
          uint32_t len_extra_val = 0;
          if (kLenExtra[len_idx] > 0 &&
              !br.ReadBits(kLenExtra[len_idx], &len_extra_val)) {
            return false;
          }
          const size_t match_len =
              static_cast<size_t>(kLenBase[len_idx]) + len_extra_val;

          int dist_sym = 0;
          if (!br.DecodeSymbol(dist_table, &dist_sym) || dist_sym < 0 ||
              dist_sym >= 30) {
            *out_error = "Código de distancia inválido.";
            return false;
          }
          uint32_t dist_extra_val = 0;
          if (kDistExtra[dist_sym] > 0 &&
              !br.ReadBits(kDistExtra[dist_sym], &dist_extra_val)) {
            return false;
          }
          const size_t match_dist =
              static_cast<size_t>(kDistBase[dist_sym]) + dist_extra_val;
          if (match_dist == 0 || match_dist > out->size()) {
            *out_error = "Distancia LZ77 fuera de ventana.";
            return false;
          }

          const size_t start_pos = out->size() - match_dist;
          for (size_t i = 0; i < match_len; ++i) {
            const uint8_t b = (*out)[start_pos + i];
            out->push_back(b);
          }
        }
      }
    } else {
      *out_error = "Tipo de bloque DEFLATE reservado (3) inválido.";
      return false;
    }
  }

  return true;
}

}  // namespace

uint32_t ComputeCrc32(const uint8_t* data, size_t length) {
  const auto& table = GetCrc32Table();
  uint32_t crc = 0xFFFFFFFFu;
  for (size_t i = 0; i < length; ++i) {
    crc = table[(crc ^ data[i]) & 0xFFu] ^ (crc >> 8);
  }
  return crc ^ 0xFFFFFFFFu;
}

bool ParseZipCentralDirectory(const uint8_t* zip_bytes,
                              size_t zip_size,
                              std::vector<ZipEntryView>* out_entries,
                              std::string* out_error) {
  out_entries->clear();
  if (zip_size < 22) {
    *out_error = "Archivo ZIP demasiado pequeño.";
    return false;
  }

  const size_t max_back = std::min<size_t>(zip_size, 22 + 65535);
  size_t eocd_pos = zip_size;
  for (size_t back = 22; back <= max_back; ++back) {
    const size_t idx = zip_size - back;
    if (ReadLe32(zip_bytes + idx) == 0x06054B50u) {
      eocd_pos = idx;
      break;
    }
  }

  if (eocd_pos == zip_size) {
    *out_error = "No se encontró End of Central Directory (EOCD) en el ZIP.";
    return false;
  }

  uint64_t total_entries = ReadLe16(zip_bytes + eocd_pos + 10);
  uint64_t cd_size = ReadLe32(zip_bytes + eocd_pos + 12);
  uint64_t cd_offset = ReadLe32(zip_bytes + eocd_pos + 16);

  // Soporte Zip64 EOCD Locator (0x07064B50) si algún campo es 0xFFFF / 0xFFFFFFFF
  if (eocd_pos >= 20 && ReadLe32(zip_bytes + eocd_pos - 20) == 0x07064B50u) {
    const uint64_t z64_eocd_off = ReadLe64(zip_bytes + eocd_pos - 12);
    if (z64_eocd_off + 56 <= zip_size &&
        ReadLe32(zip_bytes + z64_eocd_off) == 0x06064B50u) {
      total_entries = ReadLe64(zip_bytes + z64_eocd_off + 32);
      cd_size = ReadLe64(zip_bytes + z64_eocd_off + 40);
      cd_offset = ReadLe64(zip_bytes + z64_eocd_off + 48);
    }
  }

  if (cd_offset + cd_size > zip_size) {
    *out_error = "Directorio central fuera de los límites del archivo ZIP.";
    return false;
  }

  out_entries->reserve(static_cast<size_t>(total_entries));
  size_t cursor = static_cast<size_t>(cd_offset);
  const size_t cd_end = static_cast<size_t>(cd_offset + cd_size);

  for (uint64_t i = 0; i < total_entries && cursor < cd_end; ++i) {
    if (cursor + 46 > cd_end ||
        ReadLe32(zip_bytes + cursor) != 0x02014B50u) {
      *out_error = "Firma inválida en entrada del Directorio Central.";
      return false;
    }

    const uint16_t method = ReadLe16(zip_bytes + cursor + 10);
    const uint32_t crc32 = ReadLe32(zip_bytes + cursor + 16);
    uint64_t comp_size = ReadLe32(zip_bytes + cursor + 20);
    uint64_t uncomp_size = ReadLe32(zip_bytes + cursor + 24);
    const uint16_t name_len = ReadLe16(zip_bytes + cursor + 28);
    const uint16_t extra_len = ReadLe16(zip_bytes + cursor + 30);
    const uint16_t comment_len = ReadLe16(zip_bytes + cursor + 32);
    const uint32_t ext_attr = ReadLe32(zip_bytes + cursor + 38);
    uint64_t local_hdr_off = ReadLe32(zip_bytes + cursor + 42);

    if (cursor + 46 + name_len + extra_len + comment_len > cd_end) {
      *out_error = "Entrada truncada en el Directorio Central.";
      return false;
    }

    const char* name_ptr =
        reinterpret_cast<const char*>(zip_bytes + cursor + 46);
    std::string filename(name_ptr, name_len);

    // Extra field Zip64 (0x0001)
    const uint8_t* extra_ptr = zip_bytes + cursor + 46 + name_len;
    size_t ex_pos = 0;
    while (ex_pos + 4 <= extra_len) {
      const uint16_t header_id = ReadLe16(extra_ptr + ex_pos);
      const uint16_t data_sz = ReadLe16(extra_ptr + ex_pos + 2);
      ex_pos += 4;
      if (ex_pos + data_sz > extra_len) break;
      if (header_id == 0x0001) {
        size_t zpos = 0;
        if (uncomp_size == 0xFFFFFFFFull && zpos + 8 <= data_sz) {
          uncomp_size = ReadLe64(extra_ptr + ex_pos + zpos);
          zpos += 8;
        }
        if (comp_size == 0xFFFFFFFFull && zpos + 8 <= data_sz) {
          comp_size = ReadLe64(extra_ptr + ex_pos + zpos);
          zpos += 8;
        }
        if (local_hdr_off == 0xFFFFFFFFull && zpos + 8 <= data_sz) {
          local_hdr_off = ReadLe64(extra_ptr + ex_pos + zpos);
        }
      }
      ex_pos += data_sz;
    }

    if (local_hdr_off + 30 > zip_size ||
        ReadLe32(zip_bytes + local_hdr_off) != 0x04034B50u) {
      *out_error = "Local File Header inválido en el archivo ZIP.";
      return false;
    }
    const uint16_t local_name_len = ReadLe16(zip_bytes + local_hdr_off + 26);
    const uint16_t local_extra_len = ReadLe16(zip_bytes + local_hdr_off + 28);
    const uint64_t payload_off =
        local_hdr_off + 30ull + local_name_len + local_extra_len;
    if (payload_off + comp_size > zip_size) {
      *out_error = "Payload comprimido fuera de límites del ZIP.";
      return false;
    }

    const bool is_dir =
        (!filename.empty() &&
         (filename.back() == '/' || filename.back() == '\\')) ||
        ((ext_attr & 0x10u) != 0 && uncomp_size == 0);

    ZipEntryView view;
    view.filename_utf8 = std::move(filename);
    view.compression_method = method;
    view.expected_crc32 = crc32;
    view.compressed_size = comp_size;
    view.uncompressed_size = uncomp_size;
    view.data_offset = payload_off;
    view.is_directory = is_dir;
    out_entries->push_back(std::move(view));

    cursor += 46 + name_len + extra_len + comment_len;
  }

  return true;
}

bool DecompressZipEntry(const uint8_t* zip_bytes,
                        size_t zip_size,
                        const ZipEntryView& entry,
                        std::vector<uint8_t>* out_data,
                        std::string* out_error) {
  if (entry.data_offset + entry.compressed_size > zip_size) {
    *out_error = "Rango de entrada fuera del archivo ZIP.";
    return false;
  }

  const uint8_t* payload = zip_bytes + entry.data_offset;
  if (entry.compression_method == 0) {
    out_data->assign(payload,
                     payload + static_cast<size_t>(entry.compressed_size));
  } else if (entry.compression_method == 8) {
    if (!InflateRawDeflate(payload,
                           static_cast<size_t>(entry.compressed_size),
                           static_cast<size_t>(entry.uncompressed_size),
                           out_data,
                           out_error)) {
      return false;
    }
  } else {
    *out_error = "Método de compresión ZIP no soportado: " +
                 std::to_string(entry.compression_method);
    return false;
  }

  if (out_data->size() != entry.uncompressed_size) {
    *out_error = "Tamaño descomprimido no coincide con el esperado.";
    return false;
  }

  const uint32_t actual_crc = ComputeCrc32(out_data->data(), out_data->size());
  if (actual_crc != entry.expected_crc32) {
    *out_error = "CRC-32 inválido tras descomprimir " + entry.filename_utf8;
    return false;
  }

  return true;
}

}  // namespace caja4u_zip
