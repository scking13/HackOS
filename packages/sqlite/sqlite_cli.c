/*
 * HackOS 95 - SQLite 3.46.0 HackFS VFS Adapter + CLI
 * Compiles official unmodified sqlite3.c amalgamation with SQLITE_OS_OTHER=1.
 * Usage:
 *   sqlite mydb.db "CREATE TABLE t(x INT); INSERT INTO t VALUES(42); SELECT * FROM t;"
 *   sqlite :memory: "SELECT 6 * 7;"
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
#include "sqlite3.h"

typedef struct {
    sqlite3_file base;
    char name[64];
    uint8_t *buf;
    size_t len;
    size_t cap;
    int dirty;
} HfsFile;

static int hfs_close(sqlite3_file *id) {
    HfsFile *f = (HfsFile *)id;
    if (f->dirty && f->name[0]) {
        FILE *fp = fopen(f->name, "wb");
        if (fp) {
            if (f->len > 0) fwrite(f->buf, 1, f->len, fp);
            fclose(fp);
        }
        f->dirty = 0;
    }
    free(f->buf);
    f->buf = NULL;
    f->len = 0;
    f->cap = 0;
    return SQLITE_OK;
}

static int hfs_read(sqlite3_file *id, void *out, int amt, sqlite3_int64 off) {
    HfsFile *f = (HfsFile *)id;
    if (off < 0) return SQLITE_IOERR_READ;
    size_t o = (size_t)off;
    if (o >= f->len) {
        memset(out, 0, (size_t)amt);
        return SQLITE_IOERR_SHORT_READ;
    }
    size_t avail = f->len - o;
    if (avail >= (size_t)amt) {
        memcpy(out, f->buf + o, (size_t)amt);
        return SQLITE_OK;
    }
    memcpy(out, f->buf + o, avail);
    memset((uint8_t *)out + avail, 0, (size_t)amt - avail);
    return SQLITE_IOERR_SHORT_READ;
}

static int hfs_write(sqlite3_file *id, const void *src, int amt, sqlite3_int64 off) {
    HfsFile *f = (HfsFile *)id;
    if (off < 0 || amt < 0) return SQLITE_IOERR_WRITE;
    size_t end = (size_t)off + (size_t)amt;
    if (end > f->cap) {
        size_t ncap = f->cap ? f->cap * 2 : 4096;
        while (ncap < end) ncap *= 2;
        uint8_t *nb = (uint8_t *)realloc(f->buf, ncap);
        if (!nb) return SQLITE_NOMEM;
        if (ncap > f->cap) memset(nb + f->cap, 0, ncap - f->cap);
        f->buf = nb;
        f->cap = ncap;
    }
    memcpy(f->buf + (size_t)off, src, (size_t)amt);
    if (end > f->len) f->len = end;
    f->dirty = 1;
    return SQLITE_OK;
}

static int hfs_truncate(sqlite3_file *id, sqlite3_int64 sz) {
    HfsFile *f = (HfsFile *)id;
    if (sz < 0) return SQLITE_IOERR_TRUNCATE;
    if ((size_t)sz < f->len) f->len = (size_t)sz;
    f->dirty = 1;
    return SQLITE_OK;
}

static int hfs_sync(sqlite3_file *id, int flags) {
    (void)flags;
    HfsFile *f = (HfsFile *)id;
    if (f->dirty && f->name[0]) {
        FILE *fp = fopen(f->name, "wb");
        if (!fp) return SQLITE_IOERR_FSYNC;
        if (f->len > 0) fwrite(f->buf, 1, f->len, fp);
        fclose(fp);
        f->dirty = 0;
    }
    return SQLITE_OK;
}

static int hfs_file_size(sqlite3_file *id, sqlite3_int64 *out) {
    *out = (sqlite3_int64)((HfsFile *)id)->len;
    return SQLITE_OK;
}

static int hfs_lock(sqlite3_file *id, int e) { (void)id;(void)e; return SQLITE_OK; }
static int hfs_unlock(sqlite3_file *id, int e) { (void)id;(void)e; return SQLITE_OK; }
static int hfs_check_lock(sqlite3_file *id, int *out) { (void)id; *out = 0; return SQLITE_OK; }
static int hfs_ctrl(sqlite3_file *id, int op, void *arg) { (void)id;(void)op;(void)arg; return SQLITE_NOTFOUND; }
static int hfs_sector_size(sqlite3_file *id) { (void)id; return 512; }
static int hfs_dev_chars(sqlite3_file *id) { (void)id; return 0; }

static const sqlite3_io_methods g_hfs_io = {
    1, hfs_close, hfs_read, hfs_write, hfs_truncate, hfs_sync, hfs_file_size,
    hfs_lock, hfs_unlock, hfs_check_lock, hfs_ctrl, hfs_sector_size, hfs_dev_chars
};

static int vfs_open(sqlite3_vfs *vfs, const char *name, sqlite3_file *id, int flags, int *out_flags) {
    (void)vfs;
    HfsFile *f = (HfsFile *)id;
    memset(f, 0, sizeof(*f));
    f->base.pMethods = &g_hfs_io;
    if (name && name[0]) {
        strncpy(f->name, name, sizeof(f->name) - 1);
        FILE *fp = fopen(f->name, "rb");
        if (fp) {
            fseek(fp, 0, SEEK_END);
            long sz = ftell(fp);
            fseek(fp, 0, SEEK_SET);
            if (sz > 0) {
                f->cap = (size_t)sz;
                f->buf = (uint8_t *)malloc(f->cap);
                if (!f->buf) { fclose(fp); return SQLITE_NOMEM; }
                f->len = fread(f->buf, 1, (size_t)sz, fp);
            }
            fclose(fp);
        } else if (!(flags & SQLITE_OPEN_CREATE)) {
            return SQLITE_CANTOPEN;
        }
    }
    if (out_flags) *out_flags = flags;
    return SQLITE_OK;
}

static int vfs_delete(sqlite3_vfs *vfs, const char *name, int sync) {
    (void)vfs;(void)sync;
    return (name && remove(name) == 0) ? SQLITE_OK : SQLITE_IOERR_DELETE;
}

static int vfs_access(sqlite3_vfs *vfs, const char *name, int flags, int *out) {
    (void)vfs;(void)flags;
    FILE *fp = name ? fopen(name, "rb") : NULL;
    if (fp) { fclose(fp); *out = 1; } else { *out = 0; }
    return SQLITE_OK;
}

static int vfs_fullpath(sqlite3_vfs *vfs, const char *in, int out_len, char *out) {
    (void)vfs;
    strncpy(out, in ? in : "", (size_t)out_len - 1);
    out[out_len - 1] = '\0';
    return SQLITE_OK;
}

static int vfs_rand(sqlite3_vfs *vfs, int n, char *out) {
    (void)vfs;
    for (int i = 0; i < n; i++) out[i] = (char)(rand() & 0xFF);
    return n;
}

static int vfs_sleep(sqlite3_vfs *vfs, int usec) { (void)vfs; return usec; }
static int vfs_curtime(sqlite3_vfs *vfs, double *out) {
    (void)vfs;
    *out = 2440587.5 + (double)time(NULL) / 86400.0;
    return SQLITE_OK;
}

static sqlite3_vfs g_hfs_vfs = {
    1, sizeof(HfsFile), 64, NULL, "hackfs", NULL,
    vfs_open, vfs_delete, vfs_access, vfs_fullpath,
    NULL, NULL, NULL, NULL, vfs_rand, vfs_sleep, vfs_curtime, NULL
};

int sqlite3_os_init(void) { return sqlite3_vfs_register(&g_hfs_vfs, 1); }
int sqlite3_os_end(void) { return SQLITE_OK; }

static int exec_cb(void *ctx, int cols, char **vals, char **names) {
    (void)ctx;(void)names;
    for (int i = 0; i < cols; i++) {
        if (i > 0) putchar('|');
        fputs(vals[i] ? vals[i] : "NULL", stdout);
    }
    putchar('\n');
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 3) {
        puts("Usage: sqlite <db_file|:memory:> \"SQL statement\"");
        return 1;
    }
    if (sqlite3_initialize() != SQLITE_OK) {
        fprintf(stderr, "sqlite: init failed\n");
        return 1;
    }
    sqlite3 *db = NULL;
    if (sqlite3_open(argv[1], &db) != SQLITE_OK) {
        fprintf(stderr, "sqlite: open error: %s\n", db ? sqlite3_errmsg(db) : "OOM");
        if (db) sqlite3_close(db);
        return 1;
    }
    char *errmsg = NULL;
    int rc = sqlite3_exec(db, argv[2], exec_cb, NULL, &errmsg);
    if (rc != SQLITE_OK) {
        fprintf(stderr, "sqlite error: %s\n", errmsg ? errmsg : sqlite3_errmsg(db));
        sqlite3_free(errmsg);
    }
    sqlite3_close(db);
    return (rc == SQLITE_OK) ? 0 : 1;
}
