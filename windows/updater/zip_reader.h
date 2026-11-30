#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace caja4u_zip {

struct ZipEntryView {
  std::string filename_utf8;
  uint16_t compression_method = 0;
  uint32_t expected_crc32 = 0;
  uint64_t compressed_size = 0;
  uint64_t uncompressed_size = 0;
  uint64_t data_offset = 0;
  bool is_directory = false;
};

uint32_t ComputeCrc32(const uint8_t* data, size_t length);

bool ParseZipCentralDirectory(const uint8_t* zip_bytes,
                              size_t zip_size,
                              std::vector<ZipEntryView>* out_entries,
                              std::string* out_error);

bool DecompressZipEntry(const uint8_t* zip_bytes,
                        size_t zip_size,
                        const ZipEntryView& entry,
                        std::vector<uint8_t>* out_data,
                        std::string* out_error);

}  // namespace caja4u_zip
