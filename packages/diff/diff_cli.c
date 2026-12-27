/*
 * HackOS thin unified diff CLI frontend for unmodified upstream kristapsdz/libdiff
 * Usage: diff file1 file2
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "diff.h"

static char **read_lines(const char *path, size_t *out_count, char **out_buf) {
    FILE *f = fopen(path, "r");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz < 0) { fclose(f); return NULL; }
    char *buf = (char *)malloc((size_t)sz + 2);
    if (!buf) { fclose(f); return NULL; }
    size_t rd = sz > 0 ? fread(buf, 1, (size_t)sz, f) : 0;
    fclose(f);
    buf[rd] = '\0';

    size_t cap = 64, n = 0;
    char **lines = (char **)malloc(cap * sizeof(char *));
    if (!lines) { free(buf); return NULL; }

    char *p = buf;
    while (*p) {
        if (n >= cap) {
            cap *= 2;
            char **nl = (char **)realloc(lines, cap * sizeof(char *));
            if (!nl) break;
            lines = nl;
        }
        lines[n++] = p;
        char *eol = strchr(p, '\n');
        if (!eol) break;
        if (eol > p && eol[-1] == '\r') eol[-1] = '\0';
        *eol = '\0';
        p = eol + 1;
    }
    *out_buf = buf;
    *out_count = n;
    return lines;
}

static int cmp_str_ptr(const void *a, const void *b) {
    return strcmp(*(const char *const *)a, *(const char *const *)b) == 0;
}

int main(int argc, char **argv) {
    if (argc < 3) {
        puts("Usage: diff file1 file2");
        return 2;
    }
    char *b1 = NULL, *b2 = NULL;
    size_t n1 = 0, n2 = 0;
    char **l1 = read_lines(argv[1], &n1, &b1);
    if (!l1) { fprintf(stderr, "diff: cannot open %s\n", argv[1]); return 2; }
    char **l2 = read_lines(argv[2], &n2, &b2);
    if (!l2) { free(l1); free(b1); fprintf(stderr, "diff: cannot open %s\n", argv[2]); return 2; }

    struct diff d;
    memset(&d, 0, sizeof(d));
    if (!diff(&d, cmp_str_ptr, sizeof(char *), l1, n1, l2, n2)) {
        fprintf(stderr, "diff: out of memory\n");
        free(l1); free(b1); free(l2); free(b2);
        return 2;
    }

    int changed = 0;
    for (size_t i = 0; i < d.sessz; i++) {
        if (d.ses[i].type != DIFF_COMMON) { changed = 1; break; }
    }
    if (changed) {
        printf("--- %s\n+++ %s\n", argv[1], argv[2]);
        for (size_t i = 0; i < d.sessz; i++) {
            const char *s = *(const char *const *)d.ses[i].e;
            if (d.ses[i].type == DIFF_DELETE) printf("-%s\n", s);
            else if (d.ses[i].type == DIFF_ADD) printf("+%s\n", s);
            else printf(" %s\n", s);
        }
    }

    free(d.ses);
    free(d.lcs);
    free(l1); free(b1);
    free(l2); free(b2);
    return changed ? 1 : 0;
}
