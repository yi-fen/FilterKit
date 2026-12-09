#import "FilterKitApplePrivateBridge.h"
#import <objc/runtime.h>
#import <math.h>
#import <dlfcn.h>
#import <stdlib.h>
#import <TargetConditionals.h>
#import <stdint.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <sys/types.h>
#import <fcntl.h>
#import <mach-o/loader.h>
#import <CommonCrypto/CommonDigest.h>
#import <sys/stat.h>
#import <string.h>

// iPhoneOS SDK does not expose <libproc.h> / <sys/proc_info.h> (those live in the macOS
// SDK only). The proc_pidinfo / proc_pidpath prototypes and the proc_bsdinfo layout are
// copied from the open XNU proc_info.h so this bridge can compile against the iOS SDK
// without the macOS-only header. Private interfaces may be unavailable at runtime; every
// caller below still treats failure as unavailable evidence and fails closed.
#ifndef PROC_PIDTBSDINFO
#define PROC_PIDTBSDINFO 3
#endif
#ifndef PROC_PIDPATHINFO_MAXSIZE
#define PROC_PIDPATHINFO_MAXSIZE 4096
#endif

struct proc_bsdinfo {
    uint32_t pbi_flags;
    uint32_t pbi_status;
    uint32_t pbi_xstatus;
    uint32_t pbi_pid;
    uint32_t pbi_ppid;
    uid_t pbi_uid;
    gid_t pbi_gid;
    uid_t pbi_ruid;
    gid_t pbi_rgid;
    uid_t pbi_svuid;
    gid_t pbi_svgid;
    uint32_t rfu_1;
    char pbi_comm[16];
    char pbi_name[32];
    uint32_t pbi_nfiles;
    uint32_t pbi_pgid;
    uint32_t pbi_pjobc;
    uint32_t e_tdev;
    uint32_t e_tpgid;
    int32_t pbi_nice;
    uint64_t pbi_start_tvsec;
    uint64_t pbi_start_tvusec;
};

extern int proc_pidinfo(int pid, int flavor, uint64_t arg, void *buffer, int buffersize);
extern int proc_pidpath(int pid, void *buffer, uint32_t buffersize);

FKIconLookupStatus FKLookupApplicationIcon(NSString *bundleIdentifier, CGFloat scale, UIImage **imageOut) {
    if (imageOut) *imageOut = nil;
    @try {
        SEL selector = NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
        Method method = class_getClassMethod(UIImage.class, selector);
        if (!method) return FKIconLookupStatusUnavailable;
        typedef id (*IconFunction)(id, SEL, NSString *, NSInteger, CGFloat);
        IconFunction function = (IconFunction)method_getImplementation(method);
        id value = function(UIImage.class, selector, bundleIdentifier, 0, scale);
        if (![value isKindOfClass:UIImage.class]) return FKIconLookupStatusEmptyImage;
        UIImage *image = (UIImage *)value;
        if (!isfinite(image.size.width) || !isfinite(image.size.height) || image.size.width <= 0 || image.size.height <= 0)
            return FKIconLookupStatusEmptyImage;
        if (imageOut) *imageOut = image;
        return FKIconLookupStatusSuccess;
    } @catch (NSException *exception) {
        (void)exception;
        return FKIconLookupStatusException;
    }
}

static BOOL FKStringHasEmbeddedNul(NSString *value) {
    unichar nul = 0;
    return [value rangeOfString:[NSString stringWithCharacters:&nul length:1]].location != NSNotFound;
}

NSString *FKRootHideJBRootPath(NSString *path) {
    if (![path isKindOfClass:NSString.class] || ![path hasPrefix:@"/"] ||
        [path containsString:@".."] || FKStringHasEmbeddedNul(path)) return nil;
    typedef const char *(*JBRootAllocFunction)(const char *);
    JBRootAllocFunction function = (JBRootAllocFunction)dlsym(RTLD_DEFAULT, "jbroot_alloc");
    if (!function) return nil;
    const char *converted = function(path.UTF8String);
    if (!converted) return nil;
    NSString *result = [NSString stringWithUTF8String:converted];
    free((void *)converted);
    if (![result isKindOfClass:NSString.class] || ![result hasPrefix:@"/"] ||
        [result containsString:@".."] || FKStringHasEmbeddedNul(result)) return nil;
    return result;
}


#import <spawn.h>
#import <sys/wait.h>
#import <unistd.h>
#import <errno.h>
#import <signal.h>

#ifndef POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE
#define POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE 0x1
#endif

typedef int (*FKSetPersonaFunction)(posix_spawnattr_t *, uid_t, uint32_t);
typedef int (*FKSetPersonaUIDFunction)(posix_spawnattr_t *, uid_t);
typedef int (*FKSetPersonaGIDFunction)(posix_spawnattr_t *, gid_t);

void FKFreeBridgeCString(char *value) {
    free(value);
}

