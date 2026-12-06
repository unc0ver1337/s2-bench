# Bench injector — on-device test

The injector is a standalone app. One button runs the kernel exploit; the next
press opens the **App Store** Standoff 2, and the app attaches to the running
game through `task_for_pid` and Mach VM. Nothing is loaded into the game, no
signed page is written, no dylib is staged. The cheat lives in this process and
talks to the game's memory over a task port.

## Install

1. Download `BenchInjector.ipa` from the release.
2. Sideload it with whatever signer you already use.
3. Do **not** uninstall the App Store Standoff 2. Leave it exactly as Apple
   shipped it.

## Run

1. Launch **Bench**. Nothing happens on its own — the screen shows `BENCH`,
   the status line and one button: `RUN EXPLOIT`.
2. Press `RUN EXPLOIT`. It becomes `RUNNING…` and comes back as `RUN CHEAT`
   once the kernel, ucred and sandbox patches have landed.
3. Press `RUN CHEAT`. The app writes `bench.cfg` into the game's container,
   launches Standoff 2, waits for its pid, takes a task port and starts the
   engine.
4. `SETTINGS` opens the cheat settings on their own screen: ESP, Boxes,
   Skeleton, Aimbot and the FOV / Smooth / Range sliders. The main screen is
   just the button, the status line and the log.

## Reading the log

The log is the whole test. Each line names the stage, so a failure is
self-locating.

| line | meaning |
|---|---|
| `kexploit_opa334 = 0` | kernel read/write is live |
| `ucred patch = 0 uid=0 gid=0` | this process is root |
| `sandbox patch = 0` | sandbox extension issuing is usable |
| `self csflags 0x… -> 0x… patch=0` | `CS_PLATFORM_BINARY` is set; `task_for_pid` needs it |
| `container: /var/mobile/Containers/Data/Application/…` | game container found |
| `openApplicationWithBundleID(...) -> 1` | the game was launched |
| `game pid=…` | the game process is up |
| `task port for pid=… acquired (port …)` | `task_for_pid` succeeded |
| `dyld all-image info at 0x… size 0x…` | the target's image list is readable |
| `UnityFramework at 0x…` | the game image base was found |
| `header magic 0xfeedfacf` | the base was read back; the port is real |
| `class scan: "CharacterBindings" string at 0x…` | the metadata string was found in the heap |
| `class candidate 0x… name="CharacterBindings" ns="…"` | a runtime class struct points at it |
| `CharacterBindings class = 0x…` | the class resolved; every later read is trustworthy |
| `class scan: no struct points at "…"` | the port works but the scan target is wrong |

## Failure map

| where it stops | what it means |
|---|---|
| `kexploit_opa334 != 0` | the exploit did not land; reboot and retry |
| `patch_csflags` returns non-zero | `task_for_pid` will be refused; the log shows the flags before and after |
| `task_for_pid(…) failed: …` | read the `mach_error_string` in the line — `(os/kern) failure` means the process is not debuggable, `(os/kern) invalid argument` means the pid is wrong |
| `UnityFramework is not loaded yet` | the game was attached before Unity initialised; kill the game and press `RUN CHEAT` again |
| `class scan: … not found` | heap walk ran but the metadata string is not resident yet; wait for the menu and press `RUN CHEAT` again |
