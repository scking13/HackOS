/*
 * HackOS thin CLI frontend for unmodified upstream miniz 3.0.2
 * Usage:
 *   unzip -l archive.zip             (list entries)
 *   unzip archive.zip                (extract all entries to HackFS)
 *   unzip -c out.zip file1 file2...  (create zip from HackFS files)
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "miniz.h"

static uint8_t *load_file_all(const char *path, size_t *out_sz) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz < 0) { fclose(f); return NULL; }
    uint8_t *buf = (uint8_t *)malloc((size_t)(sz ? sz : 1));
    if (!buf) { fclose(f); return NULL; }
    if (sz > 0) *out_sz = fread(buf, 1, (size_t)sz, f);
    else *out_sz = 0;
    fclose(f);
    return buf;
}

static void sanitize_name(const char *src, char *dst, size_t max_len) {
    const char *base = strrchr(src, '/');
    base = base ? base + 1 : src;
    const char *bs = strrchr(base, '\\');
    if (bs) base = bs + 1;
    strncpy(dst, base, max_len - 1);
    dst[max_len - 1] = '\0';
}

int main(int argc, char **argv) {
    if (argc < 2) {
        puts("Usage: unzip [-l] archive.zip | unzip -c out.zip file...");
        return 1;
    }

    /* Create mode */
    if (strcmp(argv[1], "-c") == 0) {
        if (argc < 4) {
            puts("Usage: unzip -c out.zip file1 [file2...]");
            return 1;
        }
        mz_zip_archive za;
        memset(&za, 0, sizeof(za));
        if (!mz_zip_writer_init_heap(&za, 0, 4096)) {
            fprintf(stderr, "unzip: writer init failed\n");
            return 1;
        }
        for (int i = 3; i < argc; i++) {
            size_t sz = 0;
            uint8_t *data = load_file_all(argv[i], &sz);
            if (!data) {
                fprintf(stderr, "unzip: cannot read %s\n", argv[i]);
                mz_zip_writer_end(&za);
                return 1;
            }
            if (!mz_zip_writer_add_mem(&za, argv[i], data, sz, MZ_DEFAULT_COMPRESSION)) {
                fprintf(stderr, "unzip: add failed: %s\n", argv[i]);
                free(data);
                mz_zip_writer_end(&za);
                return 1;
            }
            free(data);
            printf("  added: %s (%u B)\n", argv[i], (unsigned)sz);
        }
        void *zbuf = NULL;
        size_t zsz = 0;
        if (!mz_zip_writer_finalize_heap_archive(&za, &zbuf, &zsz)) {
            fprintf(stderr, "unzip: finalize failed\n");
            mz_zip_writer_end(&za);
            return 1;
        }
        FILE *out = fopen(argv[2], "wb");
        if (!out) {
            fprintf(stderr, "unzip: cannot write %s\n", argv[2]);
            mz_free(zbuf);
            mz_zip_writer_end(&za);
            return 1;
        }
        fwrite(zbuf, 1, zsz, out);
        fclose(out);
        mz_free(zbuf);
        mz_zip_writer_end(&za);
        printf("Created %s (%u B)\n", argv[2], (unsigned)zsz);
        return 0;
    }

    int list_only = 0;
    const char *zip_path = argv[1];
    if (strcmp(argv[1], "-l") == 0) {
        if (argc < 3) { puts("Usage: unzip -l archive.zip"); return 1; }
        list_only = 1;
        zip_path = argv[2];
    }

    size_t zsz = 0;
    uint8_t *zbuf = load_file_all(zip_path, &zsz);
    if (!zbuf) {
        fprintf(stderr, "unzip: cannot open %s\n", zip_path);
        return 1;
    }

    mz_zip_archive za;
    memset(&za, 0, sizeof(za));
    if (!mz_zip_reader_init_mem(&za, zbuf, zsz, 0)) {
        fprintf(stderr, "unzip: invalid zip: %s\n", zip_path);
        free(zbuf);
        return 1;
    }

    mz_uint num = mz_zip_reader_get_num_files(&za);
    printf("Archive: %s (%u entries)\n", zip_path, (unsigned)num);
    for (mz_uint i = 0; i < num; i++) {
        mz_zip_archive_file_stat st;
        if (!mz_zip_reader_file_stat(&za, i, &st)) continue;
        if (list_only || st.m_is_directory) {
            printf("  %8u  %s\n", (unsigned)st.m_uncomp_size, st.m_filename);
            continue;
        }
        size_t usz = 0;
        void *ubuf = mz_zip_reader_extract_to_heap(&za, i, &usz, 0);
        if (!ubuf) {
            fprintf(stderr, "  [ERR] %s\n", st.m_filename);
            continue;
        }
        char out_name[32];
        sanitize_name(st.m_filename, out_name, sizeof(out_name));
        FILE *of = fopen(out_name, "wb");
        if (of) {
            fwrite(ubuf, 1, usz, of);
            fclose(of);
            printf("  extracted: %s (%u B)\n", out_name, (unsigned)usz);
        } else {
            fprintf(stderr, "  [ERR write] %s\n", out_name);
        }
        mz_free(ubuf);
    }

    mz_zip_reader_end(&za);
    free(zbuf);
    return 0;
}
