# chrome-oclp-gpu-fix

**Brings back GPU acceleration in Google Chrome, Brave, Microsoft Edge, Opera, Vivaldi and Electron apps on Intel Macs running macOS through [OpenCore Legacy Patcher](https://github.com/dortania/OpenCore-Legacy-Patcher).**

Since Chromium 152, on Haswell/Broadwell Macs (Intel Iris / HD Graphics) `chrome://gpu` shows
*"Software only, hardware acceleration disabled"*: WebGL and WebGPU off, video and scrolling on the CPU, fans spinning.
This patch makes everything **Hardware accelerated** again, WebGPU compute included. On a MacBook Pro 2013, CPU use on an animated page dropped from 160% to 32%.

## Install

You need an Intel Mac and the browser in `/Applications`. Open **Terminal** and run:

```bash
# 1. Apple's command line tools (one time; confirm the popup)
xcode-select --install

# 2. Download and install
git clone https://github.com/Giovagni/chrome-oclp-gpu-fix.git ~/chrome-oclp-gpu-fix
cd ~/chrome-oclp-gpu-fix && ./scripts/install.sh
```

3. Quit the browser with **Cmd+Q** and reopen it.
4. Open `chrome://gpu`, `brave://gpu`, `edge://gpu`, `opera://gpu` or `browser://gpu` (Yandex Browser) and look for **Hardware accelerated**.

The patch re-applies itself automatically when a supported browser updates.

To patch only Yandex Browser and check WebGL after restarting it, run these commands from the repository directory:

```bash
./scripts/install.sh /Applications/Yandex.app
# Quit Yandex Browser with Cmd+Q and reopen it before checking.
./scripts/check.sh /Applications/Yandex.app
```

**Update:** `cd ~/chrome-oclp-gpu-fix && git pull && ./scripts/install.sh`
**Uninstall:** `cd ~/chrome-oclp-gpu-fix && ./scripts/uninstall.sh` (restores the original browser files)

## Electron apps (optional)

Desktop apps built on **Electron 44 or later** (Chromium 152+) lose GPU acceleration on these Macs too:
WebGL fails and everything is drawn on the CPU. Electron apps are never patched automatically; add the ones you need:

```bash
cd ~/chrome-oclp-gpu-fix
./scripts/electron.sh add "/Applications/Some App.app"     # patch it and keep it patched after updates
./scripts/electron.sh list
./scripts/electron.sh remove "/Applications/Some App.app"  # restore the original
```

Then quit the app with **Cmd+Q** and reopen it. Apps on Electron 43 or older still have the OpenGL backend and already
use the GPU; `add` refuses them, because forcing them onto Metal would make things worse.
Tested with the official Electron 45.8.2 runtime (Chromium 156): GPU compositing, WebGL and WebGPU enabled, WebGL draws verified.

## Compatibility

| Tested on | macOS / OCLP | Browsers |
|---|---|---|
| MacBook Pro 11,1 (late 2013, Iris 5100) | Sequoia 15.8.3, OCLP 2.5.1 | Chrome 159, Chrome Beta 161, Brave 1.101, Brave Beta 1.103 (Chromium 160), Edge 159, Opera 142, Vivaldi 8.3, Electron 45 |
| Mac mini 7,1 (late 2014) — user report | Sequoia 15.8.0, OCLP 2.5.1 | Brave 1.101 |
| MacBook Pro 11,5 (mid 2015, Iris Pro 5200 + AMD) — user report | Sequoia 15.8.5, OCLP 3.0.0 | Chrome |
| iMac 11,1 (2009) with an upgraded AMD Radeon Pro WX 3200 (Polaris) — user report | Tahoe 26, OpenCore + OCLP-style root patches | Chrome 159 |

Should also work on other Haswell/Broadwell Macs on Sonoma, Sequoia or Tahoe: MacBook Pro 11,1–11,4 / 12,1, MacBook Air 6,x / 7,x,
iMac 14,1 / 16,x. Not tested yet: [reports are welcome](https://github.com/Giovagni/chrome-oclp-gpu-fix/issues/new?template=compatibility-report.yml).
Supported browsers: Chrome (also Beta / Dev / Canary), Brave (also Beta / Nightly), Microsoft Edge (also Beta / Dev / Canary), Opera (also Beta / Developer), Vivaldi (also Snapshot). Chromium and Yandex Browser are detected but untested on Intel Macs with OCLP. Browser versions older than Chromium 152 still have the OpenGL backend and are skipped. Other Chromium browsers (Arc, …) are not patched automatically; you can try `./scripts/patch.sh "/Applications/Name.app"` (untested, `--uninstall` reverts it). Electron apps: Electron 44+ via `electron.sh`.

## Known limits

- Heavy WebGL pages are slow for the first few seconds while shaders compile.
- A future Chrome version may need a patch update. If `chrome://gpu` goes back to "Software only", update with the command above or open an issue.

## Tip: lower CPU on YouTube

Of the formats YouTube uses, Haswell/Broadwell GPUs decode only **H.264** in hardware. YouTube serves VP9 or AV1 by default, decoded on the CPU
even with this patch. Install [enhanced-h264ify](https://chromewebstore.google.com/detail/omkfmpieigblcllmkgbflkikinpkodlk)
(Chrome Web Store, works in Brave too) and block VP9 and AV1 to make YouTube use H.264: video decoding moves to the GPU,
with much lower CPU use and quieter fans. Trade-off: YouTube offers H.264 only up to 1080p.

<details>
<summary><b>Technical details</b> — what was broken and how the patch works</summary>

### The failure

Chromium 152 removed the macOS OpenGL backend, so it needs ANGLE's Metal backend. On these Macs ANGLE refuses to create a
Metal display and the GPU process exits:

```
GLDisplayEGL::Initialize failed.
Exiting GPU process due to errors during initialization
```

### Five separate problems

| # | Problem | Fix in the shim |
|---|---------|-----------------|
| 1 | Chrome only allows the Metal backend on newer Mac models; it reads the machine model from IOKit. | Report `MacBookPro13,1` for `IOPlatformExpertDevice` → `model`, inside the GPU process only. The GPU itself is still reported as what it is. |
| 2 | ANGLE requires `-[MTLDevice supportsFamily:MTLGPUFamilyMac2]`. Haswell/Broadwell only report `Mac1`. | Answer `YES` for `MTLGPUFamilyMac2`; all other families are unchanged. |
| 3 | OCLP installs a Monterey-era `Metal.framework` (3802). ANGLE checks the OS version (15.x), then calls `-[MTLCompileOptions setMathMode:]`, which that framework lacks. The GPU process aborts on the first shader link. | Add the missing `MTLCompileOptions` selectors at runtime. `mathMode` maps onto `fastMathEnabled`; tuning-only knobs become no-ops. |
| 4 | The Monterey Metal compiler miscompiles byte unpacking (`unpack_snorm4x8_to_float`) of a `constant`-buffer value in a vertex function. ANGLE uses it in every WebGL vertex shader, so every triangle is degenerate: WebGL reports no error but draws nothing (e.g. black Google Maps satellite view). | Rewrite shader source before compilation to equivalent shift-based helpers, which compile correctly. |
| 5 | The same compiler fails to build any compute pipeline whose kernel carries `[[max_total_threads_per_threadgroup(N)]]` ("Compiler encountered an internal error"). Dawn adds it to every WebGPU compute shader, so every WebGPU compute pipeline failed. | Strip the attribute from the shader source; it is only an occupancy hint. |

### How it is applied

- `<Browser> Helper (GPU)`, `(Aperitif)` and `(Aperitif GPU)` host the GPU process (Chromium 159 uses Aperitif). Browsers without the Aperitif helpers, such as Opera, run it in the generic `<Browser> Helper`, which is then patched too. Vivaldi and Yandex Browser also use the generic helper even when the Aperitif helpers are present. Each executable is renamed to `….real` and replaced by a tiny launcher that sets `DYLD_INSERT_LIBRARIES` to the shim only for `--type=gpu-process` and `execv`s the original.
- In Electron apps the GPU process runs in `<App> Helper` (or `<App> Helper (GPU)`). Electron locates its helpers from the executable's own name, so a renamed `….real` makes it abort with "Unable to find helper app"; there the original executable is moved to the helper's `Contents/Resources/` under its original name instead, and the launcher execs it from there. The app's main executable keeps its signature.
- Only those helper bundles are re-signed (ad hoc) so `dyld` accepts the shim. The browser executable and framework keep the vendor's signature; Keychain items and the profile are untouched.
- The shim does nothing outside a `--type=gpu-process` process, and removes `DYLD_INSERT_LIBRARIES` from its environment so nothing it spawns inherits it.
- Original helpers are backed up per browser and version; `uninstall.sh` restores them byte for byte.
- A LaunchAgent re-patches when a browser updates or is installed (it watches `/Applications` and each browser's versions folder, plus every 30 minutes).

### Testing

`./scripts/check.sh` (or `check.sh "/Applications/Brave Browser.app"`) starts the browser with a throwaway profile,
draws a WebGL triangle and reads the pixel back, and runs a WebGPU compute pass and checks its result.
A WebGPU parallel reduction (256-thread workgroups, workgroup memory, barriers, atomics) and the official
"computeBoids" WebGPU sample also run correctly. Stress tests (2000 WebGL draws/frame, Canvas 2D, CSS filters) ran with no
GPU process crashes or context loss. If a new Chromium calls more Metal API that OCLP lacks, the GPU log shows
`unrecognized selector`: add it to `backfillCompileOptions()` in `src/legacy_metal_shim.m`.

</details>

## Search keywords

Chrome / Brave / Microsoft Edge / Opera / Vivaldi / Chromium / Electron 44+ apps (Chromium 152, 153 … 159+) on OCLP-patched Intel Macs: `chrome://gpu` / `brave://gpu` / `edge://gpu` / `opera://gpu` / `vivaldi://gpu` showing
*Canvas: Software only, hardware acceleration disabled*, *WebGL: Software only*, *WebGPU: Disabled*,
`GLDisplayEGL::Initialize failed`, `Initialization of all (1) EGL display types failed`,
`Exiting GPU process due to errors during initialization`, `-[MTLCompileOptionsInternal setMathMode:]: unrecognized selector`.
MacBook Pro 2013 / 2014 / 2015, MacBook Air 2013–2015, iMac 2013 / 2015, Mac mini 2014; macOS Sonoma 14 / Sequoia 15;
OpenCore Legacy Patcher; Intel Haswell / Broadwell, Iris 5100 / Iris Pro 5200 / Iris 6100 / HD 5000 / HD 6000; ANGLE Metal backend.

---

Not affiliated with Google, Brave, Apple or Dortania. Use at your own risk.
