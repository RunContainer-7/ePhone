//
//  QEMUBridge.m
//  ePhone
//
//  Runtime bridge to a QEMU core. No QEMU symbol is linked at build time,
//  so the app builds and runs before the core libraries are added. When the
//  libraries are present they are loaded with dlopen() and driven by the
//  command line built in QEMUEngineManager.
//

#import "QEMUBridge.h"

#import <dlfcn.h>
#import <os/proc.h>
#import <pthread.h>
#import <stdatomic.h>
#import <stdlib.h>
#import <string.h>
#import <sys/mman.h>
#import <sys/sysctl.h>
#import <unistd.h>

typedef int (*EPhoneCSOpsFn)(pid_t pid, unsigned int operation, void *buffer, size_t size);
typedef int (*EPhoneQemuMainFn)(int argc, const char *argv[]);
typedef int (*EPhoneFramebufferFn)(EPhoneFrame *frame);
typedef void (*EPhoneTouchFn)(int slot, int down, int x, int y);
typedef void (*EPhoneKeyFn)(int keyCode, int down);
typedef void (*EPhoneHMPFn)(const char *command);
typedef void (*EPhoneQuitFn)(void);
typedef int (*EPhoneInterpreterFn)(void);
typedef int32_t (*EPhoneCopyFrameFn)(uint8_t *destination, int32_t capacity,
                                     int32_t *width, int32_t *height,
                                     int32_t *bytesPerRow, int32_t *pixelFormat);
typedef int (*EPhoneJitPrepareFn)(size_t bytes);
typedef void (*EPhoneJitSetMappingFn)(void *rw, void *rx, size_t size);
typedef int (*EPhoneJitGetMappingFn)(void **rw, void **rx, size_t *size);
typedef const char *(*EPhoneJitRouteFn)(void);
typedef int (*EPhoneClonefileFn)(const char *source, const char *destination, int flags);

static const unsigned int kCSOpsStatus = 0;
static const uint32_t kCSDebugged = 0x10000000u;
/* One owner for the TCG code buffer size: ephone_qemu_jit_tb_size_mb() reads
   this value and QEMUEngineManager builds tb-size from the same function. */
enum { EPhoneJitTBSizeMB = 128 };
static const size_t kEPhoneJitTBSizeBytes = (size_t)EPhoneJitTBSizeMB * 1024u * 1024u;
static int gJITCoreChecked = 0;
static int gJITCoreBundled = 0;

/* Prepared JIT region kept for the app session. StikDebug detaches after the
   first allocation; later JIT core copies receive these pointers instead of
   asking the debugger again. */
static void *gSessionJitRw = NULL;
static void *gSessionJitRx = NULL;
static size_t gSessionJitSize = 0;
static char gSessionJitRoute[32] = "";

static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static char gError[2048] = "No QEMU core loaded.";
static char gJITSummary[256] = "JIT status not probed.";
static char gCorePath[PATH_MAX] = "";
static char gLoadedBinaryName[64] = "";

static void *gLibraryHandle = NULL;
static EPhoneQemuMainFn gQemuMain = NULL;
static EPhoneFramebufferFn gFramebuffer = NULL;
static EPhoneTouchFn gTouch = NULL;
static EPhoneKeyFn gKey = NULL;
static EPhoneHMPFn gHMP = NULL;
static EPhoneQuitFn gQuit = NULL;
static EPhoneInterpreterFn gIsInterpreter = NULL;
static EPhoneCopyFrameFn gCopyFrame = NULL;
static int gCoreDirty = 0;
/* 1 when the loaded core is a -jit build. The requested name can say -jit even
   when a failed prewarm fell back to the interpreter core; a later test must
   retry JIT in that case instead of returning the interpreter core. */
static int gLoadedCoreIsJIT = 0;

/* QEMU cannot be initialised twice in one loaded image, and dlclose of a
   loaded QEMU image is unsafe. Each boot loads a fresh copy of the core
   (copy1, copy2, ...), and every opened image stays resident until the app
   exits. gCoreDirty is 1 after the loaded image has been started once. */
static void *gLoadedHandles[64] = { NULL };
static int gLoadedHandleCount = 0;
static char gLoadedPaths[64][PATH_MAX];
static int gLoadedPathCount = 0;

/* The bundled copies run out after a few boots in one app session. The bridge
   then clones the bundled core to a fresh file in the temporary folder (an
   APFS copy-on-write clone, so it takes no disk space) and loads that copy,
   so one session can boot as often as it needs, even on a full phone. The
   file is deleted again right after dlopen: the loaded image stays mapped in
   this process until the app closes. The copy folder is also emptied on the
   first copy of each app launch. */
static NSString *const kEPhoneRuntimeCoreFolder = @"ephone-cores";
static int gRuntimeCoreCounter = 0;
static int gRuntimeCoreSwept = 0;

static _Atomic int gRunning = 0;
static _Atomic int gLastExitCode = -1;
static int gArgCount = 0;
static char **gArguments = NULL;

static NSArray<NSString *> *ephoneSearchDirectories(void);
static BOOL ephoneIsRuntimeCorePath(NSString *path);

int ephone_qemu_jit_tb_size_mb(void) {
    return EPhoneJitTBSizeMB;
}

#pragma mark - Helpers

static void ephoneSetError(NSString *message) {
    pthread_mutex_lock(&gLock);
    snprintf(gError, sizeof(gError), "%s", message.UTF8String ?: "");
    pthread_mutex_unlock(&gLock);
}

static int ephoneReadIntSysctl(const char *name, int *value) {
    int result = 0;
    size_t size = sizeof(result);
    if (sysctlbyname(name, &result, &size, NULL, 0) != 0) {
        return 0;
    }
    *value = result;
    return 1;
}

