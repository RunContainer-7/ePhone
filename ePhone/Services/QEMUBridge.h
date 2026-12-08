//
//  QEMUBridge.h
//  ePhone
//
//  C / Objective-C bridge between the SwiftUI app and a qemu-ios fork.
//
//  Link contract
//  -------------
//  The app loads the QEMU core at runtime with dlopen(). Drop a build of the
//  qemu-ios fork into the app bundle's Frameworks folder with one of these
//  names:
//
//      libqemu-system-aarch64.dylib      (JIT build, default)
//      libqemu-system-aarch64-jit.dylib  (JIT build, explicit)
//      libqemu-system-aarch64-interp.dylib (TCG interpreter build, no JIT)
//      libqemu-system-arm.dylib
//      libqemu-system-arm-jit.dylib
//      libqemu-system-arm-interp.dylib
//
//  Required export:
//      int qemu_main(int argc, const char *argv[]);
//
//  Optional exports used when present (see QEMUBridge.m for typedefs):
//      int  ephone_qemu_framebuffer(EPhoneFrame *frame);
//      void ephone_qemu_touch(int slot, int down, int x, int y);
//      void ephone_qemu_key(int linuxKeyCode, int down);
//      void ephone_qemu_hmp(const char *command);
//
//  A fork that does not export the optional hooks still starts and runs; the
//  app then reports that no framebuffer provider is linked instead of faking
//  a screen.
//

#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

/// Result of the executable-memory / debugger probe.
typedef struct {
    /// 1 when executable memory was writable or CS_DEBUGGED is set.
    int32_t jit_active;
    /// 1 when the kernel reports CS_DEBUGGED for this process.
    int32_t cs_debugged;
    /// 1 when an RW page could be made executable (W^X lift).
    int32_t executable_memory;
    /// Value of kern.secure_kernel, -1 when unavailable.
    int32_t secure_kernel;
} EPhoneJITStatus;

/// One guest framebuffer described by the QEMU core.
typedef struct {
    /// BGRA8888 pixels owned by the QEMU core. Valid until the next call.
    uint8_t * _Nullable bytes;
    int32_t width;
    int32_t height;
    int32_t bytesPerRow;
    /// 0 = BGRA8888, 1 = RGBA8888.
    int32_t pixelFormat;
    uint64_t frameIndex;
} EPhoneFrame;

/// Probes debugger attach and W^X state. Safe to call from any thread.
EPhoneJITStatus ephone_check_jit(void);

/// Short human readable summary of the last JIT probe.
const char *ephone_jit_summary(void);

/// Loads a QEMU core. Returns 1 on success, 0 when no core was found.
/// `binaryName` is "qemu-system-aarch64" or "qemu-system-arm".
int ephone_qemu_load_core(const char *binaryName, int jitEnabled);

/// 1 when a core is loaded and qemu_main was resolved.
int ephone_qemu_core_available(void);

/// Absolute path of the loaded core, or an empty string.
const char *ephone_qemu_core_path(void);

/// Starts qemu_main on a dedicated detached thread. `arguments` holds the
/// command line separated by newline characters. Returns 0 when started.
int ephone_qemu_start_lines(const char * _Nonnull arguments);

/// Asks QEMU to quit through its monitor and waits up to 3 seconds.
void ephone_qemu_stop(void);

/// 1 while the QEMU thread is alive.
int ephone_qemu_is_running(void);

/// Injects one contact of an absolute multi-touch screen.
void ephone_qemu_send_touch(int slot, int down, int x, int y);

/// Injects a Linux input key code (see <linux/input-event-codes.h>).
void ephone_qemu_send_key(int linuxKeyCode, int down);

/// Runs one HMP command ("savevm name", "loadvm name", "quit").
/// Returns 1 when the core accepted the command.
int ephone_qemu_send_hmp(const char *command);

/// Copies one guest frame descriptor. Returns 1 when a frame is available.
int ephone_qemu_get_frame(EPhoneFrame *frame);

/// 1 when the loaded core exports a framebuffer provider.
int ephone_qemu_has_framebuffer(void);

/// Last bridge error, never NULL.
const char *ephone_qemu_last_error(void);

NS_ASSUME_NONNULL_END