void FKFreeBridgeBuffer(void *value) {
    free(value);
}

int32_t FKRunPersona99IdentityProbe(int32_t *spawnError, int32_t *childExitStatus, char **output) {
    if (spawnError) *spawnError = 0;
    if (childExitStatus) *childExitStatus = -1;
    if (output) *output = NULL;

#if !TARGET_OS_IOS
    if (spawnError) *spawnError = ENOTSUP;
    return ENOTSUP;
#else
    FKSetPersonaFunction setPersona = (FKSetPersonaFunction)dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_np");
    FKSetPersonaUIDFunction setPersonaUID = (FKSetPersonaUIDFunction)dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_uid_np");
    FKSetPersonaGIDFunction setPersonaGID = (FKSetPersonaGIDFunction)dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_gid_np");
    if (!setPersona || !setPersonaUID || !setPersonaGID) {
        if (spawnError) *spawnError = ENOSYS;
        return ENOSYS;
    }

    int pipeFDs[2] = {-1, -1};
    if (pipe(pipeFDs) != 0) {
        int error = errno;
        if (spawnError) *spawnError = error;
        return error;
    }

    posix_spawnattr_t attributes;
    posix_spawn_file_actions_t actions;
    int status = posix_spawnattr_init(&attributes);
    if (status != 0) goto cleanup_pipe;
    status = posix_spawn_file_actions_init(&actions);
    if (status != 0) goto cleanup_attr;

    status = setPersona(&attributes, 99, POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE);
    if (status == 0) status = setPersonaUID(&attributes, 0);
    if (status == 0) status = setPersonaGID(&attributes, 0);
    if (status == 0) status = posix_spawn_file_actions_adddup2(&actions, pipeFDs[1], STDOUT_FILENO);
    if (status == 0) status = posix_spawn_file_actions_addclose(&actions, pipeFDs[0]);
    if (status == 0) status = posix_spawn_file_actions_addclose(&actions, pipeFDs[1]);
    if (status != 0) goto cleanup_actions;

    pid_t child = 0;
    char *const argv[] = {(char *)"id", NULL};
    extern char **environ;
    status = posix_spawn(&child, "/usr/bin/id", &actions, &attributes, argv, environ);
    if (status != 0) goto cleanup_actions;

    close(pipeFDs[1]);
    pipeFDs[1] = -1;
    char buffer[4097];
    size_t used = 0;
    while (used < sizeof(buffer) - 1) {
        ssize_t count = read(pipeFDs[0], buffer + used, sizeof(buffer) - 1 - used);
        if (count > 0) { used += (size_t)count; continue; }
        if (count < 0 && errno == EINTR) continue;
        break;
    }
    buffer[used] = '\0';
    if (output) *output = strdup(buffer);

    int waitStatus = 0;
    while (waitpid(child, &waitStatus, 0) < 0) {
        if (errno == EINTR) continue;
        status = errno;
        break;
    }
    if (status == 0 && childExitStatus) {
        *childExitStatus = WIFEXITED(waitStatus) ? WEXITSTATUS(waitStatus) : (WIFSIGNALED(waitStatus) ? 128 + WTERMSIG(waitStatus) : -1);
    }

cleanup_actions:
    posix_spawn_file_actions_destroy(&actions);
cleanup_attr:
    posix_spawnattr_destroy(&attributes);
cleanup_pipe:
    if (pipeFDs[0] >= 0) close(pipeFDs[0]);
    if (pipeFDs[1] >= 0) close(pipeFDs[1]);
    if (status != 0 && spawnError) *spawnError = status;
    return status;
#endif
}


#import <CoreFoundation/CoreFoundation.h>

typedef CFTypeRef (*FKSecTaskCreateFromSelfFunction)(CFAllocatorRef);
typedef CFTypeRef (*FKSecTaskCopyValueForEntitlementFunction)(CFTypeRef, CFStringRef, CFErrorRef *);
typedef CFStringRef (*FKSecTaskCopySigningIdentifierFunction)(CFTypeRef, CFErrorRef *);

