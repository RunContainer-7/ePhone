/*
 * s5l_iphone.h
 * ePhone
 *
 * Small C API around the vendored S5LBox engine (MIT) for the iPhone tile:
 * import an iPhone 3G 3.1.3 (7E18) IPSW, build a writable root filesystem,
 * start the emulated S5L8900 machine, run it and read its screen, console,
 * touch and buttons.
 *
 * The upstream S5LBox code lives in core/, app/ and tools/ beside this file.
 * This wrapper is ePhone's own code and adds no emulator logic of its own.
 *
 * Threading: create/start/run/touch/button/frame/console calls for one handle
 * must come from the same thread. Import and provision are separate, long
 * calls; run them off the main thread.
 */

#ifndef S5L_IPHONE_H
#define S5L_IPHONE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define S5L_IPHONE_FRAME_WIDTH 320
#define S5L_IPHONE_FRAME_HEIGHT 480
#define S5L_IPHONE_FRAME_RGBA_BYTES (S5L_IPHONE_FRAME_WIDTH * S5L_IPHONE_FRAME_HEIGHT * 4)

/* Progress stages, same order as S5LBox's vm_fw_stage_t. */
enum {
    S5L_IPHONE_STAGE_OPENING = 0,
    S5L_IPHONE_STAGE_READING_MANIFEST,
    S5L_IPHONE_STAGE_LOCATING,
    S5L_IPHONE_STAGE_EXTRACTING,
    S5L_IPHONE_STAGE_DECRYPTING,
    S5L_IPHONE_STAGE_DECOMPRESSING,
    S5L_IPHONE_STAGE_EXPANDING,
    S5L_IPHONE_STAGE_VERIFYING,
    S5L_IPHONE_STAGE_DONE
};

/* Artefacts, same order as S5LBox's vm_fw_artefact_t. */
enum {
    S5L_IPHONE_ARTEFACT_KERNEL = 0,
    S5L_IPHONE_ARTEFACT_DEVICETREE,
    S5L_IPHONE_ARTEFACT_ROOTFS,
    S5L_IPHONE_ARTEFACT_COUNT
};

/* Return values of s5l_iphone_probe. */
typedef enum {
    S5L_IPHONE_INCOMPLETE = 0,
    S5L_IPHONE_NEEDS_WORK_IMAGE = 1,
    S5L_IPHONE_READY = 2
} s5l_iphone_readiness_t;

/* Touch phases match S5LBox's vm_touch_phase_t. */
enum {
    S5L_IPHONE_TOUCH_BEGAN = 0,
    S5L_IPHONE_TOUCH_MOVED = 1,
    S5L_IPHONE_TOUCH_ENDED = 2,
    S5L_IPHONE_TOUCH_CANCELLED = 3
};

/* Buttons match S5LBox's VMButton order (not the SoC pin order). */
enum {
    S5L_IPHONE_BUTTON_HOME = 0,
    S5L_IPHONE_BUTTON_POWER = 1,
    S5L_IPHONE_BUTTON_VOLUME_UP = 2,
    S5L_IPHONE_BUTTON_VOLUME_DOWN = 3,
    S5L_IPHONE_BUTTON_RINGER_SILENT = 4
};

/* Return values of s5l_iphone_run / s5l_iphone_start. */
enum {
    S5L_IPHONE_RUNNING = 0,
    S5L_IPHONE_HALTED = 1,
    S5L_IPHONE_FAULT = -1
};

typedef void (*s5l_iphone_progress_fn)(void *ctx, int stage, int artefact,
                                       uint64_t done, uint64_t total);
typedef void (*s5l_iphone_copy_progress_fn)(void *ctx, uint64_t done, uint64_t total);
typedef int (*s5l_iphone_cancel_fn)(void *ctx);

