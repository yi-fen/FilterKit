#!/usr/bin/env bash
# Pass-through replacement for Theos' FAKEROOT wrapper on macOS runners.
#
# Theos invokes the wrapper in two forms:
#   $FAKEROOT -r [-p <persistence>] <package-command ...>   # deb.mk internal-package
#   $FAKEROOT -c                                            # stage.mk before-stage cleanup
#
# The Homebrew fakeroot dylib shipped on the runner is built as arm64 and cannot
# be inserted into a process the runner loads as arm64e; dyld aborts with
# "incompatible architecture (have arm64, need arm64e)". On macOS packaging a
# jailbreak DEB does not require a fake-root filesystem, so this wrapper drops
# the Theos fakeroot flags and execs the real command directly, without injecting
# any fakeroot dylib. It changes packaging ownership handling only; it does not
# deploy, inject, write plugin directories, or touch entitlements.
set -euo pipefail

while [[ $# -gt 0 ]]; do
    case "$1" in
        -p) shift 2 ;;            # Theos persistence path argument
        -r) shift ;;              # required (package) mode flag
        -c) exit 0 ;;             # persistence cleanup: nothing to persist
        *) break ;;
    esac
done

exec "$@"