int32_t FKInspectCurrentCodeSigning(int32_t *inspectionStatus, char **signingIdentifier,
                                    int32_t *personaManagementEntitled, int32_t *spawnSubsystemRootEntitled) {
    if (inspectionStatus) *inspectionStatus = -1;
    if (signingIdentifier) *signingIdentifier = NULL;
    if (personaManagementEntitled) *personaManagementEntitled = 0;
    if (spawnSubsystemRootEntitled) *spawnSubsystemRootEntitled = 0;
#if !TARGET_OS_IOS
    if (inspectionStatus) *inspectionStatus = ENOTSUP;
    return ENOTSUP;
#else
    // Security.framework is loaded explicitly; relying on RTLD_DEFAULT would make
    // inspection depend on an unrelated framework having loaded it first.
    static void *securityHandle = NULL;
    if (!securityHandle) securityHandle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW | RTLD_LOCAL);
    if (!securityHandle) { if (inspectionStatus) *inspectionStatus = ENOENT; return ENOENT; }
    FKSecTaskCreateFromSelfFunction createTask = (FKSecTaskCreateFromSelfFunction)dlsym(securityHandle, "SecTaskCreateFromSelf");
    FKSecTaskCopyValueForEntitlementFunction copyValue = (FKSecTaskCopyValueForEntitlementFunction)dlsym(securityHandle, "SecTaskCopyValueForEntitlement");
    FKSecTaskCopySigningIdentifierFunction copyIdentifier = (FKSecTaskCopySigningIdentifierFunction)dlsym(securityHandle, "SecTaskCopySigningIdentifier");
    if (!createTask || !copyValue || !copyIdentifier) {
        if (inspectionStatus) *inspectionStatus = ENOSYS;
        return ENOSYS;
    }
    CFTypeRef task = createTask(kCFAllocatorDefault);
    if (!task) { if (inspectionStatus) *inspectionStatus = EACCES; return EACCES; }
    CFErrorRef error = NULL;
    CFStringRef identifier = copyIdentifier(task, &error);
    if (error) { CFRelease(error); error = NULL; }
    if (identifier && CFGetTypeID(identifier) == CFStringGetTypeID() && signingIdentifier) {
        CFIndex length = CFStringGetMaximumSizeForEncoding(CFStringGetLength(identifier), kCFStringEncodingUTF8) + 1;
        char *buffer = (char *)malloc((size_t)length);
        if (buffer && CFStringGetCString(identifier, buffer, length, kCFStringEncodingUTF8)) *signingIdentifier = buffer;
        else free(buffer);
    }
    if (identifier) CFRelease(identifier);
    CFTypeRef persona = copyValue(task, CFSTR("com.apple.private.persona-mgmt"), &error);
    if (error) { CFRelease(error); error = NULL; }
    CFTypeRef spawn = copyValue(task, CFSTR("com.apple.private.spawn-subsystem-root"), &error);
    if (error) { CFRelease(error); error = NULL; }
    if (personaManagementEntitled) *personaManagementEntitled = persona && CFGetTypeID(persona) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)persona);
    if (spawnSubsystemRootEntitled) *spawnSubsystemRootEntitled = spawn && CFGetTypeID(spawn) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)spawn);
    if (persona) CFRelease(persona);
    if (spawn) CFRelease(spawn);
    CFRelease(task);
    if (inspectionStatus) *inspectionStatus = 0;
    return 0;
#endif
}

#import <poll.h>
#import <time.h>

static int FKWriteAll(int fd, const uint8_t *bytes, size_t length) {
    size_t offset = 0;
    while (offset < length) {
        ssize_t count = write(fd, bytes + offset, length - offset);
        if (count > 0) { offset += (size_t)count; continue; }
        if (count < 0 && errno == EINTR) continue;
        return count == 0 ? EPIPE : errno;
    }
    return 0;
}

static int FKReadExactWithTimeout(int fd, uint8_t *bytes, size_t length, int timeoutMilliseconds) {
    size_t offset = 0;
    while (offset < length) {
        struct pollfd descriptor = { .fd = fd, .events = POLLIN };
        int ready;
        do { ready = poll(&descriptor, 1, timeoutMilliseconds); } while (ready < 0 && errno == EINTR);
        if (ready == 0) return ETIMEDOUT;
        if (ready < 0) return errno;
        ssize_t count = read(fd, bytes + offset, length - offset);
        if (count > 0) { offset += (size_t)count; continue; }
        if (count < 0 && errno == EINTR) continue;
        return count == 0 ? EPIPE : errno;
    }
    return 0;
}

/// Darwin csops operation numbers used by the jailbreak reference implementation.
/// They are private kernel interfaces: every failure is treated as unavailable evidence.
#ifndef CS_OPS_STATUS
#define CS_OPS_STATUS 0
#endif
#ifndef CS_OPS_CDHASH
#define CS_OPS_CDHASH 5
#endif
#ifndef CS_OPS_ENTITLEMENTS_BLOB
#define CS_OPS_ENTITLEMENTS_BLOB 7
#endif
#ifndef CS_ADHOC
#define CS_ADHOC 0x00000002
#endif
#ifndef CS_VALID
#define CS_VALID 0x00000001
#endif
#define FK_CDHASH_LENGTH 20
#define FK_MAX_ENTITLEMENTS_BLOB (256u * 1024u)
#define FK_CSMAGIC_EMBEDDED_ENTITLEMENTS 0xfade7171u
#define FK_CSMAGIC_EMBEDDED_SIGNATURE 0xfade0cc0u
#define FK_CSMAGIC_CODEDIRECTORY 0xfade0c02u
#define FK_LC_CODE_SIGNATURE 0x1du
#define FK_CODEDIRECTORY_VERSION_TEAM_ID 0x20200u