static int ephoneCanMakeExecutableMemory(void) {
    long pageSize = sysconf(_SC_PAGESIZE);
    if (pageSize <= 0) {
        pageSize = 4096;
    }

    void *page = mmap(NULL, (size_t)pageSize, PROT_READ | PROT_WRITE,
                      MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (page == MAP_FAILED) {
        return 0;
    }

    /* Write a single "ret" instruction, then ask the kernel to make it
       executable. On a locked-down device this fails with EPERM. */
    ((uint8_t *)page)[0] = 0xC3;
    int executable = mprotect(page, (size_t)pageSize, PROT_READ | PROT_EXEC) == 0;
    munmap(page, (size_t)pageSize);
    return executable ? 1 : 0;
}

#pragma mark - JIT probe

/* True when either architecture's JIT core is in a folder the bridge searches. */
static int ephoneBundledJITCoreExists(void) {
    pthread_mutex_lock(&gLock);
    if (gJITCoreChecked) {
        int bundled = gJITCoreBundled;
        pthread_mutex_unlock(&gLock);
        return bundled;
    }
    pthread_mutex_unlock(&gLock);

    int bundled = 0;
    NSFileManager *manager = [NSFileManager defaultManager];
    NSArray<NSString *> *directories = ephoneSearchDirectories();
    for (NSString *arch in @[@"aarch64", @"x86_64"]) {
        NSString *name = [NSString stringWithFormat:@"libqemu-system-%@-jit.dylib", arch];
        for (NSString *directory in directories) {
            if ([manager fileExistsAtPath:[directory stringByAppendingPathComponent:name]]) {
                bundled = 1;
                break;
            }
        }
        if (bundled) {
            break;
        }
    }

    pthread_mutex_lock(&gLock);
    gJITCoreBundled = bundled;
    gJITCoreChecked = 1;
    pthread_mutex_unlock(&gLock);
    return bundled;
}

/* Drops the cached JIT core probe so the next ephone_check_jit() scans the
   search folders again. Called after a core is imported into Documents/cores
   or loaded, so a new JIT core works without an app restart. */
void ephone_qemu_reset_jit_probe(void) {
    pthread_mutex_lock(&gLock);
    gJITCoreChecked = 0;
    gJITCoreBundled = 0;
    pthread_mutex_unlock(&gLock);
}

EPhoneJITStatus ephone_check_jit(void) {
    EPhoneJITStatus status;
    memset(&status, 0, sizeof(status));

    int secureKernel = -1;
    if (ephoneReadIntSysctl("kern.secure_kernel", &secureKernel)) {
        status.secure_kernel = secureKernel;
    }

    EPhoneCSOpsFn csops = (EPhoneCSOpsFn)dlsym(RTLD_DEFAULT, "csops");
    uint32_t flags = 0;
    if (csops != NULL) {
        if (csops(getpid(), kCSOpsStatus, &flags, sizeof(flags)) == 0) {
            status.cs_debugged = (flags & kCSDebugged) ? 1 : 0;
        }
    }

    status.executable_memory = ephoneCanMakeExecutableMemory();
    status.jit_core_bundled = ephoneBundledJITCoreExists();

    int sessionJit = 0;
    char route[32] = "";
    pthread_mutex_lock(&gLock);
    if (gSessionJitRw != NULL && gSessionJitRx != NULL) {
        sessionJit = 1;
        snprintf(route, sizeof(route), "%s", gSessionJitRoute);
    }
    pthread_mutex_unlock(&gLock);
    status.jit_region_ready = sessionJit;
    /* JIT is on only when a JIT core is bundled and either a debugger is
       attached (ePhone then loads the JIT core and can ask StikDebug for
       executable memory) or this app session already holds a prepared JIT
       region. Without a bundled JIT core the interpreter core is the only
       core, so JIT stays off. The memory test alone is not JIT: a
       development-signed app often passes it without any debugger. On a TXM
       device the direct test fails even with StikDebug attached; the JIT core
       falls back to the interpreter core if StikDebug does not grant memory. */
    status.jit_active = (status.jit_core_bundled &&
                         (status.cs_debugged || sessionJit)) ? 1 : 0;

    const char *debuggerText = status.cs_debugged ? "debugger attached" : "no debugger";
    char memoryText[96];
    if (sessionJit) {
        snprintf(memoryText, sizeof(memoryText), "JIT memory ready (%s)",
                 route[0] != '\0' ? route : "session");
    } else if (status.executable_memory) {
        snprintf(memoryText, sizeof(memoryText), "executable memory writable");
    } else {
        snprintf(memoryText, sizeof(memoryText), "%s",
                 status.jit_active ? "StikDebug JIT route" : "W^X enforced");
    }
    const char *kernelText = secureKernel == 0 ? "secure_kernel off" : "secure_kernel on";

    pthread_mutex_lock(&gLock);
    snprintf(gJITSummary, sizeof(gJITSummary), "%s, %s, %s",
             status.jit_active ? "JIT on" : "JIT off",
             debuggerText, memoryText);
    pthread_mutex_unlock(&gLock);

    (void)kernelText;
    return status;
}

const char *ephone_jit_summary(void) {
    /* A thread-local copy: the caller reads it after the lock is released. */
    static _Thread_local char copy[256];
    pthread_mutex_lock(&gLock);
    snprintf(copy, sizeof(copy), "%s", gJITSummary);
    pthread_mutex_unlock(&gLock);
    return copy;
}

#pragma mark - Core loading

/* File names in preference order: the JIT-state stem and the base stem, each
   as copy 1 then the extra bundled copies copy2 .. copy8. */
static NSArray<NSString *> *ephoneCoreFileNames(NSString *binaryName, BOOL jitEnabled) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableArray<NSString *> *stems = [NSMutableArray array];
    if (jitEnabled) {
        [stems addObject:[NSString stringWithFormat:@"%@-jit", binaryName]];
    } else {
        [stems addObject:[NSString stringWithFormat:@"%@-interp", binaryName]];
    }
    [stems addObject:binaryName];
    for (NSString *stem in stems) {
        [names addObject:[NSString stringWithFormat:@"lib%@.dylib", stem]];
        for (int copy = 2; copy <= 8; copy++) {
            [names addObject:[NSString stringWithFormat:@"lib%@-copy%d.dylib", stem, copy]];
        }
    }
    return names;
}

