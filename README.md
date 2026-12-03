# external_titanium

AOSP `android_app_import` prebuilt module for [Titanium Browser for Android](https://github.com/jqssun/android-titanium-browser) (`io.github.jqssun.helium`), tracked in Git LFS for custom Android ROMs.

## What and why

Titanium Browser is an open-source, Chromium-based Android browser derived from GrapheneOS Vanadium with extension support. This repository provides drop-in, presigned prebuilt APKs (`arm64` and `arm`) so ROM builds install Titanium on `/product` while letting users update directly from GitHub Releases, Google Play, or Obtainium.

**Scope note:** Upstream ships the standalone browser APK only. This repository does **not** provide Android SystemWebView or Trichrome libraries; keep your ROM's existing WebView provider (`webview` or `WebViewGoogle-Stub`) intact.

## Quick start (ROM maintainers)

1. Ensure `git-lfs` is installed on the build host (`git lfs install`).
2. Add the project to your ROM manifest (assuming a `gitlab` remote pointing to `https://gitlab.com`):

   ```xml
   <project path="external/titanium"
            name="tracenplayground/external_titanium"
            remote="gitlab"
            revision="main"
            clone-depth="1" />
   ```

3. Sync the repository and verify LFS binaries are materialized (not ~130-byte pointer files):

   ```bash
   repo sync external/titanium
   git -C external/titanium lfs pull
   ```

4. Add `Titanium` to `PRODUCT_PACKAGES` for non-GMS / vanilla targets (for example inside `ifeq ($(TARGET_DISABLES_GMS), true)`):

   ```makefile
   PRODUCT_PACKAGES += \
       Titanium
   ```

5. Build the module to verify Soong integration:

   ```bash
   source build/envsetup.sh
   lunch <target>
   m Titanium
   ```

## Architecture and layout

| Path | Purpose | Notes |
|---|---|---|
| `Android.bp` | Soong `android_app_import` module (`Titanium`) | `product_specific`, `presigned`, `preprocessed`, overrides `Jelly` and `Browser2` |
| `prebuilt/arm64/Titanium.apk` | `arm64-v8a` APK (`io.github.jqssun.helium`) | Tracked via Git LFS |
| `prebuilt/arm/Titanium.apk` | `armeabi-v7a` APK (`io.github.jqssun.helium`) | Tracked via Git LFS |
| `VERSION` | Current upstream tag | Compared by `update.sh` and CI |
| `SHA256SUMS` | SHA-256 digests for both APKs | Checked after every download |
| `update.sh` | Attested downloader and inspector | Runs `gh attestation verify`, `aapt2`, and `readelf -lW` |
| `.gitlab-ci.yml` | Bi-weekly / manual GitLab updater | Uses `GIT_LFS_SKIP_SMUDGE: "1"` |

Unsupported ABIs (`x86`, `x86_64`) are safely skipped by Soong's `android_app_import` whenever no `apk` is declared for those architectures. `Android.bp` also sets `enforce_uses_libs: false` alongside `dex_preopt: { enabled: false }` so `android.ext.adservices` does not require patching `packages/modules/AdServices` visibility. Do **not** add `Chrome-Stub` or `webview` to `overrides` unless you intentionally want to replace GMS Chrome on GMS builds.

## Updating APKs

### Local update

```bash
cd external/titanium
./update.sh --dry-run            # check latest tag and asset URLs without downloading
./update.sh --commit             # download latest, verify attestation + ELF alignment, commit (-s)
./update.sh --tag v158.0.8127.107 --force
```

`update.sh` refuses any APK that fails `gh attestation verify -R jqssun/android-titanium-browser`, checks `io.github.jqssun.helium` package/ABI metadata via `aapt2`, and logs arm64 `.so` `LOAD` segment alignments via `readelf -lW`.

### Automated GitLab CI setup

`.gitlab-ci.yml` runs on GitLab pipeline schedules and manual triggers without downloading old LFS blobs (`GIT_LFS_SKIP_SMUDGE: "1"`). Set up two items once in the GitLab UI:

1. **Access token variable:** Create a Project Access Token (`Settings -> Access Tokens`, role **Maintainer**, scope `write_repository`) and store it as a **masked** CI variable named `GITLAB_PUSH_TOKEN` (`Settings -> CI/CD -> Variables`).
2. **Bi-weekly schedule:** Under `Build -> Pipeline schedules`, create a schedule on branch `main` with cron `0 6 1,15 * *` (06:00 UTC on the 1st and 15th of each month).

To pull a release immediately, open `Build -> Pipelines -> Run pipeline`, optionally set `TAG` (leave blank for latest) or `PRUNE_HISTORY` (`true`/`false`), and run.

### Reclaiming GitLab LFS storage (10 GiB limit)

Bi-weekly updates add ~546 MB per release (~1.07 GiB/month). Before repository storage nears GitLab's 10 GiB free limit (~9 months):

1. Run `./update.sh --prune-history` locally (or trigger a GitLab pipeline with `PRUNE_HISTORY=true`), which resets `main` to a single orphan commit and force-pushes.
2. In GitLab, run `Settings -> Repository -> Repository cleanup` to purge unreferenced LFS objects from project storage.

## Verification on device

After flashing a build containing `Titanium`:

```bash
adb shell pm path io.github.jqssun.helium
adb shell cmd role get-role-holders android.app.role.BROWSER
adb install -r <upstream-arm64.apk>   # must succeed without INSTALL_FAILED_UPDATE_INCOMPATIBLE
```

## License

- Packaging, `Android.bp`, `update.sh`, and `.gitlab-ci.yml`: Apache-2.0.
- Prebuilt APKs (`prebuilt/*/Titanium.apk`): unmodified upstream releases from [jqssun/android-titanium-browser](https://github.com/jqssun/android-titanium-browser) under GPL-2.0 and upstream Chromium / Vanadium licenses. See [LICENSE](LICENSE).