static uint32_t FKReadBE32(const uint8_t *bytes) {
    return ((uint32_t)bytes[0] << 24) | ((uint32_t)bytes[1] << 16) |
           ((uint32_t)bytes[2] << 8) | (uint32_t)bytes[3];
}

static char *FKCopyCodeDirectoryString(const uint8_t *directory, size_t length, uint32_t offset) {
    if (offset == 0 || offset >= length) return NULL;
    const uint8_t *terminator = memchr(directory + offset, 0, length - offset);
    if (!terminator) return NULL;
    size_t stringLength = (size_t)(terminator - (directory + offset));
    char *result = (char *)malloc(stringLength + 1);
    if (!result) return NULL;
    memcpy(result, directory + offset, stringLength);
    result[stringLength] = '\0';
    return result;
}

static int FKReadExactAt(int fd, void *buffer, size_t length, off_t offset) {
    uint8_t *bytes = (uint8_t *)buffer;
    size_t consumed = 0;
    while (consumed < length) {
        ssize_t count = pread(fd, bytes + consumed, length - consumed, offset + (off_t)consumed);
        if (count > 0) { consumed += (size_t)count; continue; }
        if (count < 0 && errno == EINTR) continue;
        return count == 0 ? EIO : errno;
    }
    return 0;
}

/// Extracts identifier/team from the exact CodeDirectory whose CDHash is reported by the
/// kernel for the running process. The kernel CS_VALID bit is checked separately; the on-disk
/// file is never trusted merely because it resides at the expected path.
static int FKReadMatchingCodeDirectory(const char *path, const uint8_t expectedCDHash[FK_CDHASH_LENGTH],
                                       char **identifierOut, char **teamOut) {
    if (identifierOut) *identifierOut = NULL;
    if (teamOut) *teamOut = NULL;
    int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return errno;
    struct stat fileInfo;
    if (fstat(fd, &fileInfo) != 0) { int e = errno; close(fd); return e; }
    if (!S_ISREG(fileInfo.st_mode) || fileInfo.st_size < (off_t)sizeof(struct mach_header_64)) {
        close(fd); return EINVAL;
    }

    struct mach_header_64 header;
    int status = FKReadExactAt(fd, &header, sizeof(header), 0);
    if (status != 0) { close(fd); return status; }
    if (header.magic != MH_MAGIC_64 || header.ncmds == 0 || header.ncmds > 4096 ||
        header.sizeofcmds == 0 || header.sizeofcmds > 16u * 1024u * 1024u) {
        close(fd); return ENOEXEC;
    }
    uint8_t *commands = (uint8_t *)malloc(header.sizeofcmds);
    if (!commands) { close(fd); return ENOMEM; }
    status = FKReadExactAt(fd, commands, header.sizeofcmds, (off_t)sizeof(header));
    if (status != 0) { free(commands); close(fd); return status; }

    uint32_t signatureOffset = 0, signatureSize = 0;
    size_t commandOffset = 0;
    for (uint32_t index = 0; index < header.ncmds; index++) {
        if (commandOffset + sizeof(struct load_command) > header.sizeofcmds) { status = ENOEXEC; break; }
        struct load_command *command = (struct load_command *)(commands + commandOffset);
        if (command->cmdsize < sizeof(struct load_command) || commandOffset + command->cmdsize > header.sizeofcmds) { status = ENOEXEC; break; }
        if (command->cmd == FK_LC_CODE_SIGNATURE) {
            if (command->cmdsize < sizeof(struct linkedit_data_command)) { status = ENOEXEC; break; }
            struct linkedit_data_command *signature = (struct linkedit_data_command *)command;
            signatureOffset = signature->dataoff;
            signatureSize = signature->datasize;
            break;
        }
        commandOffset += command->cmdsize;
    }
    free(commands);
    if (status == 0 && (signatureOffset == 0 || signatureSize < 12 || signatureSize > 8u * 1024u * 1024u ||
        (uint64_t)signatureOffset + signatureSize > (uint64_t)fileInfo.st_size)) status = ENOEXEC;
    uint8_t *signatureBlob = NULL;
    if (status == 0) {
        signatureBlob = (uint8_t *)malloc(signatureSize);
        if (!signatureBlob) status = ENOMEM;
        else status = FKReadExactAt(fd, signatureBlob, signatureSize, (off_t)signatureOffset);
    }
    close(fd);
    if (status != 0) { free(signatureBlob); return status; }

    if (FKReadBE32(signatureBlob) != FK_CSMAGIC_EMBEDDED_SIGNATURE ||
        FKReadBE32(signatureBlob + 4) < 12 || FKReadBE32(signatureBlob + 4) > signatureSize) {
        free(signatureBlob); return ENOEXEC;
    }
    uint32_t superLength = FKReadBE32(signatureBlob + 4);
    uint32_t count = FKReadBE32(signatureBlob + 8);
    if (count > 4096 || 12u + (uint64_t)count * 8u > superLength) { free(signatureBlob); return ENOEXEC; }

    status = ENOENT;
    for (uint32_t index = 0; index < count; index++) {
        const uint8_t *entry = signatureBlob + 12u + (size_t)index * 8u;
        uint32_t offset = FKReadBE32(entry + 4);
        if (offset > superLength - 8) continue;
        const uint8_t *directory = signatureBlob + offset;
        if (FKReadBE32(directory) != FK_CSMAGIC_CODEDIRECTORY) continue;
        uint32_t directoryLength = FKReadBE32(directory + 4);
        uint32_t version = FKReadBE32(directory + 8);
        if (directoryLength < 44 || directoryLength > superLength - offset) continue;
        uint8_t hashSize = directory[36];
        uint8_t hashType = directory[37];
        uint8_t digest[CC_SHA256_DIGEST_LENGTH] = {0};
        if (hashType == 1 && hashSize == CC_SHA1_DIGEST_LENGTH) {
            CC_SHA1(directory, (CC_LONG)directoryLength, digest);
        } else if ((hashType == 2 && hashSize == CC_SHA256_DIGEST_LENGTH) ||
                   (hashType == 3 && hashSize == FK_CDHASH_LENGTH)) {
            CC_SHA256(directory, (CC_LONG)directoryLength, digest);
        } else {
            continue;
        }
        if (memcmp(digest, expectedCDHash, FK_CDHASH_LENGTH) != 0) continue;
        uint32_t identifierOffset = FKReadBE32(directory + 20);
        char *identifier = FKCopyCodeDirectoryString(directory, directoryLength, identifierOffset);
        uint32_t teamOffset = version >= FK_CODEDIRECTORY_VERSION_TEAM_ID && directoryLength >= 52
            ? FKReadBE32(directory + 48) : 0;
        char *team = teamOffset ? FKCopyCodeDirectoryString(directory, directoryLength, teamOffset) : NULL;
        if (!identifier || identifier[0] == '\0') { free(identifier); free(team); status = ENOEXEC; break; }
        if (identifierOut) *identifierOut = identifier; else free(identifier);
        if (teamOut) *teamOut = team; else free(team);
        status = 0;
        break;
    }
    free(signatureBlob);
    return status;
}