static BOOL ephonePathWasLoaded(NSString *path) {
    const char *cPath = path.UTF8String;
    if (cPath == NULL) {
        return NO;
    }
    BOOL loaded = NO;
    pthread_mutex_lock(&gLock);
    for (int index = 0; index < gLoadedPathCount; index++) {
        if (strcmp(gLoadedPaths[index], cPath) == 0) {
            loaded = YES;
            break;
        }
    }
    pthread_mutex_unlock(&gLock);
    return loaded;
}

static void ephoneRememberLoadedPathLocked(const char *path) {
    if (path == NULL || path[0] == '\0') {
        return;
    }
    /* Temporary runtime copies are deleted right after dlopen and always get a
       fresh name, so remembering them would only fill the table and push out
       real core paths. */
    if (ephoneIsRuntimeCorePath([NSString stringWithUTF8String:path])) {
        return;
    }
    for (int index = 0; index < gLoadedPathCount; index++) {
        if (strcmp(gLoadedPaths[index], path) == 0) {
            return;
        }
    }
    if (gLoadedPathCount < 64) {
        snprintf(gLoadedPaths[gLoadedPathCount], PATH_MAX, "%s", path);
        gLoadedPathCount += 1;
    }
}

/* Moves the current core to the resident list. Never dlclose. */
static void ephoneRetireLoadedCoreLocked(void) {
    if (gLibraryHandle != NULL && gLoadedHandleCount < 64) {
        gLoadedHandles[gLoadedHandleCount] = gLibraryHandle;
        gLoadedHandleCount += 1;
    }
    gLibraryHandle = NULL;
    gQemuMain = NULL;
    gFramebuffer = NULL;
    gTouch = NULL;
    gKey = NULL;
    gHMP = NULL;
    gQuit = NULL;
    gIsInterpreter = NULL;
    gCopyFrame = NULL;
    gCoreDirty = 0;
    gLoadedCoreIsJIT = 0;
    gLoadedBinaryName[0] = '\0';
    gCorePath[0] = '\0';
}

static NSArray<NSString *> *ephoneSearchDirectories(void) {
    NSMutableArray<NSString *> *directories = [NSMutableArray array];
    NSBundle *bundle = [NSBundle mainBundle];

    NSString *privateFrameworks = bundle.privateFrameworksPath;
    if (privateFrameworks.length > 0) {
        [directories addObject:privateFrameworks];
    }

    NSString *frameworks = [bundle.bundlePath stringByAppendingPathComponent:@"Frameworks"];
    [directories addObject:frameworks];

    NSString *resourcePath = bundle.resourcePath;
    if (resourcePath.length > 0) {
        [directories addObject:resourcePath];
        [directories addObject:[resourcePath stringByAppendingPathComponent:@"qemu"]];
    }

    [directories addObject:@"/usr/lib"];
    [directories addObject:@"/usr/local/lib"];

    NSArray<NSString *> *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    for (NSString *document in documents) {
        [directories addObject:[document stringByAppendingPathComponent:@"cores"]];
        [directories addObject:document];
    }

    return directories;
}

/* First bundled file for a stem: lib<stem>.dylib, then lib<stem>-copy2.dylib
   and so on, in search folder order. Nil when no file exists. */
static NSString *ephoneFirstCoreFile(NSString *stem) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    [names addObject:[NSString stringWithFormat:@"lib%@.dylib", stem]];
    for (int copy = 2; copy <= 8; copy++) {
        [names addObject:[NSString stringWithFormat:@"lib%@-copy%d.dylib", stem, copy]];
    }
    NSArray<NSString *> *directories = ephoneSearchDirectories();
    NSFileManager *fileManager = [NSFileManager defaultManager];
    for (NSString *name in names) {
        for (NSString *directory in directories) {
            NSString *path = [directory stringByAppendingPathComponent:name];
            if ([fileManager fileExistsAtPath:path]) {
                return path;
            }
        }
    }
    return nil;
}

/* True when a path is a temporary core copy made by ephoneMakeRuntimeCoreCopy.
   Bundled core files are never matched. */
static BOOL ephoneIsRuntimeCorePath(NSString *path) {
    if (path.length == 0) {
        return NO;
    }
    NSString *folder = [[NSTemporaryDirectory() stringByAppendingPathComponent:kEPhoneRuntimeCoreFolder] stringByStandardizingPath];
    NSString *prefix = [folder stringByAppendingString:@"/"];
    return [[path stringByStandardizingPath] hasPrefix:prefix];
}

/* Deletes a temporary core copy. Call it after dlopen: the image is mapped in
   this process and stays valid without the file, so the space comes back at
   once. */
