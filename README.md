# autologin

Remembers your SA-MP login dialogs and answers them for you. Passwords are
stored encrypted with AES-256, and the key is kept apart from the account file
so one leaked file is not enough to read the other.

## Install

Drop the archive's contents into your `moonloader` folder, keeping the tree.
Requires GTA San Andreas 1.0 US, SA-MP 0.3.7 and MoonLoader 0.26 or newer.

The SA-MP API layer is resolved in two ways, checked in order:

1. If **SAMPFUNCS.asi** (plus CLEO.asi) is already installed, its SA-MP Lua API
   is used and the bundled RakLua/SF.lua trio is skipped entirely.
2. Otherwise **RakLua + SF.lua** are loaded, which provide the same API without
   requiring SAMPFUNCS. Both are bundled.

## Setup - do this first

Open `autologin.lua` and change `SCRIPT_SECRET` near the top:

```lua
local SCRIPT_SECRET = 'autologin::akacross::v1'
```

It is mixed into your encryption key, so anyone who copies both your
`account.base` and your key file still cannot decrypt them without it. Set it
to something unique and keep it private. Leaving the shipped default means the
value protecting your accounts is the same one published in this repository.

## Usage

| Command | Does |
|---|---|
| `/accman` | Opens the account manager |

The manager has three pages:

- **Accounts** - nickname, server, last activity and time online for each saved
  account. `+` adds one.
- **Saved dialogs** - the login dialogs that have been captured, by dialog ID,
  with the nickname, server and the entry that gets sent. Passwords are masked
  here when Hide Passwords is on.
- **Settings** - Hide Passwords, and a Login Delay slider from 500 to 5000 ms
  in 50 ms steps. The delay is how long the script waits before answering a
  dialog; raise it if a server is slow to accept input.

## Where your data lives

| File | Location | Holds |
|---|---|---|
| `autologin.json` | `%APPDATA%\autologin\` | Settings |
| `account.base` | `%APPDATA%\autologin\` | Saved accounts, passwords encrypted |
| `autologin.key` | `%LOCALAPPDATA%\autologin\` | The AES key |

The key lives in Local AppData rather than Roaming precisely so it does not
travel with a roaming profile alongside the account file.

Installs upgrading from an older version are migrated once, automatically, from
the plaintext `moonloader/config/autologin.json` and `account.base`. If
`crypto_lua` is unavailable the migration still runs and says so, storing
passwords as plaintext rather than failing.

## Menu appearance

The menu picks up `akacross.cursor`, `akacross.style`, `akacross.window` and
`akacross.scale` when they are installed, and falls back to an unmanaged cursor
and the stock ImGui theme when they are not. autologin has to stay loadable on
its own - it is the script you need working when `lib/` is what broke - so
these are optional rather than required, and this archive does not bundle them.
Install any other akacross mod and the menu picks them up.

## Licence

GPL-3.0. See [LICENSE](LICENSE).