int32_t FKInspectCurrentCodeDirectoryIdentity(char **signingIdentifier, char **teamIdentifier,
                                               int32_t *adHocSigned, char **codeDirectoryHash) {
    if (signingIdentifier) *signingIdentifier = NULL;
    if (teamIdentifier) *teamIdentifier = NULL;
    if (adHocSigned) *adHocSigned = 0;
    if (codeDirectoryHash) *codeDirectoryHash = NULL;
#if !TARGET_OS_IOS
    return ENOTSUP;
#else
    typedef int (*FKCSOpsFunction)(pid_t, unsigned int, void *, size_t);
    FKCSOpsFunction csopsFunction = (FKCSOpsFunction)dlsym(RTLD_DEFAULT, "csops");
    if (!csopsFunction) return ENOSYS;
    uint32_t flags = 0;
    uint8_t cdhash[FK_CDHASH_LENGTH] = {0};
    if (csopsFunction(getpid(), CS_OPS_STATUS, &flags, sizeof(flags)) != 0) return errno;
    if ((flags & CS_VALID) == 0) return EAUTH;
    if (csopsFunction(getpid(), CS_OPS_CDHASH, cdhash, sizeof(cdhash)) != 0) return errno;
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (proc_pidpath(getpid(), path, sizeof(path)) <= 0) return ESRCH;
    char *identifier = NULL;
    char *team = NULL;
    int status = FKReadMatchingCodeDirectory(path, cdhash, &identifier, &team);
    if (status != 0) { free(identifier); free(team); return status; }
    static const char hex[] = "0123456789abcdef";
    char hashString[FK_CDHASH_LENGTH * 2 + 1];
    for (size_t index = 0; index < FK_CDHASH_LENGTH; index++) {
        hashString[index * 2] = hex[cdhash[index] >> 4];
        hashString[index * 2 + 1] = hex[cdhash[index] & 0x0f];
    }
    hashString[sizeof(hashString) - 1] = '\0';
    if (signingIdentifier) *signingIdentifier = identifier; else free(identifier);
    if (teamIdentifier) *teamIdentifier = team; else free(team);
    if (adHocSigned) *adHocSigned = (flags & CS_ADHOC) != 0;
    if (codeDirectoryHash) *codeDirectoryHash = strdup(hashString);
    return 0;
#endif
}

