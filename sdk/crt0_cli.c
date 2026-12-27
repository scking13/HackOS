/*
 * HackOS 95 SDK - Standard C CLI Startup Trampoline (sdk/crt0_cli.c)
 * Allows unmodified upstream C programs with `int main(int argc, char **argv)`
 * to build directly as HackOS CLI .hpk packages.
 */
#include "hacklibc.h"

extern int main(int argc, char **argv);

int app_main(const HackABI *os, int argc, char **argv) {
    hacklibc_init(os);
    int rc = 0;
    if (setjmp(g_exit_jmp) == 0) {
        g_exit_armed = 1;
        rc = main(argc, argv);
        g_exit_armed = 0;
    } else {
        g_exit_armed = 0;
        rc = g_exit_code;
    }
    hacklibc_shutdown_cli();
    return rc;
}
