# FilterKit 0.0.9

FilterKit 0.0.9 is the privileged-execution evidence and deployment-readiness audit stage, based on 0.0.8 transaction and Journal infrastructure.

- Multi-file and ZIP inputs continue to share `PluginImportBatchService`.
- ZIP entries are streamed to an isolated disk workspace; the original ZIP is not copied to another temporary ZIP file.
- Dylib validation reads only the Mach-O magic prefix.
- Same-volume file publication is accurately described as no-replace hard-link publication without a content copy; cross-volume fallback remains bounded and verified.
- A durable transaction record tracks each plugin's dylib/plist pair through planned, prepared, committing, committed, rollback, and recovery-required states.
- `FileDeploymentTransactionJournal` atomically persists metadata and never stores dylib payload bytes.
- `JournaledPluginDeployment` coordinates prepare, commit, verification, rollback, and startup recovery through an injected privileged backend contract.
- One plugin is one transaction; a multi-plugin batch remains a set of independent transactions.
- DEB remains delegated to APT/DPKG and is not mixed into manual dylib deployment.

**Important:** No verified privileged backend is currently installed in the composition root. `FilterKitFactory` continues to use `UnavailableInjectionDeployment` (fail-closed). The new journal/transaction coordinator is implemented and tested with a backend test double, but Rootless/RootHide device deployment, Persona 99 signing capability, Helper authentication, and ElleKit runtime loading remain unverified.

See `Documentation/0.0.9-特权执行能力审计与边界.md` for the privilege audit and validation boundaries. The default deployment backend remains fail-closed; no iOS jailbreak privilege is claimed.

## Manual online DEB build

Use GitHub Actions → **FilterKit Manual DEB Build** → **Run workflow** and choose `rootless` or `roothide`. The workflow runs on `macos-latest`, resolves the Swift package, runs tests, generates the iOS app project with XcodeGen, builds with the installed Xcode, signs Mach-O payloads with `ldid`, and packages the app as a DEB with the matching Theos distribution. See `Documentation/Manual-Online-Build.md`.

The DEB build does not imply that the currently fail-closed injection backend has gained privileged deployment capability.