static void ephoneDiscardRuntimeCoreFile(NSString *path) {
    if (ephoneIsRuntimeCorePath(path)) {
        [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
    }
}

/* clonefile makes an APFS copy-on-write clone: a new file with the same signed
   bytes that takes no extra disk space because it is never changed. Returns 1
   when the clone exists. The caller falls back to a full copy when the
   function or the clone is not available. */
static int ephoneCloneFile(NSString *sourcePath, NSString *destinationPath) {
    static EPhoneClonefileFn cloneFn = NULL;
    static int resolved = 0;
    pthread_mutex_lock(&gLock);
    if (!resolved) {
        cloneFn = (EPhoneClonefileFn)dlsym(RTLD_DEFAULT, "clonefile");
        resolved = 1;
    }
    EPhoneClonefileFn fn = cloneFn;
    pthread_mutex_unlock(&gLock);
    const char *source = sourcePath.UTF8String;
    const char *destination = destinationPath.UTF8String;
    if (fn == NULL || source == NULL || destination == NULL) {
        return 0;
    }
    return fn(source, destination, 0) == 0 ? 1 : 0;
}

/* Copies a bundled core to a fresh file in the temporary folder and returns
   its path, or nil with a reason in errorOut. The file is an APFS clone when
   the system allows it, so no free space is needed; otherwise it is a normal
   copy when allowClone is NO or the clone fails. The name continues the bundled -copyN pattern (copy10, copy11, ...),
   so the app's core report still maps it to the base core name. */
static NSString *ephoneMakeRuntimeCoreCopy(NSString *sourcePath, BOOL allowClone, BOOL *clonedOut, NSString **errorOut) {
    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:kEPhoneRuntimeCoreFolder];
    if (clonedOut != NULL) {
        *clonedOut = NO;
    }

    pthread_mutex_lock(&gLock);
    BOOL sweep = (gRuntimeCoreSwept == 0);
    gRuntimeCoreSwept = 1;
    pthread_mutex_unlock(&gLock);
    if (sweep) {
        [fileManager removeItemAtPath:folder error:NULL];
    }

    NSError *error = nil;
    if (![fileManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:&error]) {
        if (errorOut != NULL) {
            *errorOut = [NSString stringWithFormat:@"cannot create the copy folder (%@)",
                         error.localizedDescription ?: @"unknown error"];
        }
        return nil;
    }

    NSString *stem = sourcePath.lastPathComponent;
    if ([stem hasSuffix:@".dylib"]) {
        stem = [stem substringToIndex:stem.length - 6];
    }
    NSRange copyRange = [stem rangeOfString:@"-copy" options:NSBackwardsSearch];
    if (copyRange.location != NSNotFound) {
        NSString *suffix = [stem substringFromIndex:copyRange.location + copyRange.length];
        BOOL numeric = suffix.length > 0;
        for (NSUInteger index = 0; index < suffix.length && numeric; index++) {
            unichar character = [suffix characterAtIndex:index];
            numeric = (character >= '0' && character <= '9');
        }
        if (numeric) {
            stem = [stem substringToIndex:copyRange.location];
        }
    }

    NSString *destination = nil;
    for (int attempt = 0; attempt < 64 && destination == nil; attempt++) {
        pthread_mutex_lock(&gLock);
        gRuntimeCoreCounter += 1;
        int number = 9 + gRuntimeCoreCounter;
        pthread_mutex_unlock(&gLock);
        NSString *candidate = [folder stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@-copy%d.dylib", stem, number]];
        if (![fileManager fileExistsAtPath:candidate]) {
            destination = candidate;
        }
    }
    if (destination == nil) {
        if (errorOut != NULL) {
            *errorOut = @"no free copy name in the temporary folder";
        }
        return nil;
    }

    if (allowClone && ephoneCloneFile(sourcePath, destination)) {
        if (clonedOut != NULL) {
            *clonedOut = YES;
        }
    } else if (![fileManager copyItemAtPath:sourcePath toPath:destination error:&error]) {
        if (errorOut != NULL) {
            *errorOut = [NSString stringWithFormat:@"cannot copy the core to the temporary folder (%@)",
                         error.localizedDescription ?: @"unknown error"];
        }
        return nil;
    }
    return destination;
}

/* Tries to load one core file. Returns 1 when the core is loaded and ready
   (the caller returns 1 at once), 0 otherwise. jitUnavailable is set when a
   JIT core loaded but could not get executable memory, so the remaining JIT
   copies are skipped and the interpreter core is used instead. */
static int ephoneTryLoadCoreFile(NSString *path,
                                 BOOL isJITCore,
                                 BOOL jitRequested,
                                 const char *requestedKey,
                                 NSMutableArray<NSString *> *loadErrors,
                                 BOOL *jitUnavailable,
                                 BOOL *jitFallbackUsed,
                                 NSString **jitFailureDetail) {
    dlerror();
    void *handle = dlopen(path.UTF8String, RTLD_NOW | RTLD_LOCAL);
    if (handle == NULL) {
        const char *loadError = dlerror();
        [loadErrors addObject:[NSString stringWithFormat:@"%@: %@", path,
            loadError ? [NSString stringWithUTF8String:loadError] : @"unknown load error"]];
        ephoneDiscardRuntimeCoreFile(path);
        return 0;
    }

    EPhoneQemuMainFn mainSymbol = (EPhoneQemuMainFn)dlsym(handle, "qemu_main");
    if (mainSymbol == NULL) {
        mainSymbol = (EPhoneQemuMainFn)dlsym(handle, "ephone_qemu_main");
    }
    if (mainSymbol == NULL) {
        [loadErrors addObject:[NSString stringWithFormat:@"%@: loaded, but it exports no qemu_main", path]];
        dlclose(handle);
        ephoneDiscardRuntimeCoreFile(path);
        return 0;
    }

    if (isJITCore) {
        /* Claim the TCG code buffer while StikDebug is attached and can
           prepare it, or reuse the region kept from an earlier JIT core
           copy in this app session. If no region can be had, skip the
           rest of the JIT copies and load the interpreter core below.
           The JIT image is left resident (never dlclose a QEMU image);
           its path is not remembered so a later load can retry it. */
        EPhoneJitPrepareFn prepareJIT =
            (EPhoneJitPrepareFn)dlsym(handle, "ephone_qemu_prepare_jit");
        if (prepareJIT == NULL) {
            *jitFallbackUsed = YES;
            *jitUnavailable = YES;
            *jitFailureDetail = [NSString stringWithFormat:
                @"%@ exports no ephone_qemu_prepare_jit", path];
            [loadErrors addObject:*jitFailureDetail];
            ephoneDiscardRuntimeCoreFile(path);
            return 0;
        }

        void *sessionRw = NULL;
        void *sessionRx = NULL;
        size_t sessionSize = 0;
        pthread_mutex_lock(&gLock);
        sessionRw = gSessionJitRw;
        sessionRx = gSessionJitRx;
        sessionSize = gSessionJitSize;
        pthread_mutex_unlock(&gLock);

        EPhoneJitSetMappingFn setJITMapping =
            (EPhoneJitSetMappingFn)dlsym(handle, "ephone_qemu_set_jit_mapping");
        if (sessionRw != NULL && sessionRx != NULL && setJITMapping != NULL) {
            setJITMapping(sessionRw, sessionRx, sessionSize);
        }

        if (prepareJIT(kEPhoneJitTBSizeBytes) != 1) {
            *jitFallbackUsed = YES;
            *jitUnavailable = YES;
            *jitFailureDetail = [NSString stringWithFormat:
                @"%@ could not get executable memory (in StikDebug, run Enable JIT for ePhone with universal.js)", path];
            [loadErrors addObject:*jitFailureDetail];
            ephoneDiscardRuntimeCoreFile(path);
            return 0;
        }

        if (sessionRw == NULL) {
            /* First JIT copy in this session: keep the prepared region
               so later copies can reuse it after StikDebug detaches. */
            EPhoneJitGetMappingFn getJITMapping =
                (EPhoneJitGetMappingFn)dlsym(handle, "ephone_qemu_get_jit_mapping");
            EPhoneJitRouteFn routeFn =
                (EPhoneJitRouteFn)dlsym(handle, "ephone_qemu_jit_route");
            void *rw = NULL;
            void *rx = NULL;
            size_t size = 0;
            if (getJITMapping != NULL &&
                getJITMapping(&rw, &rx, &size) == 1 &&
                rw != NULL && rx != NULL && size > 0) {
                const char *route = routeFn != NULL ? routeFn() : NULL;
                pthread_mutex_lock(&gLock);
                if (gSessionJitRw == NULL) {
                    gSessionJitRw = rw;
                    gSessionJitRx = rx;
                    gSessionJitSize = size;
                    snprintf(gSessionJitRoute, sizeof(gSessionJitRoute), "%s",
                             route != NULL ? route : "JIT");
                }
                pthread_mutex_unlock(&gLock);
            }
        }
    }

    NSString *loadedMessage = nil;
    if (*jitFallbackUsed || (jitRequested && !isJITCore)) {
        loadedMessage = @"QEMU interpreter core loaded: the JIT core was not used (executable memory was not granted, or its copies were used already).";
    } else if (isJITCore) {
        char route[32] = "";
        pthread_mutex_lock(&gLock);
        snprintf(route, sizeof(route), "%s", gSessionJitRoute);
        pthread_mutex_unlock(&gLock);
        loadedMessage = [NSString stringWithFormat:@"QEMU core loaded. JIT memory: %s.",
                         route[0] != '\0' ? route : "ready"];
    } else {
        loadedMessage = @"QEMU core loaded.";
    }

    pthread_mutex_lock(&gLock);
    gLibraryHandle = handle;
    gQemuMain = mainSymbol;
    gFramebuffer = (EPhoneFramebufferFn)dlsym(handle, "ephone_qemu_framebuffer");
    gCopyFrame = (EPhoneCopyFrameFn)dlsym(handle, "ephone_qemu_copy_frame");
    gTouch = (EPhoneTouchFn)dlsym(handle, "ephone_qemu_touch");
    gKey = (EPhoneKeyFn)dlsym(handle, "ephone_qemu_key");
    gHMP = (EPhoneHMPFn)dlsym(handle, "ephone_qemu_hmp");
    gQuit = (EPhoneQuitFn)dlsym(handle, "ephone_qemu_quit");
    gIsInterpreter = (EPhoneInterpreterFn)dlsym(handle, "ephone_qemu_is_interpreter");
    gCoreDirty = 0;
    gLoadedCoreIsJIT = isJITCore ? 1 : 0;
    snprintf(gCorePath, sizeof(gCorePath), "%s", path.UTF8String ?: "");
    ephoneRememberLoadedPathLocked(path.UTF8String);
    snprintf(gLoadedBinaryName, sizeof(gLoadedBinaryName), "%s", requestedKey);
    snprintf(gError, sizeof(gError), "%s", loadedMessage.UTF8String ?: "");
    pthread_mutex_unlock(&gLock);

    /* The temporary copy has done its job. The image is mapped and stays
       loaded until the app closes; deleting the file gives the space back. */
    ephoneDiscardRuntimeCoreFile(path);
    return 1;
}

/* Loads a fresh temporary copy of one bundled core. A clone that dlopen
   refuses gets one retry as a plain copy, because the failed copy is deleted
   again before the retry. Returns 1 when the copy loaded. */
static int ephoneTryRuntimeCore(NSString *source,
                                BOOL isJITCore,
                                BOOL jitRequested,
                                const char *requestedKey,
                                NSMutableArray<NSString *> *loadErrors,
                                BOOL *jitUnavailable,
                                BOOL *jitFallbackUsed,
                                NSString **jitFailureDetail,
                                NSString **runtimeError) {
    for (int pass = 0; pass < 2; pass++) {
        NSString *copyError = nil;
        BOOL cloned = NO;
        NSString *copyPath = ephoneMakeRuntimeCoreCopy(source, pass == 0, &cloned, &copyError);
        if (copyPath == nil) {
            if (runtimeError != NULL) {
                *runtimeError = copyError;
            }
            return 0;
        }
        if (ephoneTryLoadCoreFile(copyPath, isJITCore, jitRequested, requestedKey,
                                  loadErrors, jitUnavailable, jitFallbackUsed, jitFailureDetail)) {
            return 1;
        }
        /* Only a clone is worth a second attempt: a plain copy failed as it is. */
        if (!cloned || (isJITCore && jitUnavailable != NULL && *jitUnavailable)) {
            return 0;
        }
    }
    return 0;
}

int ephone_qemu_load_core(const char *binaryName, int jitEnabled) {
    if (binaryName == NULL) {
        ephoneSetError(@"The QEMU core name is empty.");
        return 0;
    }

    char requestedKey[80];
    snprintf(requestedKey, sizeof(requestedKey), "%s%s", binaryName, jitEnabled ? "-jit" : "-interp");

    pthread_mutex_lock(&gLock);
    if (gLibraryHandle != NULL && gQemuMain != NULL &&
        strcmp(gLoadedBinaryName, requestedKey) == 0 && !gCoreDirty &&
        (jitEnabled == 0 || gLoadedCoreIsJIT != 0)) {
        /* Already loaded and not started yet (for example a core test). Do not
           reuse an interpreter fallback when JIT is requested again. */
        pthread_mutex_unlock(&gLock);
        return 1;
    }
    if (atomic_load(&gRunning)) {
        pthread_mutex_unlock(&gLock);
        ephoneSetError(@"Stop the running machine before loading a core for another brand or JIT mode.");
        return 0;
    }
    ephoneRetireLoadedCoreLocked();
    pthread_mutex_unlock(&gLock);

    NSString *baseName = [NSString stringWithUTF8String:binaryName];
    NSArray<NSString *> *fileNames = ephoneCoreFileNames(baseName, jitEnabled != 0);
    NSArray<NSString *> *directories = ephoneSearchDirectories();

    NSMutableArray<NSString *> *loadErrors = [NSMutableArray array];
    BOOL foundAnyFile = NO;
    BOOL foundUnusedFile = NO;
    BOOL jitUnavailable = NO;
    BOOL jitFallbackUsed = NO;
    NSString *jitFailureDetail = nil;

    /* First use the bundled copies that have not been loaded in this session. */
    for (NSString *fileName in fileNames) {
        BOOL isJITCore = [fileName rangeOfString:@"-jit"].location != NSNotFound;
        if (isJITCore && jitUnavailable) {
            continue;
        }
        for (NSString *directory in directories) {
            NSString *path = [directory stringByAppendingPathComponent:fileName];
            if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
                continue;
            }
            foundAnyFile = YES;
            if (ephonePathWasLoaded(path)) {
                continue;
            }
            foundUnusedFile = YES;
            if (ephoneTryLoadCoreFile(path, isJITCore, jitEnabled != 0, requestedKey,
                                      loadErrors, &jitUnavailable, &jitFallbackUsed, &jitFailureDetail)) {
                return 1;
            }
        }
    }

    /* Every bundled copy is in use (or no bundled copy loaded). Clone the
       bundled core to a fresh file in the temporary folder and load that, so
       one app session can boot more than 3 ARM64 or 2 x86 times. */
    NSString *runtimeError = nil;
    if (jitEnabled != 0 && !jitUnavailable) {
        NSString *jitSource = ephoneFirstCoreFile([baseName stringByAppendingString:@"-jit"]);
        if (jitSource != nil &&
            ephoneTryRuntimeCore(jitSource, YES, jitEnabled != 0, requestedKey, loadErrors,
                                 &jitUnavailable, &jitFallbackUsed, &jitFailureDetail, &runtimeError)) {
            return 1;
        }
    }
    NSArray<NSString *> *interpreterStems = @[
        [baseName stringByAppendingString:@"-interp"],
        baseName
    ];
    for (NSString *stem in interpreterStems) {
        NSString *source = ephoneFirstCoreFile(stem);
        if (source == nil) {
            continue;
        }
        if (ephoneTryRuntimeCore(source, NO, jitEnabled != 0, requestedKey, loadErrors,
                                 &jitUnavailable, &jitFallbackUsed, &jitFailureDetail, &runtimeError)) {
            return 1;
        }
    }

    NSString *message = nil;
    if (jitFailureDetail != nil) {
        /* Skip the JIT detail itself: the interpreter error is what is missing. */
        NSString *interpreterDetail = runtimeError;
        for (NSString *entry in [loadErrors reverseObjectEnumerator]) {
            if (![entry isEqualToString:jitFailureDetail]) {
                interpreterDetail = entry;
                break;
            }
        }
        if (interpreterDetail.length == 0) {
            interpreterDetail = @"no interpreter core file was found";
        }
        message = [NSString stringWithFormat:
            @"The JIT core could not start: %@. The interpreter core could not be loaded either: %@",
            jitFailureDetail, interpreterDetail];
    } else if (foundAnyFile && !foundUnusedFile && loadErrors.count == 0) {
        message = [NSString stringWithFormat:
            @"All bundled copies of the %@ QEMU core have already been used in this app session, and the app could not make a fresh copy: %@.",
            baseName, runtimeError.length > 0 ? runtimeError : @"unknown error"];
    } else if (foundAnyFile || loadErrors.count > 0) {
        NSString *detail = loadErrors.lastObject ?: @"The core did not export qemu_main.";
        if ([detail rangeOfString:kEPhoneRuntimeCoreFolder].location != NSNotFound) {
            message = [NSString stringWithFormat:
                @"The QEMU core could not start. %@ Close ePhone fully from the app switcher, open it again and tap Boot.",
                detail];
        } else {
            message = [NSString stringWithFormat:
                @"The QEMU core file is present, but it did not load. %@ The dylib must be signed with the same certificate as the app, and the Frameworks folder must be inside the signed app.",
                detail];
        }
    } else {
        message = [NSString stringWithFormat:
            @"No QEMU core found. Add lib%@.dylib (interpreter) or lib%@-jit.dylib (JIT) to the app's Frameworks folder.",
            baseName, baseName];
    }
    ephoneSetError(message);
    return 0;
}

