#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <stdint.h>
#include <stddef.h>

typedef NS_ENUM(NSInteger, FKIconLookupStatus) {
    FKIconLookupStatusSuccess = 0,
    FKIconLookupStatusUnavailable = 1,
    FKIconLookupStatusEmptyImage = 2,
    FKIconLookupStatusException = 3
};

FOUNDATION_EXPORT FKIconLookupStatus FKLookupApplicationIcon(NSString * _Nonnull bundleIdentifier,
                                                               CGFloat scale,
                                                               UIImage * _Nullable * _Nullable imageOut);

/// Resolves a RootHide jbroot-based path through the runtime libroothide symbol.
/// Returns nil when libroothide is not loaded or the conversion fails.
FOUNDATION_EXPORT NSString * _Nullable FKRootHideJBRootPath(NSString * _Nonnull path);

/// Runs a tightly-scoped Persona 99 identity probe using /usr/bin/id.
/// Returns 0 when the child was spawned and reaped; output is malloc-owned and must be freed.
FOUNDATION_EXPORT int32_t FKRunPersona99IdentityProbe(int32_t * _Nullable spawnError,
                                                        int32_t * _Nullable childExitStatus,
                                                        char * _Nullable * _Nullable output);
FOUNDATION_EXPORT void FKFreeBridgeCString(char * _Nullable value);
FOUNDATION_EXPORT void FKFreeBridgeBuffer(void * _Nullable value);


/// Reads the connected AF_UNIX peer PID and binds its live kernel CDHash to the matching
/// CodeDirectory in the executable image. Also inspects the live kernel entitlement blob and
/// checks process start identity before/after inspection. Private csops/proc interfaces may be
/// unavailable; failure must remain fail-closed. This is not a Mach audit token.
FOUNDATION_EXPORT int32_t FKInspectLocalSocketPeer(int32_t socketFD, int32_t * _Nullable peerPID,
                                                    uint32_t * _Nullable peerUID, uint32_t * _Nullable peerGID,
                                                    int32_t * _Nullable codeSignatureValid,
                                                    char * _Nullable * _Nullable executablePath,
                                                    char * _Nullable * _Nullable signingIdentifier,
                                                    char * _Nullable * _Nullable teamIdentifier,
                                                    int32_t * _Nullable personaManagementEntitled,
                                                    int32_t * _Nullable spawnSubsystemRootEntitled,
                                                    int32_t * _Nullable adHocSigned,
                                                    char * _Nullable * _Nullable codeDirectoryHash,
                                                    uint64_t * _Nullable processStartTime);

/// Returns the current process' kernel CDHash-bound CodeDirectory identity. Ad-hoc signatures
/// have no Team Identifier; callers must explicitly compare the ad-hoc state of both peers.
FOUNDATION_EXPORT int32_t FKInspectCurrentCodeDirectoryIdentity(char * _Nullable * _Nullable signingIdentifier,
                                                                 char * _Nullable * _Nullable teamIdentifier,
                                                                 int32_t * _Nullable adHocSigned,
                                                                 char * _Nullable * _Nullable codeDirectoryHash);

/// Launches a bundled, fixed-purpose worker through Persona 99 and exchanges one bounded
/// length-prefixed frame over an inherited full-duplex AF_UNIX socket. The worker can query
/// LOCAL_PEERPID on this socket. The caller must verify the worker path is inside its signed app bundle.
FOUNDATION_EXPORT int32_t FKRunPersona99Worker(const char * _Nonnull workerPath,
                                                const uint8_t * _Nonnull requestFrame, size_t requestLength,
                                                int32_t * _Nullable spawnError,
                                                int32_t * _Nullable childExitStatus,
                                                uint8_t * _Nullable * _Nullable responseFrame,
                                                size_t * _Nullable responseLength);


/// Inspects the running process' final code signature through Security.framework SecTask APIs.
/// Status is non-zero when inspection APIs are unavailable; entitlement flags are true only
/// when the observed signed entitlement value is CFBoolean true.
FOUNDATION_EXPORT int32_t FKInspectCurrentCodeSigning(int32_t * _Nullable inspectionStatus,
                                                       char * _Nullable * _Nullable signingIdentifier,
                                                       int32_t * _Nullable personaManagementEntitled,
                                                       int32_t * _Nullable spawnSubsystemRootEntitled);
