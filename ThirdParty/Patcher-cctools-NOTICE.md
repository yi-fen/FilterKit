# Third-party tool notice: RootHide Patcher cctools

FilterKit includes unmodified `otool` and `install_name_tool` executable resources copied from the user-provided `Patcher.zip` archive, under `Patcher/UmbraPatcher/cctools/`.

The binaries identify themselves as Apple cctools 973.0.1. FilterKit uses them as standalone command-line tools; it does not link against them or modify their contents. Runtime first prefers matching tools already present in the active bootstrap, and falls back to these bundled resources.

The supplied Patcher archive contains the Patcher project's GPL-3.0 license, but does not contain a separate cctools license/source bundle. The cctools tools are retained byte-for-byte from the supplied archive. Before redistributing FilterKit outside this project, verify and include the applicable upstream cctools license and corresponding-source notices for these binaries.
