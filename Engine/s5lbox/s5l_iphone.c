/*
 * s5l_iphone.c
 * ePhone
 *
 * Wrapper around the vendored S5LBox engine. It only calls upstream code
 * (VMFirmwareImport, VMFirmwareBoot, s5l8900_*, VMTouchQueue, VMButtonQueue,
 * VMGuest) and stores the small amount of host state the S5LBox app keeps in
 * Objective-C. No emulator logic is reimplemented here.
 *
 * Copyright (c) 2026 ePhone. The vendored upstream files keep their own
 * copyright and MIT licence (see LICENSE and NOTICE.md).
 */

#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif

#include "s5l_iphone.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "soc.h"
#include "VMGuest.h"
#include "VMButtonQueue.h"
#include "VMFirmwareBoot.h"
#include "VMFirmwareFormats.h"
#include "VMFirmwareImport.h"
#include "VMFirmwareKeys.h"
#include "VMFirmwarePolicy.h"
#include "VMTouchQueue.h"

#define S5L_IPHONE_CONSOLE_CAP 16384u
#define S5L_IPHONE_BUTTONS 5u
/* Keep a tapped key asserted long enough for the guest's 14 ms debounce. */
#define S5L_IPHONE_BUTTON_HOLD_NS UINT64_C(60000000)

/* ---------------------------------------------------------------------- */
/* Small helpers                                                          */
/* ---------------------------------------------------------------------- */

static void copy_text(char *dst, size_t cap, const char *src)
{
    if (!dst || cap == 0) return;
    if (!src) src = "";
    size_t n = strlen(src);
    if (n >= cap) n = cap - 1u;
    memcpy(dst, src, n);
    dst[n] = '\0';
}

static void remove_if_present(const char *dir, const char *name)
{
    if (!dir || !*dir || !name) return;
    char path[1024 + 64];
    int n = snprintf(path, sizeof path, "%s/%s", dir, name);
    if (n > 0 && (size_t)n < sizeof path) (void)remove(path);
}

static void remove_firmware_outputs(const char *dir)
{
    remove_if_present(dir, "kernel.macho");
    remove_if_present(dir, "devicetree.bin");
    remove_if_present(dir, "rootfs.img");
    remove_if_present(dir, VM_FW_POLICY_FILE);
}

static uint64_t host_now_ns(void)
{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
}

/* ---------------------------------------------------------------------- */
/* IPSW import                                                            */
/* ---------------------------------------------------------------------- */

typedef struct {
    int fd;
} ipsw_source_t;

