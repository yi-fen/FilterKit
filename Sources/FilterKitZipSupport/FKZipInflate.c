#include "FKZipInflate.h"
#include <zlib.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>

#define FK_CHUNK (64 * 1024)
static int write_all(int fd, const unsigned char *p, size_t n) {
    while (n) {
        ssize_t w = write(fd, p, n);
        if (w < 0) { if (errno == EINTR) continue; return -1; }
        if (w == 0) return -1;
        p += (size_t)w; n -= (size_t)w;
    }
    return 0;
}
static int read_at(int fd, unsigned char *p, size_t n, uint64_t off) {
    size_t done = 0;
    while (done < n) {
        ssize_t r = pread(fd, p + done, n - done, (off_t)(off + done));
        if (r < 0) { if (errno == EINTR) continue; return -1; }
        if (r == 0) return -1;
        done += (size_t)r;
    }
    return 0;
}
int fk_extract_zip_entry(int in_fd, uint64_t in_off, uint64_t comp_size,
                         int out_fd, uint64_t expected_size, uint32_t expected_crc,
                         int method) {
    unsigned char input[FK_CHUNK], output[FK_CHUNK];
    uint64_t consumed = 0, produced = 0;
    uLong crc = crc32(0L, Z_NULL, 0);
    if (method == 0) {
        while (consumed < comp_size) {
            size_t n = (comp_size - consumed) > FK_CHUNK ? FK_CHUNK : (size_t)(comp_size - consumed);
            if (read_at(in_fd, input, n, in_off + consumed) || produced + n > expected_size || write_all(out_fd, input, n)) return -1;
            crc = crc32(crc, input, (uInt)n); consumed += n; produced += n;
        }
    } else if (method == 8) {
        z_stream zs; memset(&zs, 0, sizeof(zs));
        if (inflateInit2(&zs, -MAX_WBITS) != Z_OK) return -1;
        int status = Z_OK;
        while (status != Z_STREAM_END) {
            if (zs.avail_in == 0 && consumed < comp_size) {
                size_t n = (comp_size - consumed) > FK_CHUNK ? FK_CHUNK : (size_t)(comp_size - consumed);
                if (read_at(in_fd, input, n, in_off + consumed)) { inflateEnd(&zs); return -1; }
                consumed += n; zs.next_in = input; zs.avail_in = (uInt)n;
            }
            zs.next_out = output; zs.avail_out = FK_CHUNK;
            status = inflate(&zs, Z_NO_FLUSH);
            size_t made = FK_CHUNK - zs.avail_out;
            if (produced + made > expected_size || write_all(out_fd, output, made)) { inflateEnd(&zs); return -1; }
            crc = crc32(crc, output, (uInt)made); produced += made;
            if (status != Z_OK && status != Z_STREAM_END) { inflateEnd(&zs); return -1; }
            if (consumed == comp_size && zs.avail_in == 0 && status != Z_STREAM_END) { inflateEnd(&zs); return -1; }
        }
        int trailing = (consumed - zs.avail_in) != comp_size;
        inflateEnd(&zs);
        if (trailing) return -1;
    } else return -1;
    return produced == expected_size && (uint32_t)crc == expected_crc ? 0 : -1;
}