int ephone_qemu_core_available(void) {
    int available = 0;
    pthread_mutex_lock(&gLock);
    available = (gLibraryHandle != NULL && gQemuMain != NULL) ? 1 : 0;
    pthread_mutex_unlock(&gLock);
    return available;
}

const char *ephone_qemu_core_path(void) {
    static _Thread_local char copy[PATH_MAX];
    pthread_mutex_lock(&gLock);
    snprintf(copy, sizeof(copy), "%s", gCorePath);
    pthread_mutex_unlock(&gLock);
    return copy;
}

void ephone_qemu_unload_core(void) {
    if (atomic_load(&gRunning)) {
        return;
    }
    pthread_mutex_lock(&gLock);
    ephoneRetireLoadedCoreLocked();
    snprintf(gError, sizeof(gError), "%s", "No QEMU core loaded.");
    pthread_mutex_unlock(&gLock);
}

#pragma mark - Execution

static void *ephoneQemuThread(void *context) {
    (void)context;

    EPhoneQemuMainFn mainSymbol = NULL;
    pthread_mutex_lock(&gLock);
    mainSymbol = gQemuMain;
    pthread_mutex_unlock(&gLock);

    int exitCode = -1;
    if (mainSymbol != NULL) {
        exitCode = mainSymbol(gArgCount, (const char **)gArguments);
    }

    char message[256];
    snprintf(message, sizeof(message), "QEMU exited with code %d.", exitCode);
    /* Publish the message before the exit code and the running flag, so a
       watcher that sees gRunning == 0 always reads this run's result. */
    ephoneSetError([NSString stringWithUTF8String:message]);
    atomic_store(&gLastExitCode, exitCode);
    atomic_store(&gRunning, 0);
    return NULL;
}