static int FKReadPeerEntitlementFlags(pid_t pid, int32_t *personaEntitled, int32_t *spawnRootEntitled) {
    if (personaEntitled) *personaEntitled = 0;
    if (spawnRootEntitled) *spawnRootEntitled = 0;
    typedef int (*FKCSOpsFunction)(pid_t, unsigned int, void *, size_t);
    FKCSOpsFunction csopsFunction = (FKCSOpsFunction)dlsym(RTLD_DEFAULT, "csops");
    if (!csopsFunction) return ENOSYS;
    uint8_t *blob = (uint8_t *)calloc(1, FK_MAX_ENTITLEMENTS_BLOB);
    if (!blob) return ENOMEM;
    int result = csopsFunction(pid, CS_OPS_ENTITLEMENTS_BLOB, blob, FK_MAX_ENTITLEMENTS_BLOB);
    if (result != 0) { int e = errno; free(blob); return e; }
    uint32_t magic = FKReadBE32(blob);
    uint32_t length = FKReadBE32(blob + 4);
    if (magic != FK_CSMAGIC_EMBEDDED_ENTITLEMENTS || length < 9 || length > FK_MAX_ENTITLEMENTS_BLOB) {
        free(blob); return EPROTO;
    }
    CFDataRef plistData = CFDataCreate(kCFAllocatorDefault, blob + 8, (CFIndex)length - 8);
    free(blob);
    if (!plistData) return ENOMEM;
    CFErrorRef error = NULL;
    CFPropertyListRef propertyList = CFPropertyListCreateWithData(kCFAllocatorDefault, plistData,
        kCFPropertyListImmutable, NULL, &error);
    CFRelease(plistData);
    if (error) CFRelease(error);
    if (!propertyList) return EPROTO;
    if (CFGetTypeID(propertyList) != CFDictionaryGetTypeID()) { CFRelease(propertyList); return EPROTO; }
    CFDictionaryRef entitlements = (CFDictionaryRef)propertyList;
    CFTypeRef persona = CFDictionaryGetValue(entitlements, CFSTR("com.apple.private.persona-mgmt"));
    CFTypeRef spawn = CFDictionaryGetValue(entitlements, CFSTR("com.apple.private.spawn-subsystem-root"));
    if (personaEntitled) *personaEntitled = persona && CFGetTypeID(persona) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)persona);
    if (spawnRootEntitled) *spawnRootEntitled = spawn && CFGetTypeID(spawn) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)spawn);
    CFRelease(propertyList);
    return 0;
}

