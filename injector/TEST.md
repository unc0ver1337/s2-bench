# Bench injector — on-device test

The injector is a standalone app. It runs the kernel exploit, arms a watcher,
and `dlopen`s `libbench.dylib` into the **App Store** Standoff 2 process. Nothing
in the game bundle is rewritten, re-signed or patched on disk. The cheat is in
memory only, for the life of the game process.

## Install

1. Download `BenchInjector.ipa` from the release.
2. Sideload it with whatever signer you already use. It is unsigned in the box;
   the signer signs it, including `libbench.dylib` inside the bundle.
3. Do **not** uninstall the App Store Standoff 2. Leave it exactly as Apple
   shipped it.

## Run

1. Launch **Bench**.
2. Wait for `kernel ready`. The status line prints `kernel ready uid=0 cs=0x…`.
   - `uid=0` means the ucred patch landed.
   - `cs=` should have `0x10000000` (CS_DEBUGGED) and `0x04000000`
     (CS_PLATFORM_BINARY) set. If it did not, the log says
     `self csflags … patch=‑1` and the injector's own process is not privileged
     enough to reach the game's container.
3. The watcher arms itself: `watcher armed — open Standoff 2 now`.
4. Press the Home button **once** and open Standoff 2. The silent audio loop
   plus `UIBackgroundModes: audio` keeps Bench alive in the background, and the
   watcher fires the moment the game process appears.

## Reading the log

The log is the whole test. Each line names the stage, so a failure is
self-locating.

| line | meaning |
|---|---|
| `target process name is "…"` | the executable name the game actually runs under |
| `target proc=… pid=…` | the process was found and its `proc` read |
| `container bundle id is "…"` | the game's data container was located |
| `dylib -> /…/Documents/libbench.dylib` | payload staged where the game can read it |
| `config written` | `bench.cfg` pushed next to it |
| `attaching remote call` | thread hijack in the game process starting |
| `target csops status 0x…` | the game's real `p_csflags`, read through `csops` inside the game |
| `csflags field at proc_ro+0x… — confirmed` | the field was found, written, and re-read through `csops` |
| `dlopen -> 0x…` | the dylib is now loaded in the game |
| `dlerror: …` | dyld refused it, and this is the reason verbatim |
| `hooks: landed after N attempt(s)` | the cheat's method-pointer patch took |

`bench.log` also lands in the game's own container
(`…/Documents/bench.log`), written by the dylib: `bench loaded`, `hooks: landed`,
`ui: started`. That file is the proof the cheat is live inside the game.

## Known unknowns, stated plainly

- Whether AMFI accepts `dlopen` of an ad-hoc dylib into a platform app on 18.5
  after `p_csflags` is rewritten is **not verified**. If it refuses, the log
  prints `dlerror:` with the exact reason and the rest of the app is unaffected.
- Whether `p_csflags` is writable in place. The scan writes, re-reads through the
  game's own `csops`, and restores any candidate that does not confirm, so a
  miss costs nothing but a log line.

## If the log stops at a stage

- stops before `kernel ready` → the exploit did not take on this build
- stops at `target csops status came back zero` → `csops` did not run in the game
- stops at `no confirming csflags field found` → the field moved; send the log
  with the `proc_ro=0x…` line
- stops at `dlerror: …` → that string is the answer