static void ephoneFreeArguments(void) {
    if (gArguments == NULL) {
        return;
    }
    for (int index = 0; index < gArgCount; index++) {
        free(gArguments[index]);
    }
    free(gArguments);
    gArguments = NULL;
    gArgCount = 0;
}

int ephone_qemu_start_lines(const char *arguments) {
    if (!ephone_qemu_core_available()) {
        ephoneSetError(@"Cannot start: no QEMU core is loaded.");
        return -1;
    }
    if (arguments == NULL || arguments[0] == '\0') {
        ephoneSetError(@"Cannot start: the argument list is empty.");
        return -3;
    }
    /* Claim the run before touching the shared argument list. A second start
       (for example a stale boot and a retry) then fails here instead of
       freeing the argument list that the first run's QEMU thread reads. */
    if (atomic_exchange(&gRunning, 1) == 1) {
        ephoneSetError(@"Cannot start: QEMU is already running.");
        return -2;
    }

    ephoneFreeArguments();

    NSString *joined = [NSString stringWithUTF8String:arguments];
    if (joined.length == 0) {
        atomic_store(&gRunning, 0);
        ephoneSetError(@"Cannot start: the argument list is not valid UTF-8.");
        return -3;
    }
    NSArray<NSString *> *lines = [joined componentsSeparatedByString:@"\n"];
    int argc = (int)lines.count;
    /* QEMU parses argv[1..]. The app sends options only, so add a program
       name when the first line starts with a dash. */
    BOOL needsProgramName = (lines.count == 0 || [lines.firstObject hasPrefix:@"-"]);
    int offset = needsProgramName ? 1 : 0;
    int total = argc + offset;

    gArguments = calloc((size_t)total + 1, sizeof(char *));
    if (gArguments == NULL) {
        atomic_store(&gRunning, 0);
        ephoneSetError(@"Cannot start: out of memory for the argument list.");
        return -4;
    }

    gArgCount = total;
    BOOL allocated = YES;
    if (needsProgramName) {
        gArguments[0] = strdup("qemu-system-aarch64");
        if (gArguments[0] == NULL) {
            allocated = NO;
        }
    }
    for (int index = 0; allocated && index < argc; index++) {
        const char *line = lines[(NSUInteger)index].UTF8String;
        gArguments[index + offset] = line != NULL ? strdup(line) : NULL;
        if (gArguments[index + offset] == NULL) {
            allocated = NO;
        }
    }
    if (!allocated) {
        /* A NULL argv entry would crash QEMU inside its option parser. */
        ephoneFreeArguments();
        atomic_store(&gRunning, 0);
        ephoneSetError(@"Cannot start: out of memory for the argument list.");
        return -4;
    }
    gArguments[total] = NULL;

    atomic_store(&gLastExitCode, -1);
    pthread_mutex_lock(&gLock);
    gCoreDirty = 1;
    pthread_mutex_unlock(&gLock);

    pthread_t thread;
    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    /* QEMU's main loop is not shy with stack. The default iOS stack is too small. */
    pthread_attr_setstacksize(&attributes, 16 * 1024 * 1024);
    int created = pthread_create(&thread, &attributes, ephoneQemuThread, NULL);
    pthread_attr_destroy(&attributes);
    if (created != 0) {
        pthread_mutex_lock(&gLock);
        gCoreDirty = 0;
        pthread_mutex_unlock(&gLock);
        ephoneFreeArguments();
        /* Release the claim only after the argument list is freed, so the
           next start never sees a half-freed list. */
        atomic_store(&gRunning, 0);
        ephoneSetError(@"Cannot start: the QEMU thread was not created.");
        return -5;
    }
    pthread_detach(thread);
    return 0;
}

