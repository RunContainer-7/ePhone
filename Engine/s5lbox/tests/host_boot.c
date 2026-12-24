/*
 * host_boot.c
 * ePhone
 *
 * Optional host check for the vendored S5LBox engine. Not part of the iOS
 * target. Usage:
 *
 *   host_boot import|probe|provision|boot [seconds]
 *
 * Defaults: IPSW /root/iPhone1,2_3.1.3_7E18_Restore.ipsw,
 * firmware /root/s5fw, work /root/s5work.
 */

#include "s5l_iphone.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static double now_s(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

static double last_progress;

static void import_progress(void *ctx, int stage, int art,
                            uint64_t done, uint64_t total)
{
    (void)ctx;
    double t = now_s();
    if (t - last_progress < 2.0) return;
    last_progress = t;
    printf("  import stage=%d art=%d %llu/%llu\n", stage, art,
           (unsigned long long)done, (unsigned long long)total);
    fflush(stdout);
}

static void copy_progress(void *ctx, uint64_t done, uint64_t total)
{
    (void)ctx;
    double t = now_s();
    if (t - last_progress < 2.0) return;
    last_progress = t;
    printf("  provision %llu/%llu\n",
           (unsigned long long)done, (unsigned long long)total);
    fflush(stdout);
}

static void save_ppm(const char *path, const unsigned char *rgba, int w, int h)
{
    FILE *f = fopen(path, "wb");
    if (!f) return;
    fprintf(f, "P6\n%d %d\n255\n", w, h);
    for (long k = 0; k < (long)w * h; k++) fwrite(rgba + k * 4, 1, 3, f);
    fclose(f);
    printf("[saved %s]\n", path);
    fflush(stdout);
}

static long count_nonblack(const unsigned char *rgba, int w, int h)
{
    long n = 0;
    for (long k = 0; k < (long)w * h; k++) {
        if (rgba[k * 4] || rgba[k * 4 + 1] || rgba[k * 4 + 2]) n++;
    }
    return n;
}

int main(int argc, char **argv)
{
    const char *mode = argc > 1 ? argv[1] : "all";
    const char *ipsw = "/root/iPhone1,2_3.1.3_7E18_Restore.ipsw";
    const char *fw = "/root/s5fw";
    const char *work = "/root/s5work";
    char detail[1024];
    int ready = S5L_IPHONE_INCOMPLETE;

    if (!strcmp(mode, "import") || !strcmp(mode, "all")) {
        printf("import...\n");
        fflush(stdout);
        last_progress = 0;
        int r = s5l_iphone_import_ipsw(ipsw, fw, work, import_progress,
                                       NULL, NULL, NULL, detail, sizeof detail);
        printf("import rc=%d detail=%s\n", r, detail);
        fflush(stdout);
        if (r != 0) return 1;
    }
    if (!strcmp(mode, "probe") || !strcmp(mode, "all")) {
        ready = s5l_iphone_probe(fw, work, detail, sizeof detail);
        printf("probe=%d detail=%s\n", ready, detail);
        fflush(stdout);
    }
    if (!strcmp(mode, "provision") || !strcmp(mode, "all")) {
        ready = s5l_iphone_probe(fw, work, detail, sizeof detail);
        if (ready == S5L_IPHONE_NEEDS_WORK_IMAGE) {
            last_progress = 0;
            printf("provision...\n");
            fflush(stdout);
            int r = s5l_iphone_provision(fw, work, copy_progress, NULL,
                                         NULL, NULL, detail, sizeof detail);
            printf("provision rc=%d detail=%s\n", r, detail);
            fflush(stdout);
            if (r != 0) return 1;
            ready = s5l_iphone_probe(fw, work, detail, sizeof detail);
            printf("probe=%d detail=%s\n", ready, detail);
            fflush(stdout);
        }
        if (ready != S5L_IPHONE_READY) return 1;
    }
    if (!strcmp(mode, "boot") || !strcmp(mode, "all")) {
        s5l_iphone *p = s5l_iphone_create();
        char summary[256] = {0};
        double t0 = now_s();
        int r = s5l_iphone_start(p, fw, work, summary, sizeof summary,
                                 detail, sizeof detail);
        printf("start rc=%d summary=%s detail=%s (%.2fs)\n",
               r, summary, detail, now_s() - t0);
        fflush(stdout);
        if (r != 0) {
            s5l_iphone_destroy(p);
            return 1;
        }
        double budget = argc > 2 ? atof(argv[2]) : 45.0;
        double tstart = now_s();
        double last_report = tstart;
        size_t printed = 0;
        int frames = 0;
        long last_nonblack = -1;
        for (;;) {
            int st = s5l_iphone_run(p, 200000);
            const char *con = s5l_iphone_console(p);
            size_t clen = strlen(con);
            if (clen > printed) {
                size_t start = printed;
                if (clen - start > 3000) start = clen - 3000;
                fwrite(con + start, 1, clen - start, stdout);
                fflush(stdout);
                printed = clen;
            }
            double t = now_s();
            if (t - tstart >= budget) {
                printf("\n[budget reached]\n");
                break;
            }
            if (t - last_report >= 10.0) {
                last_report = t;
                unsigned char rgba[S5L_IPHONE_FRAME_RGBA_BYTES];
                int w = 0, h = 0;
                int fr = s5l_iphone_copy_rgba(p, rgba, sizeof rgba, &w, &h);
                long nz = fr == 0 ? count_nonblack(rgba, w, h) : 0;
                printf("\n[%.1fs %llu insns status=%s frame=%d %dx%d nonblack=%ld]\n",
                       t - tstart,
                       (unsigned long long)s5l_iphone_instructions(p),
                       s5l_iphone_status(p), fr, w, h, nz);
                fflush(stdout);
                if (fr == 0 && nz > 1000 && nz != last_nonblack && frames < 12) {
                    last_nonblack = nz;
                    char path[64];
                    snprintf(path, sizeof path, "/root/s5b_%ld.ppm",
                             (long)(t - tstart));
                    save_ppm(path, rgba, w, h);
                    frames++;
                }
            }
            if (st != S5L_IPHONE_RUNNING) {
                printf("\n[run ended st=%d status=%s after %llu insns]\n", st,
                       s5l_iphone_status(p),
                       (unsigned long long)s5l_iphone_instructions(p));
                break;
            }
        }
        unsigned char rgba[S5L_IPHONE_FRAME_RGBA_BYTES];
        int w = 0, h = 0;
        int fr = s5l_iphone_copy_rgba(p, rgba, sizeof rgba, &w, &h);
        long nz = fr == 0 ? count_nonblack(rgba, w, h) : 0;
        printf("\nFINAL insns=%llu status=%s frame=%d nonblack=%ld elapsed=%.1fs\n",
               (unsigned long long)s5l_iphone_instructions(p),
               s5l_iphone_status(p), fr, nz, now_s() - tstart);
        if (fr == 0) save_ppm("/root/s5final.ppm", rgba, w, h);
        s5l_iphone_destroy(p);
    }
    return 0;
}
