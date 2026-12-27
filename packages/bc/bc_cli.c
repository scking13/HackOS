/*
 * HackOS thin CLI frontend for unmodified upstream tinyexpr
 * Usage:
 *   bc "2^10 + sin(0)"
 *   bc -f exprs.bc
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "tinyexpr.h"

static int eval_line(const char *expr) {
    while (*expr == ' ' || *expr == '\t') expr++;
    if (!*expr || *expr == '#') return 0;
    int err = 0;
    double val = te_interp(expr, &err);
    if (err != 0) {
        fprintf(stderr, "bc: syntax error at column %d\n", err);
        return 1;
    }
    if (val == (double)(long long)val && val > -1e15 && val < 1e15) {
        printf("%lld\n", (long long)val);
    } else {
        printf("%.10g\n", val);
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        puts("Usage: bc \"expr\" | bc -f file");
        return 1;
    }
    if (strcmp(argv[1], "-f") == 0) {
        if (argc < 3) { puts("Usage: bc -f file"); return 1; }
        FILE *f = fopen(argv[2], "r");
        if (!f) { fprintf(stderr, "bc: cannot open %s\n", argv[2]); return 1; }
        char line[256];
        int rc = 0;
        while (fgets(line, sizeof(line), f)) {
            size_t n = strlen(line);
            while (n > 0 && (line[n - 1] == '\n' || line[n - 1] == '\r')) line[--n] = '\0';
            rc |= eval_line(line);
        }
        fclose(f);
        return rc;
    }

    char expr[512];
    expr[0] = '\0';
    for (int i = 1; i < argc; i++) {
        if (i > 1) strncat(expr, " ", sizeof(expr) - strlen(expr) - 1);
        strncat(expr, argv[i], sizeof(expr) - strlen(expr) - 1);
    }
    return eval_line(expr);
}