/// Reads the connected socket's kernel peer PID, verifies the live process code-signing
/// state, obtains its CDHash and entitlement blob through csops, and binds the CDHash to the
/// matching CodeDirectory in the peer executable. PID start-time and CDHash are sampled again
/// after inspection to reject PID reuse/racing process replacement. Any unavailable private
/// kernel operation fails closed.
int32_t FKInspectLocalSocketPeer(int32_t socketFD, int32_t *peerPID, uint32_t *peerUID,
                                 uint32_t *peerGID, int32_t *codeSignatureValid,
                                 char **executablePath, char **signingIdentifier,
                                 char **teamIdentifier, int32_t *personaManagementEntitled,
                                 int32_t *spawnSubsystemRootEntitled, int32_t *adHocSigned,
                                 char **codeDirectoryHash, uint64_t *processStartTime) {
    if (peerPID) *peerPID = -1;
    if (peerUID) *peerUID = UINT32_MAX;
    if (peerGID) *peerGID = UINT32_MAX;
    if (codeSignatureValid) *codeSignatureValid = 0;
    if (executablePath) *executablePath = NULL;
    if (signingIdentifier) *signingIdentifier = NULL;
    if (teamIdentifier) *teamIdentifier = NULL;
    if (personaManagementEntitled) *personaManagementEntitled = 0;
    if (spawnSubsystemRootEntitled) *spawnSubsystemRootEntitled = 0;
    if (adHocSigned) *adHocSigned = 0;
    if (codeDirectoryHash) *codeDirectoryHash = NULL;
    if (processStartTime) *processStartTime = 0;
#if !TARGET_OS_IOS
    (void)socketFD;
    return ENOTSUP;
#else
#ifndef LOCAL_PEERPID
#define LOCAL_PEERPID 2
#endif
    pid_t pid = -1;
    socklen_t pidLength = sizeof(pid);
    if (getsockopt(socketFD, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidLength) != 0) return errno;
    if (pid <= 1 || pidLength != sizeof(pid)) return EPROTO;

    struct proc_bsdinfo before, after;
    memset(&before, 0, sizeof(before));
    memset(&after, 0, sizeof(after));
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &before, sizeof(before)) != sizeof(before)) return ESRCH;
    if (before.pbi_pid != (uint32_t)pid) return ESRCH;

    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    int pathLength = proc_pidpath(pid, path, sizeof(path));
    if (pathLength <= 0 || pathLength >= (int)sizeof(path)) return ESRCH;

    typedef int (*FKCSOpsFunction)(pid_t, unsigned int, void *, size_t);
    FKCSOpsFunction csopsFunction = (FKCSOpsFunction)dlsym(RTLD_DEFAULT, "csops");
    if (!csopsFunction) return ENOSYS;
    uint32_t signingFlags = 0;
    if (csopsFunction(pid, CS_OPS_STATUS, &signingFlags, sizeof(signingFlags)) != 0) return errno;
    if ((signingFlags & CS_VALID) == 0) return EAUTH;

    uint8_t cdhash[FK_CDHASH_LENGTH] = {0};
    if (csopsFunction(pid, CS_OPS_CDHASH, cdhash, sizeof(cdhash)) != 0) return errno;
    char *identifier = NULL;
    char *team = NULL;
    int status = FKReadMatchingCodeDirectory(path, cdhash, &identifier, &team);
    if (status != 0) { free(identifier); free(team); return status; }

    int32_t personaEntitled = 0, spawnEntitled = 0;
    status = FKReadPeerEntitlementFlags(pid, &personaEntitled, &spawnEntitled);
    if (status != 0) { free(identifier); free(team); return status; }

    uint32_t finalFlags = 0;
    uint8_t finalCDHash[FK_CDHASH_LENGTH] = {0};
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &after, sizeof(after)) != sizeof(after) ||
        after.pbi_pid != before.pbi_pid || after.pbi_uid != before.pbi_uid || after.pbi_gid != before.pbi_gid ||
        after.pbi_start_tvsec != before.pbi_start_tvsec || after.pbi_start_tvusec != before.pbi_start_tvusec ||
        csopsFunction(pid, CS_OPS_STATUS, &finalFlags, sizeof(finalFlags)) != 0 ||
        (finalFlags & CS_VALID) == 0 ||
        csopsFunction(pid, CS_OPS_CDHASH, finalCDHash, sizeof(finalCDHash)) != 0 ||
        memcmp(cdhash, finalCDHash, sizeof(cdhash)) != 0) {
        free(identifier); free(team); return ESTALE;
    }

    static const char hex[] = "0123456789abcdef";
    char hashString[FK_CDHASH_LENGTH * 2 + 1];
    for (size_t index = 0; index < FK_CDHASH_LENGTH; index++) {
        hashString[index * 2] = hex[cdhash[index] >> 4];
        hashString[index * 2 + 1] = hex[cdhash[index] & 0x0f];
    }
    hashString[sizeof(hashString) - 1] = '\0';

    if (peerPID) *peerPID = (int32_t)pid;
    if (peerUID) *peerUID = (uint32_t)before.pbi_uid;
    if (peerGID) *peerGID = (uint32_t)before.pbi_gid;
    if (codeSignatureValid) *codeSignatureValid = 1;
    if (adHocSigned) *adHocSigned = (signingFlags & CS_ADHOC) != 0;
    if (executablePath) *executablePath = strdup(path);
    if (signingIdentifier) *signingIdentifier = identifier; else free(identifier);
    if (teamIdentifier) *teamIdentifier = team; else free(team);
    if (personaManagementEntitled) *personaManagementEntitled = personaEntitled;
    if (spawnSubsystemRootEntitled) *spawnSubsystemRootEntitled = spawnEntitled;
    if (codeDirectoryHash) *codeDirectoryHash = strdup(hashString);
    if (processStartTime) *processStartTime = ((uint64_t)before.pbi_start_tvsec << 32) ^ before.pbi_start_tvusec;
    return 0;
#endif
}