static size_t ipsw_pread(void *ctx, uint64_t offset, uint8_t *buf, size_t len)
{
    ipsw_source_t *src = (ipsw_source_t *)ctx;
    if (!src || src->fd < 0 || !buf || len == 0) return 0;
    if (offset > (uint64_t)INT64_MAX) return 0;
    if ((uint64_t)len > (uint64_t)INT64_MAX - offset) return 0;
    size_t done = 0;
    while (done < len) {
        ssize_t got = pread(src->fd, buf + done, len - done,
                            (off_t)(offset + (uint64_t)done));
        if (got < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (got == 0) break;
        done += (size_t)got;
    }
    return done;
}

typedef struct {
    FILE *fp;
    char path[1024];
    off_t write_offset;
    int last_was_write;
} out_file_t;

typedef struct {
    char out_dir[1024];
    char scratch_dir[1024];
    int open_failed;
    char open_error[192];
} file_sink_t;

static int plain_name(const char *name)
{
    if (!name || !name[0] || name[0] == '.') return 0;
    for (const char *p = name; *p; p++) {
        if (*p == '/' || *p == '\\') return 0;
    }
    return 1;
}

static int scratch_name(const char *name)
{
    size_t n = strlen(name);
    return n > 5 && strcmp(name + n - 5, ".part") == 0;
}

static void note_open_failure(file_sink_t *sink, const char *name, const char *why)
{
    if (!sink || sink->open_failed) return;
    sink->open_failed = 1;
    snprintf(sink->open_error, sizeof sink->open_error, "%.40s: %.140s",
             name ? name : "(unnamed)", why ? why : "unknown reason");
}

static void *sink_open(void *ctx, const char *name)
{
    file_sink_t *sink = (file_sink_t *)ctx;
    if (!sink) return NULL;
    if (!plain_name(name)) {
        note_open_failure(sink, name, "not a plain file name");
        return NULL;
    }
    const char *base = scratch_name(name) ? sink->scratch_dir : sink->out_dir;
    if (!base[0]) {
        note_open_failure(sink, name, "no directory to write into");
        return NULL;
    }
    out_file_t *file = (out_file_t *)calloc(1, sizeof *file);
    if (!file) {
        note_open_failure(sink, name, "out of memory");
        return NULL;
    }
    int n = snprintf(file->path, sizeof file->path, "%s/%s", base, name);
    if (n < 0 || (size_t)n >= sizeof file->path) {
        free(file);
        note_open_failure(sink, name, "the path is too long");
        return NULL;
    }
    file->fp = fopen(file->path, "w+b");
    if (!file->fp) {
        note_open_failure(sink, name, strerror(errno));
        free(file);
        return NULL;
    }
    file->write_offset = 0;
    file->last_was_write = 1;
    return file;
}

static bool sink_write(void *ctx, void *handle, const uint8_t *data, size_t len)
{
    (void)ctx;
    out_file_t *file = (out_file_t *)handle;
    if (!file || !file->fp) return false;
    if (len == 0) return true;
    if (!data) return false;
    if (!file->last_was_write) {
        if (fseeko(file->fp, file->write_offset, SEEK_SET) != 0) return false;
        file->last_was_write = 1;
    }
    if (fwrite(data, 1, len, file->fp) != len) {
        file->last_was_write = 0;
        return false;
    }
    file->write_offset += (off_t)len;
    return true;
}

static size_t sink_pread(void *ctx, void *handle, uint64_t offset,
                         uint8_t *buf, size_t len)
{
    (void)ctx;
    out_file_t *file = (out_file_t *)handle;
    if (!file || !file->fp || !buf || len == 0) return 0;
    if (offset > (uint64_t)INT64_MAX) return 0;
    file->last_was_write = 0;
    if (fseeko(file->fp, (off_t)offset, SEEK_SET) != 0) return 0;
    return fread(buf, 1, len, file->fp);
}

static void sink_close(void *ctx, void *handle, bool keep)
{
    out_file_t *file = (out_file_t *)handle;
    if (!file) return;
    if (file->fp) {
        if (fclose(file->fp) != 0) {
            note_open_failure((file_sink_t *)ctx, "output file",
                              "could not be flushed. Check available storage.");
            keep = false;
        }
        file->fp = NULL;
    }
    if (!keep && file->path[0]) (void)remove(file->path);
    free(file);
}

typedef struct {
    s5l_iphone_progress_fn fn;
    void *ctx;
} import_progress_t;

static void import_progress_shim(void *ctx, vm_fw_artefact_t which,
                                 vm_fw_stage_t stage,
                                 uint64_t done, uint64_t total)
{
    import_progress_t *p = (import_progress_t *)ctx;
    if (p && p->fn) p->fn(p->ctx, (int)stage, (int)which, done, total);
}

/* The cancel callback needs two pointers (function and context); use a pair. */
typedef struct {
    s5l_iphone_cancel_fn fn;
    void *ctx;
} cancel_pair_t;

static bool cancel_shim(void *ctx)
{
    cancel_pair_t *pair = (cancel_pair_t *)ctx;
    return pair && pair->fn ? pair->fn(pair->ctx) != 0 : false;
}

int s5l_iphone_import_ipsw(const char *ipsw_path,
                           const char *firmware_dir,
                           const char *scratch_dir,
                           s5l_iphone_progress_fn progress,
                           void *progress_ctx,
                           s5l_iphone_cancel_fn cancel,
                           void *cancel_ctx,
                           char *detail,
                           size_t detail_cap)
{
    copy_text(detail, detail_cap, "");
    if (!ipsw_path || !firmware_dir || !scratch_dir || !*firmware_dir || !*scratch_dir) {
        copy_text(detail, detail_cap, "The firmware folder is not set.");
        return -1;
    }
    if (strlen(firmware_dir) >= 1024 || strlen(scratch_dir) >= 1024) {
        copy_text(detail, detail_cap, "The firmware folder path is too long.");
        return -1;
    }
    (void)mkdir(firmware_dir, 0755);
    (void)mkdir(scratch_dir, 0755);

    int fd = open(ipsw_path, O_RDONLY);
    if (fd < 0) {
        char msg[256];
        snprintf(msg, sizeof msg, "The IPSW could not be opened: %s", strerror(errno));
        copy_text(detail, detail_cap, msg);
        return -1;
    }
    struct stat info;
    if (fstat(fd, &info) != 0 || info.st_size <= 0) {
        close(fd);
        copy_text(detail, detail_cap, "The IPSW is empty or could not be read.");
        return -1;
    }

    file_sink_t sink;
    memset(&sink, 0, sizeof sink);
    copy_text(sink.out_dir, sizeof sink.out_dir, firmware_dir);
    copy_text(sink.scratch_dir, sizeof sink.scratch_dir, scratch_dir);

    vm_fw_files_t files;
    memset(&files, 0, sizeof files);
    files.open = sink_open;
    files.write = sink_write;
    files.pread = sink_pread;
    files.close = sink_close;
    files.ctx = &sink;

    ipsw_source_t source = { .fd = fd };
    import_progress_t progress_state = { progress, progress_ctx };
    cancel_pair_t cancel_state = { cancel, cancel_ctx };

    vm_fw_keys_t keys;
    memset(&keys, 0, sizeof keys);

    vm_fw_import_t cfg;
    memset(&cfg, 0, sizeof cfg);
    cfg.pread = ipsw_pread;
    cfg.pread_ctx = &source;
    cfg.size = (uint64_t)info.st_size;
    cfg.files = &files;
    cfg.keys = &keys;
    if (progress) {
        cfg.progress = import_progress_shim;
        cfg.progress_ctx = &progress_state;
    }
    if (cancel) {
        cfg.cancel = cancel_shim;
        cfg.cancel_ctx = &cancel_state;
    }
    cfg.resolve_keys = vm_fw_resolve_public_keys;
    cfg.require_supported = true;

    vm_fw_report_t report;
    memset(&report, 0, sizeof report);
    vm_fw_status_t status = vm_fw_import_run(&cfg, &report);
    vm_fw_keys_clear(&keys);
    close(fd);

    int ok = status == VM_FW_OK && vm_fw_report_is_prepared(&report) && !sink.open_failed;
    if (ok) {
        vm_fw_policy_t policy;
        memset(&policy, 0, sizeof policy);
        policy.skip_stock_checksums = false;
        for (unsigned i = 0; i < VM_FW_ARTEFACT_COUNT; i++) {
            policy.sizes[i] = report.artefacts[i].produced;
        }
        if (!vm_fw_policy_write(firmware_dir, &policy)) {
            ok = 0;
            copy_text(detail, detail_cap,
                      "The firmware was unpacked but its record could not be saved. Check free space.");
        }
    }
    if (!ok) {
        if (sink.open_failed) {
            char msg[256];
            snprintf(msg, sizeof msg, "A firmware file could not be written: %s", sink.open_error);
            copy_text(detail, detail_cap, msg);
        } else if (report.detail[0]) {
            copy_text(detail, detail_cap, report.detail);
        } else {
            copy_text(detail, detail_cap, vm_fw_strerror(status));
        }
        remove_firmware_outputs(firmware_dir);
    }
    return ok ? 0 : -1;
}

/* ---------------------------------------------------------------------- */
/* Probe and work-image provisioning                                      */
/* ---------------------------------------------------------------------- */

static int make_paths(const char *firmware_dir, const char *work_dir,
                      vm_firmware_boot_paths_t *paths)
{
    if (!firmware_dir || !work_dir || !*firmware_dir || !*work_dir) return 0;
    return vm_firmware_boot_paths_split(paths, firmware_dir, work_dir) ? 1 : 0;
}

s5l_iphone_readiness_t s5l_iphone_probe(const char *firmware_dir,
                                        const char *work_dir,
                                        char *detail,
                                        size_t detail_cap)
{
    copy_text(detail, detail_cap, "");
    vm_firmware_boot_paths_t paths;
    if (!make_paths(firmware_dir, work_dir, &paths)) {
        copy_text(detail, detail_cap, "The firmware folder path is not usable.");
        return S5L_IPHONE_INCOMPLETE;
    }
    vm_firmware_boot_state_t state;
    memset(&state, 0, sizeof state);
    vm_firmware_boot_probe(&paths, &state);
    copy_text(detail, detail_cap, state.detail);
    /* Upstream enum order differs from this header's; map by name. */
    switch (state.readiness) {
    case VM_FW_BOOT_READY: return S5L_IPHONE_READY;
    case VM_FW_BOOT_NEEDS_WORK_IMAGE: return S5L_IPHONE_NEEDS_WORK_IMAGE;
    case VM_FW_BOOT_INCOMPLETE:
    default: return S5L_IPHONE_INCOMPLETE;
    }
}

typedef struct {
    s5l_iphone_copy_progress_fn fn;
    void *ctx;
} copy_progress_t;

static void copy_progress_shim(void *ctx, uint64_t done, uint64_t total)
{
    copy_progress_t *p = (copy_progress_t *)ctx;
    if (p && p->fn) p->fn(p->ctx, done, total);
}

int s5l_iphone_provision(const char *firmware_dir,
                         const char *work_dir,
                         s5l_iphone_copy_progress_fn progress,
                         void *progress_ctx,
                         s5l_iphone_cancel_fn cancel,
                         void *cancel_ctx,
                         char *detail,
                         size_t detail_cap)
{
    copy_text(detail, detail_cap, "");
    vm_firmware_boot_paths_t paths;
    if (!make_paths(firmware_dir, work_dir, &paths)) {
        copy_text(detail, detail_cap, "The firmware folder path is not usable.");
        return -1;
    }
    (void)mkdir(work_dir, 0755);
    copy_progress_t progress_state = { progress, progress_ctx };
    cancel_pair_t cancel_state = { cancel, cancel_ctx };
    char why[VM_FW_BOOT_DETAIL_CAPACITY];
    why[0] = '\0';
    bool ok = vm_firmware_boot_provision_cancellable(
        &paths, NULL, 0,
        progress ? copy_progress_shim : NULL, &progress_state,
        why, sizeof why,
        cancel ? cancel_shim : NULL, &cancel_state);
    if (!ok) {
        copy_text(detail, detail_cap,
                  why[0] ? why : "The writable root filesystem could not be made.");
        return -1;
    }
    return 0;
}

/* ---------------------------------------------------------------------- */
/* Running machine                                                        */
/* ---------------------------------------------------------------------- */

struct s5l_iphone {
    s5l8900_t *machine;
    vm_firmware_boot_t *boot;
    vm_touch_queue_t touch;
    vm_touch_delivery_state_t touch_delivery;
    vm_button_queue_t buttons;
    uint64_t button_press_ns[S5L_BUTTON_COUNT + 1u];
    char console[S5L_IPHONE_CONSOLE_CAP];
    size_t console_len;
    char status[192];
    int started;
    int halted;
    int faulted;
};

s5l_iphone *s5l_iphone_create(void)
{
    s5l_iphone *iphone = (s5l_iphone *)calloc(1, sizeof *iphone);
    if (!iphone) return NULL;
    copy_text(iphone->status, sizeof iphone->status, "ready");
    return iphone;
}

void s5l_iphone_destroy(s5l_iphone *iphone)
{
    if (!iphone) return;
    if (iphone->machine) {
        s5l8900_free(iphone->machine);
        free(iphone->machine);
        iphone->machine = NULL;
    }
    /* The boot owner holds the open work image and must be released after the
     * machine, matching the order the upstream header requires. */
    if (iphone->boot) {
        vm_firmware_boot_destroy(&iphone->boot);
    }
    free(iphone);
}

static void console_append(s5l_iphone *iphone, const char *bytes, size_t len)
{
    if (!iphone || !bytes || len == 0) return;
    /* Keep the newest text when the buffer fills. */
    if (len >= S5L_IPHONE_CONSOLE_CAP - 1u) {
        bytes += len - (S5L_IPHONE_CONSOLE_CAP - 1u);
        len = S5L_IPHONE_CONSOLE_CAP - 1u;
        iphone->console_len = 0;
    }
    if (iphone->console_len + len > S5L_IPHONE_CONSOLE_CAP - 1u) {
        size_t drop = iphone->console_len + len - (S5L_IPHONE_CONSOLE_CAP - 1u);
        if (drop > iphone->console_len) drop = iphone->console_len;
        memmove(iphone->console, iphone->console + drop, iphone->console_len - drop);
        iphone->console_len -= drop;
    }
    memcpy(iphone->console + iphone->console_len, bytes, len);
    iphone->console_len += len;
    iphone->console[iphone->console_len] = '\0';
}

static void drain_uart(s5l_iphone *iphone)
{
    s5l_uart_t *uart = &iphone->machine->uart0;
    if (uart->tx_len == 0) return;
    size_t len = uart->tx_len;
    if (len > sizeof uart->tx) len = sizeof uart->tx;
    console_append(iphone, (const char *)uart->tx, len);
    uart->tx_len = 0;
}

int s5l_iphone_start(s5l_iphone *iphone,
                     const char *firmware_dir,
                     const char *work_dir,
                     char *summary,
                     size_t summary_cap,
                     char *detail,
                     size_t detail_cap)
{
    copy_text(summary, summary_cap, "");
    copy_text(detail, detail_cap, "");
    if (!iphone) return -1;
    if (iphone->started) {
        copy_text(detail, detail_cap, "This machine is already running.");
        return -1;
    }
    vm_firmware_boot_paths_t paths;
    if (!make_paths(firmware_dir, work_dir, &paths)) {
        copy_text(detail, detail_cap, "The firmware folder path is not usable.");
        return -1;
    }
    vm_firmware_boot_state_t state;
    memset(&state, 0, sizeof state);
    vm_firmware_boot_probe(&paths, &state);
    if (state.readiness == VM_FW_BOOT_NEEDS_WORK_IMAGE) {
        copy_text(detail, detail_cap,
                  "The writable root filesystem has not been made yet. Prepare it first.");
        copy_text(iphone->status, sizeof iphone->status, "needs work image");
        return -1;
    }
    if (state.readiness != VM_FW_BOOT_READY) {
        copy_text(detail, detail_cap,
                  state.detail[0] ? state.detail : "The iPhone OS firmware files are missing.");
        copy_text(iphone->status, sizeof iphone->status, "firmware missing");
        return -1;
    }

    iphone->machine = (s5l8900_t *)calloc(1, sizeof *iphone->machine);
    if (!iphone->machine) {
        copy_text(detail, detail_cap, "Not enough memory for the iPhone machine.");
        return -1;
    }
    if (!s5l8900_init(iphone->machine, VM_GUEST_RAM_BASE, VM_GUEST_RAM_SIZE)) {
        free(iphone->machine);
        iphone->machine = NULL;
        copy_text(detail, detail_cap, "The S5L8900 machine could not be created.");
        return -1;
    }
    iphone->boot = vm_firmware_boot_create();
    if (!iphone->boot) {
        s5l8900_free(iphone->machine);
        free(iphone->machine);
        iphone->machine = NULL;
        copy_text(detail, detail_cap, "Not enough memory for the firmware boot path.");
        return -1;
    }

    vm_firmware_boot_report_t report;
    memset(&report, 0, sizeof report);
    if (!vm_firmware_boot_start(iphone->boot, iphone->machine, &paths,
                                NULL, 0, &report)) {
        copy_text(detail, detail_cap,
                  report.detail[0] ? report.detail : "iPhone OS could not be started.");
        copy_text(iphone->status, sizeof iphone->status, "boot failed");
        s5l8900_free(iphone->machine);
        free(iphone->machine);
        iphone->machine = NULL;
        vm_firmware_boot_destroy(&iphone->boot);
        return -1;
    }

    vm_touch_queue_reset(&iphone->touch);
    vm_touch_delivery_reset(&iphone->touch_delivery);
    vm_button_queue_reset(&iphone->buttons);
    memset(iphone->button_press_ns, 0, sizeof iphone->button_press_ns);
    iphone->started = 1;
    iphone->halted = 0;
    iphone->faulted = 0;
    copy_text(summary, summary_cap, report.summary);
    copy_text(detail, detail_cap, report.detail);

    char line[320];
    snprintf(line, sizeof line,
             "[s5lbox] kernel at 0x%08x, device tree at 0x%08x (%u bytes), boot_args at 0x%08x\n",
             report.bringup.entry_pa, report.bringup.devicetree_pa,
             report.bringup.devicetree_size, report.bringup.boot_args_pa);
    console_append(iphone, line, strlen(line));
    if (report.bringup.cmdline[0]) {
        snprintf(line, sizeof line, "[s5lbox] boot arguments: \"%s\"\n",
                 report.bringup.cmdline);
        console_append(iphone, line, strlen(line));
    }
    if (report.summary[0]) {
        snprintf(line, sizeof line, "[s5lbox] %s\n", report.summary);
        console_append(iphone, line, strlen(line));
    }
    copy_text(iphone->status, sizeof iphone->status, "running");
    return 0;
}

static void drain_one_touch(s5l_iphone *iphone)
{
    s5l_mt_contact_t contact;
    if (!vm_touch_queue_peek(&iphone->touch, &contact)) return;
    if (s5l8900_set_contacts(iphone->machine, &contact, 1u)) {
        vm_touch_queue_pop(&iphone->touch);
        vm_touch_delivery_note_accepted(&iphone->touch_delivery, &contact);
        s5l8900_tick(iphone->machine, 0);
        return;
    }
    if (s5l_mtz2_irq(&iphone->machine->mtz2)) {
        return; /* the guest has not read the previous report yet */
    }
    vm_touch_queue_pop(&iphone->touch);
    iphone->touch.dropped++;
}

static void drain_one_button(s5l_iphone *iphone)
{
    vm_button_event_t event;
    if (!vm_button_queue_peek(&iphone->buttons, &event)) return;
    uint64_t now = host_now_ns();
    unsigned which = event.which;
    if (!event.pressed && which <= S5L_BUTTON_COUNT && now != 0) {
        uint64_t pressed_at = iphone->button_press_ns[which];
        if (pressed_at != 0 && now > pressed_at &&
            now - pressed_at < S5L_IPHONE_BUTTON_HOLD_NS) {
            return; /* keep the key down a little longer */
        }
    }
    if (!s5l8900_set_button(iphone->machine, which, event.pressed ? true : false)) {
        return; /* the guest has not armed this line yet; retry next chunk */
    }
    if (event.pressed && which <= S5L_BUTTON_COUNT) {
        iphone->button_press_ns[which] = now;
    } else if (!event.pressed && which <= S5L_BUTTON_COUNT) {
        iphone->button_press_ns[which] = 0;
    }
    vm_button_queue_pop(&iphone->buttons);
}

int s5l_iphone_run(s5l_iphone *iphone, unsigned max_instructions)
{
    if (!iphone || !iphone->started || !iphone->machine) return S5L_IPHONE_FAULT;
    if (iphone->halted) return S5L_IPHONE_HALTED;
    if (iphone->faulted) return S5L_IPHONE_FAULT;
    if (max_instructions == 0) return S5L_IPHONE_RUNNING;

    arm_status_t status = ARM_OK;
    (void)s5l8900_run(iphone->machine, max_instructions, &status);
    drain_uart(iphone);
    drain_one_touch(iphone);
    drain_one_button(iphone);

    switch (status) {
    case ARM_OK:
        return S5L_IPHONE_RUNNING;
    case ARM_HALT:
        iphone->halted = 1;
        snprintf(iphone->status, sizeof iphone->status, "halted at 0x%08x",
                 iphone->machine->cpu.r[15]);
        return S5L_IPHONE_HALTED;
    case ARM_RESTART:
        iphone->halted = 1;
        copy_text(iphone->status, sizeof iphone->status, "guest requested a restart");
        return S5L_IPHONE_HALTED;
    case ARM_UNDEFINED:
    default:
        iphone->faulted = 1;
        snprintf(iphone->status, sizeof iphone->status, "unsupported instruction at 0x%08x",
                 iphone->machine->cpu.r[15]);
        return S5L_IPHONE_FAULT;
    }
}

const char *s5l_iphone_status(const s5l_iphone *iphone)
{
    return iphone ? iphone->status : "not allocated";
}

uint64_t s5l_iphone_instructions(const s5l_iphone *iphone)
{
    if (!iphone || !iphone->machine) return 0;
    return iphone->machine->cpu.cycles;
}

int s5l_iphone_copy_rgba(s5l_iphone *iphone,
                         uint8_t *dst,
                         size_t dst_len,
                         int *out_width,
                         int *out_height)
{
    if (out_width) *out_width = 0;
    if (out_height) *out_height = 0;
    if (!iphone || !iphone->machine || !dst) return -1;

    uint32_t width = 0, height = 0, stride = 0;
    vm_pixel_order_t order = VM_ORDER_BGRA;
    const uint8_t *fb = vm_guest_display(iphone->machine, &width, &height,
                                         &stride, &order);
    if (!fb || width == 0 || height == 0 ||
        width > S5L_IPHONE_FRAME_WIDTH || height > S5L_IPHONE_FRAME_HEIGHT ||
        stride < (size_t)width * 4u) {
        return -1;
    }
    if (dst_len < (size_t)width * (size_t)height * 4u) return -1;

    for (uint32_t y = 0; y < height; y++) {
        const uint8_t *row = fb + (size_t)y * stride;
        uint8_t *out = dst + (size_t)y * (size_t)width * 4u;
        for (uint32_t x = 0; x < width; x++) {
            const uint8_t *px = row + (size_t)x * 4u;
            uint8_t r, g, b;
            if (order == VM_ORDER_ARGB) {
                r = px[1]; g = px[2]; b = px[3];
            } else {
                b = px[0]; g = px[1]; r = px[2];
            }
            uint8_t *o = out + (size_t)x * 4u;
            o[0] = r; o[1] = g; o[2] = b; o[3] = 0xFFu;
        }
    }
    if (out_width) *out_width = (int)width;
    if (out_height) *out_height = (int)height;
    return 0;
}

const char *s5l_iphone_console(const s5l_iphone *iphone)
{
    return iphone ? iphone->console : "";
}

void s5l_iphone_clear_console(s5l_iphone *iphone)
{
    if (!iphone) return;
    iphone->console_len = 0;
    iphone->console[0] = '\0';
}

int s5l_iphone_touch(s5l_iphone *iphone, int phase, int x, int y)
{
    if (!iphone || !iphone->started || iphone->halted || iphone->faulted) return -1;
    if (phase < S5L_IPHONE_TOUCH_BEGAN || phase > S5L_IPHONE_TOUCH_CANCELLED) return -1;
    s5l_mt_contact_t contact;
    if (!vm_touch_contact_from_ui((vm_touch_phase_t)phase, x, y, &contact)) return -1;
    return vm_touch_queue_push(&iphone->touch, &contact) ? 0 : -1;
}

int s5l_iphone_button(s5l_iphone *iphone, int button, int pressed)
{
    if (!iphone || !iphone->started || iphone->halted || iphone->faulted) return -1;
    if (button < 0 || button >= (int)S5L_IPHONE_BUTTONS) return -1;
    unsigned which = 0;
    bool guest_pressed = false;
    if (!vm_button_to_guest((unsigned)button, pressed != 0, &which, &guest_pressed)) {
        return -1;
    }
    return vm_button_queue_push(&iphone->buttons, which, guest_pressed) ? 0 : -1;
}