void ephone_qemu_stop(void) {
    EPhoneHMPFn hmp = NULL;
    EPhoneQuitFn quit = NULL;
    pthread_mutex_lock(&gLock);
    hmp = gHMP;
    quit = gQuit;
    pthread_mutex_unlock(&gLock);

    if (atomic_load(&gRunning)) {
        if (quit != NULL) {
            quit();
        } else if (hmp != NULL) {
            hmp("quit");
        }
    }

    for (int attempt = 0; attempt < 30; attempt++) {
        if (!atomic_load(&gRunning)) {
            return;
        }
        usleep(100 * 1000);
    }

    ephoneSetError(@"QEMU did not stop. The core must handle the monitor 'quit' command.");
}

int ephone_qemu_is_running(void) {
    return atomic_load(&gRunning) ? 1 : 0;
}

int ephone_qemu_last_exit_clean(void) {
    return atomic_load(&gLastExitCode) == 0 ? 1 : 0;
}

#pragma mark - Input and display

void ephone_qemu_send_touch(int slot, int down, int x, int y) {
    EPhoneTouchFn touch = NULL;
    pthread_mutex_lock(&gLock);
    touch = gTouch;
    BOOL running = atomic_load(&gRunning) != 0;
    pthread_mutex_unlock(&gLock);

    if (!running) {
        return;
    }
    if (touch != NULL) {
        touch(slot, down, x, y);
    } else {
        ephoneSetError(@"The loaded core has no touch injection hook.");
    }
}