/*
 * Import an iPhone1,2 iPhone OS 3.1.3 (7E18) IPSW into firmware_dir.
 * Writes kernel.macho, devicetree.bin and rootfs.img (plus the policy record
 * the boot path checks) into firmware_dir; scratch_dir holds the large
 * intermediate while the disk image is expanded.
 *
 * Returns 0 when all three artefacts are prepared and verified, -1 otherwise
 * (detail receives a plain-language reason).
 */
int s5l_iphone_import_ipsw(const char *ipsw_path,
                           const char *firmware_dir,
                           const char *scratch_dir,
                           s5l_iphone_progress_fn progress,
                           void *progress_ctx,
                           s5l_iphone_cancel_fn cancel,
                           void *cancel_ctx,
                           char *detail,
                           size_t detail_cap);

/*
 * Report what firmware_dir and work_dir hold. Never writes anything.
 * detail receives the missing piece or an empty string when READY.
 */
s5l_iphone_readiness_t s5l_iphone_probe(const char *firmware_dir,
                                        const char *work_dir,
                                        char *detail,
                                        size_t detail_cap);

/*
 * Make work_dir/rootfs-work.img from firmware_dir/rootfs.img. Copies and grows
 * about 450 MB, so call it off the main thread. Returns 0 on success, -1 on
 * failure (detail says why; a cancelled run returns -1).
 */
int s5l_iphone_provision(const char *firmware_dir,
                         const char *work_dir,
                         s5l_iphone_copy_progress_fn progress,
                         void *progress_ctx,
                         s5l_iphone_cancel_fn cancel,
                         void *cancel_ctx,
                         char *detail,
                         size_t detail_cap);

/* ---- Running machine ---- */

typedef struct s5l_iphone s5l_iphone;

s5l_iphone *s5l_iphone_create(void);

/* Frees the machine and releases the work image. Safe with NULL. */
void s5l_iphone_destroy(s5l_iphone *iphone);

/*
 * Boot the machine on the firmware in firmware_dir and the writable disk in
 * work_dir. Both directories must already be READY. Returns 0 on success and
 * fills summary/detail (plain language); returns -1 on failure and leaves the
 * handle stopped.
 */
int s5l_iphone_start(s5l_iphone *iphone,
                     const char *firmware_dir,
                     const char *work_dir,
                     char *summary,
                     size_t summary_cap,
                     char *detail,
                     size_t detail_cap);

/*
 * Run at most max_instructions guest instructions. Returns S5L_IPHONE_RUNNING,
 * S5L_IPHONE_HALTED or S5L_IPHONE_FAULT.
 */
int s5l_iphone_run(s5l_iphone *iphone, unsigned max_instructions);

/* Short state line for the UI ("running", "halted", "fault: ..."). */
const char *s5l_iphone_status(const s5l_iphone *iphone);

/* Guest instructions retired since start. */
uint64_t s5l_iphone_instructions(const s5l_iphone *iphone);

/*
 * Copy the current screen as RGBA8888, top row first. dst_len must be at
 * least width*height*4; out_width/out_height may be NULL. Returns 0 when a
 * frame was copied, -1 when no frame is available (dst is left untouched).
 */
int s5l_iphone_copy_rgba(s5l_iphone *iphone,
                         uint8_t *dst,
                         size_t dst_len,
                         int *out_width,
                         int *out_height);

/* Newline-separated UART console text captured so far (never NULL). */
const char *s5l_iphone_console(const s5l_iphone *iphone);
void s5l_iphone_clear_console(s5l_iphone *iphone);

/*
 * Queue one touch report at guest pixel coordinates (0..319, 0..479).
 * Returns 0 when queued, -1 when refused (not running, off panel or full).
 */
int s5l_iphone_touch(s5l_iphone *iphone, int phase, int x, int y);

/*
 * Queue a button press or release. Use S5L_IPHONE_BUTTON_* constants.
 * Returns 0 when queued, -1 when refused.
 */
int s5l_iphone_button(s5l_iphone *iphone, int button, int pressed);

#ifdef __cplusplus
}
#endif

#endif /* S5L_IPHONE_H */