int32_t FKRunPersona99Worker(const char *workerPath, const uint8_t *requestFrame, size_t requestLength,
                             int32_t *spawnError, int32_t *childExitStatus,
                             uint8_t **responseFrame, size_t *responseLength) {
    if (spawnError) *spawnError = 0;
    if (childExitStatus) *childExitStatus = -1;
    if (responseFrame) *responseFrame = NULL;
    if (responseLength) *responseLength = 0;
#if !TARGET_OS_IOS
    (void)workerPath; (void)requestFrame; (void)requestLength;
    if (spawnError) *spawnError = ENOTSUP;
    return ENOTSUP;
#else
    if (!workerPath || workerPath[0] != '/' || !requestFrame || requestLength < 5 || requestLength > 65540 ||
        !responseFrame || !responseLength) {
        if (spawnError) *spawnError = EINVAL;
        return EINVAL;
    }
    FKSetPersonaFunction setPersona = (FKSetPersonaFunction)dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_np");
    FKSetPersonaUIDFunction setPersonaUID = (FKSetPersonaUIDFunction)dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_uid_np");
    FKSetPersonaGIDFunction setPersonaGID = (FKSetPersonaGIDFunction)dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_gid_np");
    if (!setPersona || !setPersonaUID || !setPersonaGID) {
        if (spawnError) *spawnError = ENOSYS;
        return ENOSYS;
    }

    // A single full-duplex AF_UNIX socket replaces anonymous stdin/stdout pipes. The worker
    // can ask the kernel for LOCAL_PEERPID on this connected socket; ordinary pipes cannot
    // provide that peer credential. This still does not provide an audit token.
    int sockets[2] = {-1, -1};
    int status = socketpair(AF_UNIX, SOCK_STREAM, 0, sockets);
    if (status != 0) { status = errno; goto worker_cleanup; }
#ifdef SO_NOSIGPIPE
    int noSignal = 1;
    if (setsockopt(sockets[0], SOL_SOCKET, SO_NOSIGPIPE, &noSignal, sizeof(noSignal)) != 0 ||
        setsockopt(sockets[1], SOL_SOCKET, SO_NOSIGPIPE, &noSignal, sizeof(noSignal)) != 0) {
        status = errno;
        goto worker_cleanup;
    }
#endif

    posix_spawnattr_t attributes;
    posix_spawn_file_actions_t actions;
    status = posix_spawnattr_init(&attributes);
    if (status != 0) goto worker_cleanup;
    status = posix_spawn_file_actions_init(&actions);
    if (status != 0) { posix_spawnattr_destroy(&attributes); goto worker_cleanup; }

    status = setPersona(&attributes, 99, POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE);
    if (status == 0) status = setPersonaUID(&attributes, 0);
    if (status == 0) status = setPersonaGID(&attributes, 0);
    if (status == 0) status = posix_spawn_file_actions_adddup2(&actions, sockets[1], STDIN_FILENO);
    if (status == 0) status = posix_spawn_file_actions_adddup2(&actions, sockets[1], STDOUT_FILENO);
    if (status == 0) status = posix_spawn_file_actions_addclose(&actions, sockets[0]);
    if (status == 0) status = posix_spawn_file_actions_addclose(&actions, sockets[1]);
    if (status != 0) goto worker_cleanup_actions;

    pid_t child = 0;
    char *const argv[] = {(char *)workerPath, (char *)"--socket-v3", NULL};
    extern char **environ;
    status = posix_spawn(&child, workerPath, &actions, &attributes, argv, environ);
    if (status != 0) goto worker_cleanup_actions;

    close(sockets[1]); sockets[1] = -1;
    status = FKWriteAll(sockets[0], requestFrame, requestLength);
    if (status == 0 && shutdown(sockets[0], SHUT_WR) != 0) status = errno;
    if (status != 0) kill(child, SIGKILL);

    uint8_t header[4] = {0};
    if (status == 0) status = FKReadExactWithTimeout(sockets[0], header, sizeof(header), 5000);
    uint32_t payloadLength = ((uint32_t)header[0] << 24) | ((uint32_t)header[1] << 16) |
                             ((uint32_t)header[2] << 8) | (uint32_t)header[3];
    if (status == 0 && (payloadLength == 0 || payloadLength > 65536)) status = EPROTO;
    uint8_t *response = NULL;
    if (status == 0) {
        response = (uint8_t *)malloc((size_t)payloadLength + 4);
        if (!response) status = ENOMEM;
    }
    if (status == 0) {
        memcpy(response, header, 4);
        status = FKReadExactWithTimeout(sockets[0], response + 4, payloadLength, 5000);
    }
    close(sockets[0]); sockets[0] = -1;
    if (status != 0 && response) { free(response); response = NULL; }

    if (status != 0) kill(child, SIGKILL);
    int waitStatus = 0;
    BOOL reaped = NO;
    for (int attempt = 0; attempt < 100; attempt++) {
        pid_t waited = waitpid(child, &waitStatus, WNOHANG);
        if (waited == child) { reaped = YES; break; }
        if (waited < 0 && errno != EINTR) { if (status == 0) status = errno; break; }
        struct timespec pause = { .tv_sec = 0, .tv_nsec = 50000000 };
        nanosleep(&pause, NULL);
    }
    if (!reaped) {
        kill(child, SIGKILL);
        while (waitpid(child, &waitStatus, 0) < 0 && errno == EINTR) {}
        if (status == 0) status = ETIMEDOUT;
    }
    if (WIFEXITED(waitStatus) && childExitStatus) *childExitStatus = WEXITSTATUS(waitStatus);
    else if (WIFSIGNALED(waitStatus) && childExitStatus) *childExitStatus = 128 + WTERMSIG(waitStatus);
    if (status == 0 && response) {
        *responseFrame = response;
        *responseLength = (size_t)payloadLength + 4;
    } else if (response) {
        free(response);
    }

worker_cleanup_actions:
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);
worker_cleanup:
    if (sockets[0] >= 0) close(sockets[0]);
    if (sockets[1] >= 0) close(sockets[1]);
    if (status != 0 && spawnError) *spawnError = status;
    return status;
#endif
}