void ephone_qemu_send_key(int linuxKeyCode, int down) {
    EPhoneKeyFn key = NULL;
    pthread_mutex_lock(&gLock);
    key = gKey;
    BOOL running = atomic_load(&gRunning) != 0;
    pthread_mutex_unlock(&gLock);

    if (!running) {
        return;
    }
    if (key != NULL) {
        key(linuxKeyCode, down);
    } else {
        ephoneSetError(@"The loaded core has no key injection hook.");
    }
}

int ephone_qemu_send_hmp(const char *command) {
    if (command == NULL) {
        return 0;
    }

    EPhoneHMPFn hmp = NULL;
    pthread_mutex_lock(&gLock);
    hmp = gHMP;
    BOOL running = atomic_load(&gRunning) != 0;
    pthread_mutex_unlock(&gLock);

    if (!running) {
        ephoneSetError(@"Cannot send a monitor command: the machine is not running.");
        return 0;
    }
    if (hmp == NULL) {
        ephoneSetError(@"The loaded core has no monitor hook.");
        return 0;
    }

    hmp(command);
    return 1;
}

int ephone_qemu_get_frame(EPhoneFrame *frame) {
    if (frame == NULL || !atomic_load(&gRunning)) {
        return 0;
    }

    EPhoneFramebufferFn provider = NULL;
    pthread_mutex_lock(&gLock);
    provider = gFramebuffer;
    pthread_mutex_unlock(&gLock);

    if (provider == NULL) {
        return 0;
    }

    EPhoneFrame current;
    memset(&current, 0, sizeof(current));
    if (provider(&current) != 1 || current.bytes == NULL || current.width <= 0 || current.height <= 0) {
        return 0;
    }

    *frame = current;
    return 1;
}

int32_t ephone_qemu_copy_frame(uint8_t *destination, int32_t capacity,
                               int32_t *width, int32_t *height,
                               int32_t *bytesPerRow, int32_t *pixelFormat) {
    if (width != NULL) {
        *width = 0;
    }
    if (height != NULL) {
        *height = 0;
    }
    if (bytesPerRow != NULL) {
        *bytesPerRow = 0;
    }
    if (pixelFormat != NULL) {
        *pixelFormat = 0;
    }
    if (!atomic_load(&gRunning)) {
        return 0;
    }

    EPhoneCopyFrameFn copier = NULL;
    pthread_mutex_lock(&gLock);
    copier = gCopyFrame;
    pthread_mutex_unlock(&gLock);

    if (copier != NULL) {
        /* The adapter copies under its display lock, so the bytes stay valid
           even when QEMU resizes or frees its surface. A core without this
           hook is refused at load time, so there is no unlocked fallback. */
        return copier(destination, capacity, width, height, bytesPerRow, pixelFormat);
    }
    return 0;
}

int ephone_qemu_has_framebuffer(void) {
    int available = 0;
    pthread_mutex_lock(&gLock);
    /* Only a core with ephone_qemu_copy_frame can hand out frames safely. */
    available = (gCopyFrame != NULL) ? 1 : 0;
    pthread_mutex_unlock(&gLock);
    return available;
}

int ephone_qemu_interpreter_core(void) {
    pthread_mutex_lock(&gLock);
    EPhoneInterpreterFn interp = gIsInterpreter;
    pthread_mutex_unlock(&gLock);
    return interp != NULL ? interp() : 0;
}

const char *ephone_qemu_last_error(void) {
    static _Thread_local char copy[2048];
    pthread_mutex_lock(&gLock);
    snprintf(copy, sizeof(copy), "%s", gError);
    pthread_mutex_unlock(&gLock);
    return copy;
}

uint64_t ephone_available_memory(void) {
    return (uint64_t)os_proc_available_memory();
}
