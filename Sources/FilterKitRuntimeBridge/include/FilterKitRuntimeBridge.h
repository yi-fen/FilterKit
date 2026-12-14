#ifndef FILTERKIT_RUNTIME_BRIDGE_H
#define FILTERKIT_RUNTIME_BRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

/// Returns the active RootHide jbroot path when RootHide's documented jbroot symbol is loaded.
/// The returned pointer is owned by the provider and must not be freed.
const char *fk_roothide_jbroot_root(void);
const char *fk_roothide_jbroot_path(const char *path);

/// Returns the active libroot jbroot prefix when libroot is available.
/// The returned pointer is owned by libroot and must not be freed.
const char *fk_libroot_jbroot_prefix(void);

#ifdef __cplusplus
}
#endif
#endif
