# Screen lock

**Experimental and off.** Without a `lock_screen` with `experimental = true`, none of this exists. It has not gone
through an audit and has not been tested on Hyprland. Before relying on it, try it with another terminal open on a
TTY (`Ctrl+Alt+F3`), and read [how to get out](#if-bloodshell-crashes).

```lua
lock_screen {
  experimental = true,
  view = function(monitor)                       -- one per monitor, full screen
    return col { align = "center", justify = "center", gap = 12, bg = "#1d2021",
      text { time.format("%H:%M"), size = 64 },
      input { w = 280, h = 36, grow = 0, bg = "#282828", placeholder = lock.prompt },
      text { lock.checking and "Checking..." or lock.error ~= "" and lock.error or lock.info },
    }
  end,
}
ipc.on("lock", "now", session_lock)              -- bloodshell ipc call lock now
```

`session_lock()` locks the session. There is no function to unlock it: it unlocks only when PAM accepts the
password.

## PAM configuration

By default the verifier uses PAM's `login` service from the system's PAM directories. To use a policy of your own
without installing anything in `/etc`, name a directory and a service file:

```lua
lock_screen {
  experimental = true,
  pam_dir = env.HOME .. "/.config/tanjun/pam",
  pam_service = "password.conf",
  view = function(monitor) return text { "Locked" } end,
}
```

- `pam_service` defaults to `"login"`. It must be 1 to 255 bytes of letters, digits, `.`, `_` or `-`, and may not be
  `.` or `..`. PAM lowercases service names, so use lowercase names and files.
- With `pam_dir`, Linux-PAM's `pam_start_confdir` opens `<pam_dir>/<pam_service>` exactly: it does not add `.conf`.
  A file called `password.conf` is selected with `pam_service = "password.conf"`.
- Without `pam_dir`, the service file is looked for in `/etc/pam.d`, `/usr/lib/pam.d` and `/usr/share/pam.d`.
- `pam_dir` must be an absolute path to an existing directory, and the service file must be a readable regular
  file. Neither may be writable by group or others (`mode & 022 == 0`). Symlinks are followed and the target is
  checked. `session_lock()` refuses to lock, and sets `lock.error`, if the directory, service file or their
  permissions are wrong.
- A custom `pam_dir` also requires `pam_start_confdir` in `libpam.so.0`. If it is missing, `session_lock()` refuses
  before locking.

## `lock`

| Field | What it is |
| --- | --- |
| `active` | Locking was requested: from then until it unlocks |
| `locked` | The compositor confirmed it covered all monitors |
| `checking` | Enter was pressed and it is being checked |
| `prompt` | What PAM asks for, almost always `Password:` |
| `error`, `info` | The last thing reported. Also why locking failed |

Locking takes a moment and can fail. To suspend, wait for the confirmation:

```lua
watch(function() return lock.locked end, function(now) if now and want_suspend then exec("systemctl suspend") end end)
```

## The field

Inside `lock_screen`, any `input` shows the password as dots, one per letter. It does not call `on_change` or
`on_submit`, it cannot be copied or pasted, and the config never receives the text. It does not need focus: while
locked, all keys go there, on any monitor, even if the view has no field. Enter checks it, and Escape and `Ctrl+U`
clear it all.

- A monitor that connects while the session is locked gets its view. Until it is drawn, the compositor covers it.
- If the view fails, or `lock_screen` disappears when reloading, a black screen with the field is shown.
- The view is drawn over black: a transparent background does not show what is behind it.
- The view's buttons work without a password. Anyone can press whatever you put there.

## How it checks

A separate process (`bloodshell verify-password`) uses the chosen PAM service (default `login`) with the session's
user, and unlocks only if it exits with code 0. With `pam_dir`, it passes the directory to `pam_start_confdir`.
Nothing in `/etc` is created or touched. The service's rules apply: if it counts failed attempts (`pam_faillock`),
mistakes here count too. An account without a password unlocks by itself.

The password goes through a pipe and is cleared as soon as it is sent. It is not in `stats`, `inspect`, logs,
arguments or variables, and it does not reach Lua.

`session_lock()` does not lock, and it says so in `lock.error` and in the log, if the compositor lacks
`ext-session-lock-v1` or fractional scaling, if `libpam.so.0` or the PAM service or its files are missing, if the
PAM service name or custom directory is invalid, if `pam_start_confdir` is missing for a custom directory, or if
another program is already locking.

## If bloodshell crashes

**The session stays locked.** The protocol requires it, on purpose: a program that crashes must not become a way
in. bloodshell [opens again by itself](../getting-started.md#if-it-crashes) and locks again, with an empty password
field: where the compositor accepts that, type it as usual. If it crashed twice in 10 seconds, or if the compositor
rejects the new one, log in with your user on another TTY and:

- **Sway** accepts another locker in place of the one that died. Using the number from
  `ls $XDG_RUNTIME_DIR/wayland-*`: `WAYLAND_DISPLAY=wayland-1 swaylock`, and unlock there. bloodshell also works: if
  it did not start again, `WAYLAND_DISPLAY=wayland-1 bloodshell run &`, and then
  `WAYLAND_DISPLAY=wayland-1 bloodshell ipc call lock now`.
- **Hyprland** rejects it unless `misc:allow_session_lock_restore` is on. It can be turned on from the TTY:
  `hyprctl --instance 0 'keyword misc:allow_session_lock_restore 1'`, and then
  `hyprctl --instance 0 'dispatch exec hyprlock'`. Not tested here.
- If none of that works, `loginctl terminate-session ID` ends the session, and anything unsaved is lost.

## Limits

- **Dead keys:** a letter typed with two keys (`´` and then `a`) does not get in, here or in any other `input`. If
  your password has one, do not use this lock. A key with its own character, such as `ñ`, works.
- It protects against someone sitting at the machine, not against a program already running as your user: that one
  can read the process's keyboard input or replace bloodshell.
- With a fingerprint reader, PAM may not ask for the password until the reader's timeout expires. Anything you type
  in the meantime is sent when it asks.

## Tests

`tests/lock/run.sh` runs in a headless Sway with the real PAM and a fake policy mounted over `/etc/pam.d` in its own
namespace (`unshare`): the system does not notice, and the binary has no option or variable that enables a fake
checker.
