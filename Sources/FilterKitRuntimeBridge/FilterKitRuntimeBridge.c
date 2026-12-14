#include "FilterKitRuntimeBridge.h"
#include <stddef.h>
#if defined(__APPLE__)
#include <dlfcn.h>

static void *fk_find_symbol(const char *const *paths, size_t count, const char *symbolName) {
    void *symbol = dlsym(RTLD_DEFAULT, symbolName);
    if (symbol) return symbol;
    for (size_t i = 0; i < count; i++) {
        void *handle = dlopen(paths[i], RTLD_NOW | RTLD_LOCAL);
        if (!handle) continue;
        symbol = dlsym(handle, symbolName);
        if (symbol) return symbol; /* Keep the handle loaded for the function lifetime. */
    }
    return NULL;
}
#endif

const char *fk_roothide_jbroot_root(void) {
#if defined(__APPLE__)
    typedef const char *(*jbroot_fn)(const char *);
    static const char *const candidates[] = {
        "@rpath/libroothide.dylib",
        "@loader_path/.jbroot/usr/lib/libroothide.dylib",
        "/usr/lib/libroothide.dylib",
        "/var/jb/usr/lib/libroothide.dylib"
    };
    void *symbol = fk_find_symbol(candidates, sizeof(candidates) / sizeof(candidates[0]), "jbroot");
    if (!symbol) return NULL;
    jbroot_fn fn = (jbroot_fn)symbol;
    return fn("/");
#else
    return NULL;
#endif
}


const char *fk_roothide_jbroot_path(const char *path) {
#if defined(__APPLE__)
    if (!path) return NULL;
    typedef const char *(*jbroot_fn)(const char *);
    static const char *const candidates[] = {
        "@rpath/libroothide.dylib",
        "@loader_path/.jbroot/usr/lib/libroothide.dylib",
        "/usr/lib/libroothide.dylib",
        "/var/jb/usr/lib/libroothide.dylib"
    };
    void *symbol = fk_find_symbol(candidates, sizeof(candidates) / sizeof(candidates[0]), "jbroot");
    if (!symbol) return NULL;
    jbroot_fn fn = (jbroot_fn)symbol;
    return fn(path);
#else
    (void)path;
    return NULL;
#endif
}

const char *fk_libroot_jbroot_prefix(void) {
#if defined(__APPLE__)
    typedef const char *(*prefix_fn)(void);
    static const char *const candidates[] = {
        "@rpath/libroot.dylib",
        "@loader_path/.jbroot/usr/lib/libroot.dylib",
        "/usr/lib/libroot.dylib",
        "/var/jb/usr/lib/libroot.dylib",
        "@loader_path/.jbroot/usr/lib/libjailbreak.dylib",
        "/usr/lib/libjailbreak.dylib",
        "/var/jb/usr/lib/libjailbreak.dylib"
    };
    void *symbol = fk_find_symbol(candidates, sizeof(candidates) / sizeof(candidates[0]), "libroot_get_jbroot_prefix");
    if (!symbol) return NULL;
    prefix_fn fn = (prefix_fn)symbol;
    return fn();
#else
    return NULL;
#endif
}
