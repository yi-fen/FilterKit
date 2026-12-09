#ifndef FK_ZIP_INFLATE_H
#define FK_ZIP_INFLATE_H
#include <stddef.h>
#include <stdint.h>
int fk_extract_zip_entry(int input_fd, uint64_t input_offset, uint64_t compressed_size,
                          int output_fd, uint64_t expected_size, uint32_t expected_crc,
                          int compression_method);
#endif
