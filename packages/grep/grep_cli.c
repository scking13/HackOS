/*
 * HackOS thin POSIX-style grep frontend for unmodified upstream tiny-regex-c
 * Usage: grep [-i] [-n] [-v] [-c] pattern file...
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include "re.h"

static void str_lower_copy(const char *src, char *dst, size_t max_len) {
    size_t i = 0;
    for (; src[i] && i < max_len - 1; i++) dst[i] = (char)tolower((uint8_t)src[i]);
    dst[i] = '\0';
}

int main(int argc, char **argv) {
    int opt_i = 0, opt_n = 0, opt_v = 0, opt_c = 0;
    int ai = 1;
    while (ai < argc && argv[ai][0] == '-' && argv[ai][1] != '\0') {
        for (const char *p = argv[ai] + 1; *p; p++) {
            if (*p == 'i') opt_i = 1;
            else if (*p == 'n') opt_n = 1;
            else if (*p == 'v') opt_v = 1;
            else if (*p == 'c') opt_c = 1;
            else { fprintf(stderr, "grep: unknown flag -%c\n", *p); return 2; }
        }
        ai++;
    }
    if (ai + 1 >= argc) {
        puts("Usage: grep [-i] [-n] [-v] [-c] pattern file...");
        return 2;
    }

    char pat_buf[256];
    const char *pat = argv[ai++];
    if (opt_i) {
        str_lower_copy(pat, pat_buf, sizeof(pat_buf));
        pat = pat_buf;
    }
    re_t rx = re_compile(pat);
    if (!rx) {
        fprintf(stderr, "grep: invalid pattern\n");
        return 2;
    }

    int multi = (argc - ai) > 1;
    int any_match = 0;
    for (; ai < argc; ai++) {
        FILE *f = fopen(argv[ai], "r");
        if (!f) {
            fprintf(stderr, "grep: cannot open %s\n", argv[ai]);
            continue;
        }
        char line[512];
        char low[512];
        int lno = 0, matches = 0;
        while (fgets(line, sizeof(line), f)) {
            lno++;
            size_t len = strlen(line);
            while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) line[--len] = '\0';
            const char *hay = line;
            if (opt_i) {
                str_lower_copy(line, low, sizeof(low));
                hay = low;
            }
            int mlen = 0;
            int hit = (re_matchp(rx, hay, &mlen) >= 0);
            if (opt_v) hit = !hit;
            if (hit) {
                matches++;
                any_match = 1;
                if (!opt_c) {
                    if (multi) printf("%s:", argv[ai]);
                    if (opt_n) printf("%d:", lno);
                    puts(line);
                }
            }
        }
        if (opt_c) {
            if (multi) printf("%s:", argv[ai]);
            printf("%d\n", matches);
        }
        fclose(f);
    }
    return any_match ? 0 : 1;
}
