# MoreBees installer

One-line install for the **MoreBees** experiment orchestrator (RenAndStimPi) on an
Ubuntu Terminal PC or a Raspberry Pi.

## Install

Before you start, you need:

- a GitHub account that can read the app repository, `JConeLab/MoReBeES`
  (GitHub also answers to its old name, `JConeLab/RenAndStimPi`, which the
  bootstrap still uses). If a lab admin invited you, accept the invitation in
  the email GitHub sent you first;
- a phone or another device to enter a one-time code on;
- about 1 GB to download and about half an hour;
- an account with `sudo` rights on the computer (see [Requirements](#requirements)).

Paste this line into a terminal on the computer you are setting up:

```sh
curl -fsSL https://raw.githubusercontent.com/JConeLab/morebees-installer/main/install.sh | bash
```

The line runs `install.sh` from this repository's `main` branch. It downloads
`bootstrap.sh` at one fixed commit, checks it against its SHA-256 and runs it
only when the check passes. `main` changes only through a pull request with green
CI, and a new bootstrap reaches people only when the pin in `install.sh` moves
(see [Releasing the bootstrap](#releasing-the-bootstrap)).

To pass options, put them after `bash -s --`; to set a variable, put it before
`bash`:

```sh
curl -fsSL https://raw.githubusercontent.com/JConeLab/morebees-installer/main/install.sh | bash -s -- --standalone --only 90
curl -fsSL https://raw.githubusercontent.com/JConeLab/morebees-installer/main/install.sh | RSO_GIT_REF=v0.5.0 bash
```

Below, *the install line with `--only 90`* means the line with that option
added this way.

### Check it yourself

This longer line reads nothing from `main`. It downloads `bootstrap.sh` at the
pinned commit itself, checks it against the SHA-256 written into the line, and
runs it only when the check passes:

```sh
mb="$(mktemp)" && curl -fsSL -o "$mb" https://raw.githubusercontent.com/JConeLab/morebees-installer/af23a042bbefb3626f47d5c42cfa70cfbe231505/bootstrap.sh && echo "832dfb8cf553fba0f60c14d279a6fdf03aae5650fddc1ac6fc6d4171496b573f  $mb" | sha256sum -c --quiet - && bash "$mb"
```

Whatever is pushed to this repository later, the line runs exactly the file it
names: commit `af23a042bbefb3626f47d5c42cfa70cfbe231505`, SHA-256
`832dfb8cf553fba0f60c14d279a6fdf03aae5650fddc1ac6fc6d4171496b573f`. To pass options, put them after
`bash "$mb"` at the end of the line, for example `bash "$mb" --standalone --only 90`;
to set a variable, put it before: `RSO_GIT_REF=v0.5.0 bash "$mb"`.

The application repository is **private**. On a new computer the bootstrap:

1. **Checks the NVMe power settings first** on a Raspberry Pi 5 that starts from
   an NVMe drive. When it adds them to the boot line, it stops so that you can
   restart the Pi, and you run the same line again (see
   [A Raspberry Pi 5 that starts from an NVMe drive](#a-raspberry-pi-5-that-starts-from-an-nvme-drive)).
2. **Signs you in to GitHub once.** It prints a one-time code and a URL; open the
   URL in any browser (your phone works), enter the code and authorize with the
   GitHub account that has access to the app repository. Nothing else is asked:
   no git question, no Enter, and no browser opens on the computer itself.
3. **Downloads the latest release** and **sets up its updates**: it
   generates a read-only
   [deploy key](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/managing-deploy-keys)
   scoped to the app repository and gets it added there by the **MoreBees key
   registrar**, which adds it within about a minute when your account can read
   the app repository. This opens a public issue in this repository (see
   [Your GitHub sign-in](#your-github-sign-in)). Only when the registrar gives
   no key that works does an admin's own sign-in add it. With the standalone
   role and MoreBees v0.5.1 or later, a key that does not work leaves the
   computer fetching over HTTPS, and the bootstrap says what its updates need
   then (how the key is checked: [Security notes](#security-notes)).
4. **Signs you out again** as soon as the computer can use its own deploy key:
   for the standalone role (a Raspberry Pi) before the installer starts, for the
   terminal role after the lab wizard has finished (the wizard may still need
   your sign-in). A Terminal PC's release that was already in `~/rso/current`
   and fetches over HTTPS is left as it is, and so is the sign-in its updates
   use: the bootstrap says so, and prints the command that points that release
   at the key.
5. **Hands off to the installer for this computer**, which asks for sudo and only
   for what it needs. At the end the bootstrap says plainly how the install
   ended.

## Two roles

The bootstrap picks the right installer for the hardware, and you can always say
so explicitly:

| Role | Default on | Installs |
|---|---|---|
| `--terminal` | a PC | **Lab setup wizard**: Terminal PC (PostgreSQL, database, venv), Task Pi deployment, ML Module, API service, health check, desktop icon |
| `--standalone` | a Raspberry Pi | **Single-rig Pi**: GUI, local NWB data, blue-green update layout. No Terminal PC, no database, no lab subnet |

A Raspberry Pi is detected automatically, because the lab wizard provisions a
Terminal PC (PostgreSQL, the API service, the rig subnet) and would be the wrong
install there. Pass `--terminal` to override.

## A Raspberry Pi that already has MoreBees

The bootstrap looks for an earlier install: `~/rso`, `/etc/rso/role`,
`/usr/local/bin/rso-standalone-gui`, `/usr/local/bin/renandstimpi-gui` or a
reinstall's journal (`/var/lib/morebees/reinstall-run.json`, below). A computer
whose `/etc/rso/role` names another role (a Terminal PC, for example) is not
reinstalled as a standalone Pi, unless a reinstall's journal is there (below).

A Pi is **provisioned** when `~/rso/current` exists and `/etc/rso/role` says
`standalone`, the installer's own rule; phase 70 sets up both at its cutover. A
Pi with an earlier install that is not provisioned is an install that stopped
part way (unless a reinstall's journal is there: see "A reinstall that has not
finished" below). The bootstrap says "An unfinished MoreBees install was found;
finishing it." and takes the same steps as on a new Pi: it signs in, syncs
`~/projects/RenAndStimPi` to the release and runs that release's installer,
which finishes the install.

On a provisioned Pi the bootstrap itself never changes `~/projects` or `~/rso`
(the installer it starts does what you ask of it), and it signs in to GitHub only
when the Pi's own deploy key cannot fetch the release it needs.

- **`--only <phases>`** re-runs those phases with the installed release's own
  installer, from `~/rso/current` (or from the install folder named in
  `/usr/local/bin/renandstimpi-gui` when `~/rso/current` has no installer), with
  no sign-in and no clone. When neither has an installer, it stops with nothing
  changed. Give phases by number, for example `--only 90`: names such as
  `camera` need an installer from v0.5.0-rc.1 or later, and an older installer
  runs nothing for a phase it does not know (v0.4.9 has no names and no phase
  75), while still ending with status 0. `--help` shows the installed release's
  phases. `--only=90` works too: the bootstrap passes it on as `--only 90`, the
  form every installer reads, and the same for `--skip-phase`.
- On any Pi with an earlier install, phases 20 (`daqhats`), 70 (`blue_green`), 75
  (`camera`) and 90 (`hardware`) stop or replace what a running MoreBees uses, so
  before an `--only` run of one of them the bootstrap checks that no MoreBees
  window, task or hardware setup is running and that the camera recorder has no
  session open; otherwise it stops and says what is running.
- Before any `--only` run, of any phase and on any Pi, before a full run on a
  new Pi or one whose install stopped part way, and before a full run or an
  `--inventory` through the target release on a Pi with an unfinished reinstall
  (below), the bootstrap checks that no installer runs: the installer's lock
  (`/run/lock/morebees-install.lock`, read without creating it) and any process
  that runs `install_standalone.sh` (a window, an editor or a pager that only
  names it does not count). Releases from before v0.5.1 have no lock of their
  own, so a second installer would run beside the first. When one runs, it stops
  with nothing changed and names it.
- **A reinstall that has not finished.** A reinstall (from v0.5.2, planned)
  records its steps in `/var/lib/morebees/reinstall-run.json` and, for most of
  its run, turns the launchers into maintenance stubs; a power cut or a killed
  run leaves the journal, with the stubs if they were in place, and the next run
  of an installer that can reinstall finishes or undoes it. While that journal
  is there, the bootstrap refuses `--only` (the phases of a release cannot run
  over an unfinished reinstall), and a full run is routed as on a provisioned Pi
  whatever `~/rso/current` and `/etc/rso/role` look like (a power cut can leave
  the role file empty), to the release the journal names, unless `RSO_GIT_REF`
  names another; that release, named by the journal or by `RSO_GIT_REF` (as the
  maintenance stub advises), is not refused as older than the installed one.
  While an installer runs (that reinstall, most likely), the full run stops too,
  with nothing changed, before any sign-in or key step. When a standalone run is
  refused on a Pi with the journal or a stub, the refusal also says how that
  reinstall ends: with maintenance stubs, that MoreBees stays blocked until
  then; with a journal and no stub (the reinstall had not yet put the stubs in
  place, or had already taken them away), that the one-line command runs no
  `--only` until then. Only the refusal of the two opposite NVMe flags, which
  comes before the Pi is read, has no such note.
- **`--help` or `--dry-run`** without `--only` runs the installed release's
  installer with your arguments, as you and not as root: it prints its help or
  its plan and changes nothing. On a Pi with an unfinished reinstall it first
  says which release a full run with the same `RSO_GIT_REF` hands the Pi to
  instead: `RSO_GIT_REF`'s, else the one the journal names, else the release a
  full run picks. For `RSO_GIT_REF`'s, when it names another release than the
  journal's, and for the one a full run picks, it also says when a full run
  would stop instead, with nothing changed. While an installer runs, it lists
  that installer and says that a full run stops until it ends.
- **`--inventory`** shows what a reinstall would do and changes nothing: it
  installs no package, and leaves GitHub as it found it. A sign-in it needed is
  signed out at the end, one that was already there stays, and gh's git settings
  go back as they were: the file byte for byte when only gh's lines changed in
  it, and otherwise (a symlinked file, which is not copied; one another program
  changed meanwhile; an empty `[credential "https://github.com"]` section; a
  last line without a newline) gh's two keys get their values back, where a line
  can move within the file, an empty section goes and the last line ends with a
  newline. It does not sign in over a sign-in stored on the computer that GitHub
  refused or could not be reached with: it stops with exit 3 and says to run it
  again later, or to remove that sign-in first, with the command (`--no-revoke`
  where gh revokes, so that no deploy key it added goes); when `~/rso/current`
  updates over HTTPS with that sign-in, it says that the sign-in stays. When a
  sign-in that was already there cannot read the app repository, the refusal is
  followed by the command that removes it. It goes on its own (or with
  `--verbose`), as the installer requires, and `--help` wins over it, whatever
  else is given: the bootstrap leaves `--inventory` out, and the installed
  release's installer prints its help. With any other option, or with
  `--add-nvme-power-settings` (it skips the NVMe check), the run stops with exit
  3; `--no-nvme-power-settings` is accepted and changes nothing. The installer
  that answers is the one a full run would use, run as you, never as root: the
  installed release's, when a full run would reinstall that release
  (`~/rso/current` at a tag, no other `RSO_GIT_REF`, no unfinished reinstall of
  another release) and its installer has `--inventory` (the first is planned for
  v0.5.2); otherwise the target release's, chosen as for a full run (below),
  from the temporary copy a full run would make. That copy may need the deploy
  key or a sign-in to fetch; where a sign-in needs git or the GitHub CLI (`gh`)
  and one is not installed, the run stops instead and says how to install it. An
  `RSO_GIT_REF` older than the installed release is not refused there: its
  inventory says what a full run would need. On a Pi with an unfinished
  reinstall, that route stops while an installer runs. When the answer ends with
  0, the run ends with "Done; nothing was installed."; when that installer has
  no `--inventory` either, the run stops with nothing changed.
- **A full run** (no `--only`) reinstalls. The bootstrap picks the release:
  `RSO_GIT_REF` when set (a release tag, not a branch or a commit, and never older
  than the installed release unless you add `--allow-older-release`); otherwise
  the installed release when its installer can reinstall; otherwise the newest
  stable release newer than the installed one. It prepares that release's
  installer in a temporary copy under `~/.cache/morebees` (a local copy, no
  download unless the release is missing locally), and that installer asks what
  to do with the data on the Pi: keep it or delete it. Apart from the NVMe
  question below, which comes first, the bootstrap asks nothing itself and
  passes your options on as given (`--reinstall`,
  `--confirm-delete=...`, `--non-interactive`, `--skip-phase`,
  `--verbose`, `--allow-older-release`), except that `--skip-phase=<k>` is
  passed on as `--skip-phase <k>`. Just before it hands over, it says what it
  changed on the Pi itself (a sign-in, the deploy key's steps), since the
  installer's own messages, such as "The installer changed nothing", cover only
  the installer. The temporary copy is removed when the
  run ends; when the installer, which runs as root, left files there that you
  cannot remove, the bootstrap removes the copy with sudo.
- Releases whose installer cannot keep or delete data (the first that can is
  planned for v0.5.2) are not reinstalled: the bootstrap explains, lists the
  newest release tags and stops with nothing changed. Your recorded sessions are
  in `~/rso/shared/data`: never remove `~/rso`.
- A computer whose `/etc/rso/role` names another role (a Terminal PC, for
  example) is not reinstalled as a standalone Pi, unless a reinstall's journal is
  there (above): the role check is then left to the installer that finishes that
  reinstall.
- On a Raspberry Pi 5 that starts from an NVMe drive, the
  [NVMe power check](#a-raspberry-pi-5-that-starts-from-an-nvme-drive) runs
  before an `--only` run or a reinstall hands off.
- On a Pi with no finished install (a new Pi, or one whose install stopped part
  way), `--reinstall delete` (and a `--reinstall` with no value, or a value
  other than keep or delete), `--confirm-delete` and `--inventory` (with
  `--help` too) have nothing to act on: the bootstrap refuses them with exit 3
  before it signs in, downloads MoreBees or sets up a deploy key, names each one
  given (for a `--reinstall` with no value it takes, it also says that it takes
  keep or delete), and says to run the one-line command without them.
  `--reinstall keep` is passed on there: an installer that can reinstall (the
  first is planned for v0.5.2) ignores it, and an older one stops with "Unknown
  option" after the bootstrap's own steps. Before it hands over to a new Pi's
  installer, the bootstrap says what it changed itself (tools it installed, a
  sign-in, the setup copy, the deploy key's steps), and that what the installer
  reports covers only the installer.

## A Raspberry Pi 5 that starts from an NVMe drive

Some NVMe drives disconnect from a Raspberry Pi 5 under heavy writes, such as an
install: the kernel logs `nvme nvme0: controller is down`, and the Pi cannot
write to its disk until it restarts. Three kernel settings on the boot line,
`/boot/firmware/cmdline.txt`, turn off the drive's and the PCIe link's power
saving; with them, the two drives seen to disconnect so far ran an install, a
restart and a session without a storage error:

```text
nvme_core.default_ps_max_latency_us=0 pcie_aspm=off pcie_port_pm=off
```

They are not Raspberry Pi defaults, and with them the drive draws a little more
power and runs warmer, so the bootstrap does not add them everywhere. On a
Raspberry Pi 5 whose root filesystem is on an NVMe drive and whose boot line lacks
any of them, the bootstrap:

- **adds the missing ones by itself** when the drive is a model known to
  disconnect (so far the Kingston KC3000 and the Lexar NM620) or when this boot's
  kernel log already shows `controller is down`. It says what it is adding and
  why before the first `sudo`, which may ask for your password; then what it
  added, and the undo command on a line of its own;
- **otherwise asks**, and the answer is No unless you type `y`. With no terminal
  to ask on, or with `--non-interactive`, it asks nothing and changes nothing;
  the install line with `--add-nvme-power-settings` adds them without asking.

A root filesystem on LVM or LUKS over an NVMe drive counts as on that drive (the
bootstrap reads the device stack with `lsblk`). On an SD card, a USB drive, any
other Pi model, or a boot line that already has all three settings, nothing is
changed and nothing is asked. The bootstrap reads the line as the kernel does:
`-` and `_` are the same in a setting's name, so `pcie-aspm=force` is the
setting `pcie_aspm`. A boot line that gives one of them another value
(`pcie_aspm=force`, for example) is left to you, and so is a line with a bare
`--` before the settings, after which the kernel passes everything to init.
When the settings are needed or asked for, the bootstrap says what is wrong
(the value a setting needs, or what follows the `--`), why they are wanted and
how to edit the line, then asks whether to go on without them, No unless you
type `y`. No, or no terminal to ask on, or `--non-interactive`, stops the run
with status 3 and names `--no-nvme-power-settings`, which goes on without the
question; on a drive not on the list, and without the flag, it says so and
the install carries on. For a line it will not read, it says how to fix it
first (for a Windows line ending, the command that removes it). A boot line the
Pi would not start from (empty, or with no `root=` that the kernel would read,
such as a file of NUL bytes or one whose first line lacks it, since the firmware
reads the first line only) stops the run with status 3 on any drive, even with
`--no-nvme-power-settings`: the bootstrap says not to restart until a working
line is back, and names a copy it made only when that copy holds the root this
Pi started from (the `root=` in `/proc/cmdline`).

**How the line changes.** Only the missing settings are added, at the end of the
line. The rest of the line stays byte for byte, and it stays one line, ending
with a newline only if it did before. A copy of the old line is kept as
`/boot/firmware/cmdline.txt.before-morebees-nvme`. An earlier copy is never
overwritten: when it holds another line, the new copy gets the date and time in
its name. The new line is written to a temporary file in the same folder,
checked to read back as exactly the old line plus the settings, written through
to the drive with the copy (the boot partition is FAT, which has no journal),
and moved into place, after which the whole boot partition is written out
(`sync -f`) and the line and the folder are flushed to the drive (on FAT a plain
`sync` can leave the folder's change in the drive's cache). The bootstrap's log
gets the line before and after, both SHA-256 sums and the exact undo command
before the move, and a Ctrl+C or a hang-up from just before that record until
the stop for the restart is held off. A temporary file that a power cut left in
the boot folder before its move goes before the next change; one made in this
boot, another run's, is left alone. If any of these checks fails, nothing is
changed and the bootstrap says why. When the settings are needed (a drive known
to disconnect, or a disconnect this boot) or were asked for, it then says how to
add them by hand and asks whether to go on without them, before the sign-in, as
above; otherwise the install carries on. On a Pi that already has MoreBees,
nothing is changed, and no restart is advised, while MoreBees is in use: the
bootstrap stops with status 3 when the settings are needed or asked for, names
what runs, and says to restart once it has finished; otherwise it does not ask.

**Restart, then run the same line again.** The kernel reads the boot line only
when the Pi starts, so after a change the bootstrap stops with status 5, before
the GitHub sign-in and the clone: restart the Pi (`sudo reboot`) and run the
same command again. Running it again before the restart stops the same way, with
status 5 (or 3 while MoreBees is in use): the bootstrap records the boot in
which it changed the line, and the line it wrote, in
`~/.local/state/morebees/nvme-restart-pending`. The record is the running
user's, so a run from another account does not see it; when it cannot be made,
the stop says so, and a run before the restart then does not stop for it. When
the settings are on the boot line but the running system did not start with them
after a restart, the Pi does not start from that line (look for `cmdline=` or
`os_prefix=` in `/boot/firmware/config.txt`); the bootstrap says so, and where
the settings are needed asks whether to go on without them, as above, or carries
on elsewhere. A record of another line (the settings removed or written again by
hand since) is dropped, and the bootstrap then says only that the running system
did not start with them.

**When it runs.** On a new Pi, or one whose install stopped part way, it runs
before the sign-in, after the check that no installer runs and, where an install
stopped part way, the check for another role on the computer (with `--only`
phases 20, 70, 75 and 90, also the check that MoreBees is not in use). On a
provisioned Pi it runs before an `--only` run or a reinstall hands off: after
the check for another role on the computer (none when a reinstall has not
finished), after the check that no installer runs (before an `--only` run, and
before a reinstall on a Pi with an unfinished one)
and, for `--only` runs of phases 20, 70, 75 and 90, after the check that
MoreBees is not in use, which it repeats for any run before it changes the line
or advises a restart. On a reinstall it runs before the release is chosen, so a
run that is later refused for its release can still stop first for a restart,
and its question can come before the reinstall's. `--help`, `--dry-run` and
`--inventory` skip it.

**To undo** the settings, copy the undo command from the bootstrap's output or
its log (the line `undo command:`), run it, then restart (`sudo reboot`). It
puts the old line back only while the boot line is still the one the bootstrap
wrote and the copy still the line before, so a line changed since (a drive
cloned with new partition IDs, or an edit by `raspi-config`) is never replaced
by a stale one, nor by a copy that changed; it writes the line through to the
drive before the restart, and removes the bootstrap's restart record. It names
the copy the bootstrap made, which has a date in its name when an older copy was
there. When its check fails (`FAILED`), nothing is copied: remove by hand the
settings the bootstrap added (the log's `line before:` and `line after:` show
which) instead. On a drive known to disconnect, the next run of the bootstrap
adds the settings again, unless it is given `--no-nvme-power-settings`.

When a lab finds another model that disconnects, a part of its model name, as
`/sys/block/nvme0n1/device/model` gives it, goes into `NVME_DROP_MODELS` in
`bootstrap.sh` through a pull request, and reaches every lab with the next
bootstrap release (see [Releasing the bootstrap](#releasing-the-bootstrap)).
Until then, `--add-nvme-power-settings` adds the settings on that drive.

## Options

The role flags and the two NVMe flags are the bootstrap's own; every other
argument is forwarded to the installer that runs.

Bootstrap flags, for a Raspberry Pi 5 that starts from an NVMe drive (see
[A Raspberry Pi 5 that starts from an NVMe drive](#a-raspberry-pi-5-that-starts-from-an-nvme-drive)):

- `--add-nvme-power-settings` adds the NVMe power settings without asking, also
  when there is no terminal to ask on, for example the install line with
  `--add-nvme-power-settings`. When the line cannot take them (one it
  will not read, another value for one of them, or a bare `--`), the run asks
  whether to go on without them, and otherwise stops with status 3, as for a
  drive known to disconnect.
- `--no-nvme-power-settings` never adds them and never stops for them, also on a
  drive known to disconnect, and says what that leaves, the running system
  included (settings on the line that the Pi has not restarted with yet): for a
  Pi whose settings were taken off on purpose, or one where they cause trouble.
  An empty boot line still stops the run.

The two together are refused, with nothing changed (status 3).

Wizard flags (Terminal PC): `--skip-taskpi`, `--skip-ml`, `--include-standalone`,
`--dev-mode` (skip rig-subnet networking on computers without the second network
port), `--non-interactive`, and `--only <phases>` or `--skip-phase <phase>` to run
or skip wizard phases (`--only 1,4,5` re-deploys the rigs; the `=` forms work too).
For example, a Terminal PC without the rig network:
the install line with `--skip-taskpi --skip-ml --dev-mode`; the full lab: with
`--start-rig-id 01`.

Standalone-Pi flags: `--only <phases>`, `--skip-phase <phase>`, `--dry-run`,
`--verbose`, `--non-interactive`, and on releases that can reinstall,
`--reinstall keep|delete`, `--confirm-delete=<name>`, `--inventory` (on its own;
see [A Raspberry Pi that already has MoreBees](#a-raspberry-pi-that-already-has-morebees)),
`--allow-older-release`. For the Terminal PC role the bootstrap refuses
`--reinstall`, `--confirm-delete` and `--inventory`, which only the standalone
installer takes, before it signs in. For example, to re-run only the DAQ HAT library phase:
the install line with `--standalone --only 20`. Phases go by number; names (`daqhats`,
`camera`) work with installers from v0.5.0-rc.1 on.

Environment variables (put them before `bash` in the install line, or before
`bash "$mb"` in the long one):

| Variable | Meaning | Default |
|---|---|---|
| `RSO_APP_REPO` | app repository slug (GitHub now names it `JConeLab/MoReBeES` and forwards the old name, which the bootstrap keeps for now) | `JConeLab/RenAndStimPi` |
| `RSO_GIT_REF` | tag, branch or SHA to install (a reinstall takes release tags only) | latest stable `vX.Y.Z` |
| `GH_TOKEN` | pre-issued token for fully headless installs. It must read the app repository and, for the key request, open issues in this repository. A classic token needs the scopes `repo` and `read:org` (without `read:org`, gh before 2.40, including Raspberry Pi OS Bookworm's 2.23, calls it not signed in); a fine-grained one needs both repositories, with *Contents: read* and *Issues: read and write*. The bootstrap stores nothing of it; a sign-in already stored on the computer is treated as a reused one (see [Your GitHub sign-in](#your-github-sign-in)) | none (browser device flow) |
| `RSO_KEEP_BUILD_CLONE` | `1` keeps `~/projects/RenAndStimPi`, which the installer removes at the end of an install once the release in `~/rso` works (the standalone installer from v0.5.1, the lab setup wizard's phase 10b), and in a reinstall (from v0.5.2, planned), where a Keep keeps it at the end and a Delete leaves it out of what it removes; passed to the installer on `sudo`'s command line, for a new install and a reinstall | unset |
| `RSO_KEY_REGISTRAR` | `0` (or `false`, `no`, `off`) never asks the key registrar: an admin's sign-in adds the key itself, and anyone else gets the public key printed for an admin to add | `1` |
| `RSO_KEY_REGISTRAR_REPO` | the repository (owner/name) the key request goes to, for testing the registrar in a copy of this repository | `JConeLab/morebees-installer` |

## How a run ends

The bootstrap exits with the installer's own status, or with its own when it
stops before the installer runs, and says what it means:

| Status | Meaning |
|---|---|
| 0 | MoreBees is installed; or, for `--help`, `--dry-run` and `--inventory`, the answer was printed and nothing was installed. |
| 2 | Installed with problems; the installer's log names them. |
| 3 | Stopped before installing, as the message above says: the installer changed nothing. What the bootstrap had already done on a new computer (gh, the download in `~/projects/RenAndStimPi`, the deploy key) stays, and the next run reuses it. |
| 4 | The reinstall did not finish, and the previous installation was put back. |
| 5 | The bootstrap added the NVMe power settings to the boot line and stopped before installing, or found that restart still to come. Restart the Pi, then run the same command again. No other stop ends with 5: an installer that stops with 5 makes the bootstrap exit 1, with a failure report, and so does any other 5. |
| 129, 130, 143 | Interrupted. Run the same command again: it finishes or undoes what was started. On a Pi whose installer had already made it count as installed (`~/rso/current` and the role file `/etc/rso/role`, which phase 70 writes near its end), the bootstrap prints the install line with `--only 75,80,90` instead (and, when the command had `--reinstall`, says to leave it out: an installer that can reinstall refuses it with `--only`), which runs the install's last steps and keeps the setup copy in `~/projects/RenAndStimPi`. When that installer also left a reinstall's journal, it prints the plain advice instead: the same command again finishes or undoes that reinstall, and `--only` is refused while the journal is there. |
| 1 or another | Something failed; a failure report to copy and paste is printed. |

The closing line "Future updates arrive inside the app" appears only when it is
true: the deploy key reached GitHub during the run, and the app runs from
`~/rso/current`, which fetches through that key. Otherwise the closing lines say
which, and give a command for `~/rso/current`: the one that points the release
at the key when the key works, or when the run has already said to point it once
the key works, and otherwise the one that sets the key up. A run gives the first
one only once, so a computer whose sign-in stays gets it with that message,
before the closing lines. Both change nothing until GitHub accepts the key, with
one exception: the set-up command for a release older than MoreBees v0.5.1,
whose script has no `--verify-first` and points the release at the key before it
checks the key (see the troubleshooting entry for "registered ..., but it does
not work from here yet"). The installers remove `~/projects/RenAndStimPi` once
the release works, so the commands never name it.

When the installer on a Pi ends with 3 or 4 after the bootstrap signed in, and
the deploy key does not work, the run ends with the set-up command for the
release still in `~/rso/current`, unless it has already given the command that
points that release at the key. A command given earlier for after a reinstall
can name `--verify-first`, which a release older than MoreBees v0.5.1 refuses.

## Logs

- **The bootstrap's log**: `~/.local/state/morebees/bootstrap-<date>-<pid>.log`
  (under `$XDG_STATE_HOME` when that is set), readable only by you (mode 0600).
  It holds the bootstrap's own messages, the installer's command line and its exit
  status, and after an NVMe change the boot line before and after, both SHA-256
  sums and the undo command. Its path is printed at the end of every run. It is
  not a copy of the installer's output: the installers keep their own logs, and
  copying their output would turn off their live progress line.
- **The standalone installer's log**: `/var/log/renandstimpi_standalone_installer.log`.
- **The lab wizard's log** (Terminal PC): `/tmp/rso_deploy_wizard_<date>.log`, named
  at the top of the wizard's output, and the Terminal installer's
  `/tmp/rso_installer.log`.

## Your GitHub sign-in

- **What it is for.** The app repository is private. The sign-in lets this
  computer clone it and get its own read-only deploy key added to the
  repository. Once the key works and the release the computer runs fetches
  through it, the computer updates with the key alone, and the bootstrap signs
  you out.
- **Who adds the key.** Only an admin of the app repository can add a deploy
  key, so the bootstrap asks the **MoreBees key registrar**, whoever you are: it
  opens an issue in this repository titled `deploy key: <computer name>`, with
  the computer's public key as its body, and waits up to five minutes for the
  answer. A workflow here
  ([`register-deploy-key.yml`](.github/workflows/register-deploy-key.yml)) adds
  the key, read-only, when your account can read the app repository, then
  answers on the issue, closes it and locks it. It acts through a GitHub App that
  the lab owns, so no person's admin rights are lent out, and the key does not
  depend on your sign-in afterwards. Only when the registrar gives no key that
  works does the bootstrap add the key with your own sign-in, which works for an
  admin. With the standalone role and MoreBees v0.5.1 or later it first asks
  GitHub whether your account may add keys: an account that may not is told so,
  and the bootstrap does not try. A key it adds is then checked to be read-only,
  and one that GitHub lists as able to write is removed again.
  `RSO_KEY_REGISTRAR=0` turns the request off.
- **What the request shows.** This repository is public, so anyone can read the
  issue: your GitHub name, the computer's name (its host name, without the
  domain) and its public key, and the registrar's answer, which says whether
  your account can read the app repository. The request carries no secret: no
  token, no password, and a public key only lets GitHub check that the computer
  holds the matching private key, which never leaves the computer. A public key
  can be used only once on GitHub, though, so in the minute before the registrar
  adds it, someone could add it elsewhere first; the computer then needs a new
  key (see [Troubleshooting](#troubleshooting)).
- **What the token can do.** GitHub's device flow gives `gh` a token with the
  scopes `repo`, `read:org` and `gist` (gh's minimum). `repo` grants read and
  write access to every repository your account can reach, so the token is kept
  on the computer for as short a time as possible: with the standalone role it is
  removed as soon as the deploy key works, before the installer runs. The
  bootstrap never asks gh's git question, so the token does not get the
  `workflow` scope.
- **Signing out, revoking, and the deploy key.** Signing out removes the token
  from the computer (and gh's credential-helper lines from `~/.gitconfig`; with
  `--inventory`, those lines go back as they were instead).
  GitHub CLI 2.106.0 and later also revoke the token on GitHub when they sign
  out; older versions (Raspberry Pi OS Bookworm ships 2.23.0) leave it valid until
  you revoke it, or until GitHub revokes it after a year without use. To revoke
  it yourself: <https://github.com/settings/applications>, under *Authorized
  OAuth Apps*, *GitHub CLI*, *Revoke*. That revokes every gh sign-in of your
  account at once, everywhere, not only on this computer, and with them every
  deploy key they added (next point).
- **Revoking a token deletes every deploy key that token added.** A key the
  registrar added belongs to the lab's GitHub App, so revoking your sign-in does
  not touch it. A key an admin's sign-in added (when the registrar gave none)
  does: revoking that sign-in, or the whole *GitHub CLI* authorization above,
  deletes the key, and the computer stops updating until it has a key again. So
  the bootstrap signs out without revoking (`gh auth logout --no-revoke`) when
  your sign-in added the key itself, or may have (an add that failed without
  GitHub refusing it), or when it reused a sign-in that this run did not create,
  and says so. That only means the bootstrap does not revoke it: GitHub itself
  revokes a sign-in after a year without use, so replace such a key with one the
  registrar adds. An admin deletes it under the app repository's *Settings*,
  *Deploy keys*, then asks the registrar for the computer's key by hand
  ([Troubleshooting](#troubleshooting)). Keys added by older bootstraps, before
  the registrar, were all added with admins' sign-ins.
- A sign-in, this run's or one it reused, stays only if the release the
  computer runs fetches over HTTPS, because its updates use it: a release
  without the deploy-key script, for example, or a Terminal PC's release that
  was already in `~/rso/current`, which the bootstrap leaves as it is (a release
  folder that a new install made is pointed at the key once the key works).
  While `~/rso/current` holds no release, the same holds for the checkout when
  it fetches over HTTPS with the sign-in: when the computer has no deploy key,
  or, with the standalone role and MoreBees v0.5.1 or later, when its key did
  not work, which leaves the checkout on HTTPS. The
  bootstrap says why the sign-in stays, prints the command that points the
  release at the key when the computer has one (it changes nothing until GitHub
  accepts the key), then how to sign out. A computer whose release fetches
  through its deploy key, or that has no release or checkout left, gets nothing
  from a sign-in, so the bootstrap signs it out, at the latest after the
  installer, even while the key does not work yet. With a token from
  `GH_TOKEN`, a sign-in already stored on the computer follows the same rule as
  a reused one: it is signed out without revoking it, or it stays, and the
  bootstrap prints how to sign it out later.
- `--inventory` follows its own rule: it leaves GitHub as it found it. The
  sign-in it made, only to download the release whose installer answers, is
  signed out at its end, even when the release in `~/rso/current` fetches over
  HTTPS; a sign-in that was already there stays (see `--inventory` in
  [A Raspberry Pi that already has MoreBees](#a-raspberry-pi-that-already-has-morebees)).

## Security notes

- With the standalone role (`--standalone`, the default on a Raspberry Pi) and
  MoreBees v0.5.1 or later, whose key script takes `--key-only` and
  `--verify-first`, the computer first records GitHub's published SSH host
  keys, which the bootstrap carries, so that a host showing another ED25519,
  ECDSA or RSA key as GitHub's is refused; and the checkout moves to the key
  only once GitHub accepts it. A key that GitHub registered is checked once
  more after the installer.
- `install.sh` runs `bootstrap.sh` only at the pinned commit, and only after
  checking its SHA-256. The install line reads `install.sh` from `main`, which
  changes only through a pull request with green CI (a ruleset on `main`); the
  long line in [Check it yourself](#check-it-yourself) reads nothing from
  `main`, so a later change to this repository cannot change what it runs.
- This script contains **no secrets** and never asks you to paste a token into a
  command line. Authentication is GitHub's official device flow through the `gh`
  CLI.
- `install.sh` and `bootstrap.sh` each run inside a `main()` called on their last
  line, so a download cut short can never run half a script. `install.sh`, read
  by bash as it arrives, calls it inside braces, which bash reads whole first, so
  even a cut inside that line runs nothing.
- The deploy key left on the computer is **read-only** and scoped to the single
  app repository; revoke it at any time under the app repository's
  *Settings*, *Deploy keys*.
- The key registrar's GitHub App can administer the app repository: adding a
  deploy key needs that, and GitHub offers nothing narrower (the same permission
  can delete that repository). Its private key is a secret of this repository's
  `key-registrar` environment, which only workflows on `main` can use, so
  whoever can land a change on `main` can use the App: the review rule on `main`
  is what guards it. That rule does not require a review yet: until it does
  (planned for 14 December 2026, once the current delivery is finished), any
  account that can write here can merge alone, and so use the App.
- The workflow uses only three things from an issue: its author, a computer name
  and an ed25519 public key. It checks each before using it, and adds keys
  read-only, only when the author can read the app repository. It trusts that
  the author opened the issue: an app or token the person has allowed to open
  issues on public repositories can therefore ask for a key in their name.
- A key the registrar adds stays when the person who asked loses access to the
  app repository, and revoking their tokens does not remove it. When someone
  leaves, delete the deploy keys whose titles name their GitHub name (each title
  ends `(<date>, <name>, installer issue #<n>)`).
- To read the scripts before running them, open `install.sh`
  (`curl -fsSL https://raw.githubusercontent.com/JConeLab/morebees-installer/main/install.sh | less`),
  or run the first part of the long line, then `less "$mb"`, then `bash "$mb"`.

## Requirements

- Ubuntu 22.04 or 24.04 (Terminal PC) or Raspberry Pi OS Bookworm (Pi)
- A GitHub account with read access to the app repository
- `sudo` rights on the computer

## Troubleshooting

- **"... cannot read JConeLab/MoReBeES yet"**: GitHub says this account cannot
  see the private app repository. If a lab admin invited you, accept the
  invitation in the email GitHub sent you, then run the command again; if not,
  ask an admin to invite the account. A sign-in this run made is signed out.
- **"could not read ... with this GitHub account"**: the account cannot read the
  private app repository, or GitHub could not be reached. For the first, ask an
  admin to invite the account; for the second, run the command again once GitHub
  can be reached.
  - **"could not read ... with the token from GH_TOKEN or GITHUB_TOKEN"**: the
    token is what was checked, and nothing of it is stored here. Run again with a
    token that can read the app repository (see `GH_TOKEN` above), or once GitHub
    can be reached. A sign-in stored beside it was not checked; the bootstrap
    says what to do with it.
  - Otherwise the session that was used stays signed in, and a run again reuses
    it: to run with another account, remove it first with the command the
    bootstrap prints. Where the release in `~/rso/current` fetches over HTTPS with
    a session that was there before the run, the bootstrap says to keep it if only
    the network was at fault, since the release's updates use it.
- **"the GitHub sign-in did not finish, or GitHub could not be reached"**: the
  one-time code was not entered in time or was declined, or GitHub could not be
  reached. Run the command again, and sign in with an account that can read the
  app repository. A session stored on the computer before the run, which GitHub
  rejected or could not check, was not used: where the release in
  `~/rso/current` fetches over HTTPS with it, it stays, since that costs nothing
  if it was revoked; otherwise the bootstrap prints how to remove it. A run again
  uses it if GitHub accepts it then, and signs in anew if not.
  - **"GitHub did not accept the token from GH_TOKEN or GITHUB_TOKEN, or could not
    be reached"**: with a token set, the token is what was checked, and the
    bootstrap offers no sign-in, since gh refuses one while a token is set. Check
    the token (a classic token needs `repo` and `read:org`; see `GH_TOKEN`
    above), or run the command again once GitHub can be reached.
- **"could not register the deploy key automatically"**: neither the key
  registrar nor your own sign-in (adding deploy keys needs admin rights) added
  the key, or your sign-in added one that GitHub listed as able to write, which
  the bootstrap removed again, or, when it could not, said where to delete it.
  When GitHub says that your account may not add
  keys, the bootstrap says so and does not try (with the standalone role and
  MoreBees v0.5.1 or later, which also print the public key there). When adding
  it with your own sign-in failed without GitHub refusing
  it, the bootstrap says so: the key may be there anyway, tied to your sign-in
  (see [Your GitHub sign-in](#your-github-sign-in)).
  When the bootstrap opened a key request, it names it: the registrar's answer
  there says why, for example an account that cannot read the app repository.
  A request is usually answered within a minute; once it closes with
  "Registered", re-run the printed command. One still open after 15 minutes has
  most likely not run (GitHub Actions down or slow; its *Actions* tab shows it):
  ask the registrar again by hand (below) or an admin. Otherwise the public key
  is printed: send it to an admin to add under *Settings*, *Deploy keys*
  (read-only), then re-run the printed command.
- **"the key registrar registered this computer's key ..., but it does not work
  from here yet"**: the key is on the app repository, so nothing more is needed
  from an admin. GitHub may need a minute more to accept a new key, or the
  network blocks outbound SSH on port 22; with the standalone role and MoreBees
  v0.5.1 or later, the bootstrap's check and the app's update checks use
  GitHub's SSH on port 443 where port 22 does not answer, and on a new install
  the bootstrap checks a registered key once more, through the release its
  installer made. Run the printed
  command later, or from a network that allows SSH to GitHub: it checks the key
  again and opens no new key request. If it prints the public key with GitHub's
  steps for adding it, skip those: the key is there. From MoreBees v0.5.1 the
  command ends in `--verify-first`: the release's script then checks the key
  first, also over GitHub's SSH on port 443 where port 22 is blocked, and
  changes nothing until GitHub accepts it. An older release's script points the
  release at the key before it checks it, so a release that fetched over HTTPS
  stops updating if the check then fails. For such a release, run it only where
  SSH to GitHub works, or put the release back with
  `git -C ~/rso/current remote set-url origin https://github.com/JConeLab/RenAndStimPi.git`.
- **"Host key verification failed"** in the key's check: what answered as
  GitHub showed another key than the ones recorded for it. With the standalone
  role and MoreBees v0.5.1 or later, the bootstrap records GitHub's published
  host keys in `~/.ssh/known_hosts` before the first SSH connection. Some
  networks intercept SSH: try another network. If GitHub has replaced its keys
  since this bootstrap was released, compare its page
  [GitHub's SSH key fingerprints](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints)
  with `ssh-keygen -l -F github.com` and `ssh-keygen -l -F '[ssh.github.com]:443'`,
  and report the difference in this repository's issues: a run of this
  bootstrap adds its recorded keys again until a newer release carries the new
  ones. Once that release is out, remove the old lines with
  `ssh-keygen -R github.com` and `ssh-keygen -R '[ssh.github.com]:443'`, then run
  the install line again.
- **"could not fetch from the app repository."** on a computer where an earlier
  run stopped partway: a first run with bootstrap release 5 or earlier that
  stopped after its deploy-key step had pointed the setup copy
  (`~/projects/RenAndStimPi`) at the deploy key, and before the key was added,
  left a copy that the key cannot fetch. With the standalone role, this release
  puts such a copy back on HTTPS before fetching it, and back on the key once the
  key works. Elsewhere, put it back by hand, then run the install line again:
  `git -C ~/projects/RenAndStimPi remote set-url origin https://github.com/JConeLab/RenAndStimPi.git`.
- **"could not set up the deploy key (its key or its SSH host block)"**: the
  deploy-key script could not make the key or write its SSH host block, and its
  own message just above says why (for example a `~/.ssh/config` you cannot
  write). Fix that, then run the printed command. If it says GitHub refused the
  key, ask the key registrar by hand (below) or an admin.
- **Asking the key registrar by hand**: open an issue in this repository, signed
  in as an account that can read the app repository (on the website, or with
  `gh issue create`), titled `deploy key: <the computer's name>` (1 to 63
  letters, digits, `.`, `_` and `-`; the registrar leaves any other title
  unanswered), with the computer's public key as the only line of its body:
  `cat ~/.ssh/rso_deploy_ed25519.pub` on that computer prints it. When the issue
  closes with "Registered", run on the computer
  `bash ~/rso/current/scripts/setup_terminal_deploy_key.sh --repo ~/rso/current --verify-first`
  (from MoreBees v0.5.1; on an older release leave out `--verify-first`, and see
  the entry above for a release that fetches over HTTPS).
- **A private key pasted into a request by mistake** (the file without `.pub`):
  it is public at once, in the issue and in its run's log, so treat it as lost.
  Give the computer a new key (below), and have an admin of the app repository
  check its *Settings*, *Deploy keys*: if the old key is there, delete it. An
  earlier request for the same key can still add it while its run is queued or
  running: cancel that run in this repository's *Actions* tab, or wait for it to
  end, then check again. Then delete the run's log (its page, *Delete all logs*;
  anyone who can write here can), and ask an organization owner to delete the
  issue: deleting issues is off in this organization until an owner turns it on.
- **A key that is in use elsewhere** (the registrar answers "already in use", or
  the bootstrap says so): GitHub lets a public key be used only once, and this
  one is on another repository or an account. Give the computer a new key: on
  it, run
  `mv ~/.ssh/rso_deploy_ed25519 ~/.ssh/rso_deploy_ed25519.in-use && mv ~/.ssh/rso_deploy_ed25519.pub ~/.ssh/rso_deploy_ed25519.pub.in-use`,
  then `bash ~/rso/current/scripts/setup_terminal_deploy_key.sh --repo ~/rso/current --verify-first`,
  which makes a new key and prints it, and ask the registrar by hand (above) or
  an admin to add it. `--verify-first` (from MoreBees v0.5.1) leaves the
  release's origin as it is until GitHub accepts the new key. An older release's
  script refuses `--verify-first`, so leave it out there; that script points the
  release at the new key at once, so a release that fetched over HTTPS stops
  updating until the key is added: put it back with the command in the
  "registered ..." entry above.
- **"MoreBees is in use"**: an `--only` run of phase 20, 70, 75 or 90, or on a
  Pi 5 on NVMe any run that would change the boot line or advise a restart,
  found a MoreBees window, a task, the hardware setup, or a camera session. Let
  it finish or close it, then run the command again.
- **"A MoreBees installer is running on this Pi"**: an `--only` run, a full run
  on a new Pi, on one whose install stopped part way or on one with an
  unfinished reinstall, or an `--inventory` through the target release on one
  with an unfinished reinstall, found the installer's lock held or a process
  that runs `install_standalone.sh`. Wait for it to end, then run the command
  again.
- **"A reinstall has not finished on this Pi"** or **"MoreBees stays blocked"**:
  a reinstall was stopped part way (a power cut, or a run stopped early), or is
  still running. Until it is finished or undone, the bootstrap runs no `--only`,
  and MoreBees' launchers stay maintenance stubs if the reinstall had put them
  in place (it does so early, and takes them away near its end). When the
  bootstrap lists an installer that is running, let it end first. Then run the
  install line again, without `--only` (and without an `RSO_GIT_REF` that names
  another release): the release that started the reinstall finishes it, or puts
  the previous installation back. When its journal cannot be read, the release a
  full run picks does that (the installed one when its installer can reinstall,
  otherwise the newest). When the release that started it no longer exists (the
  bootstrap says so), put `RSO_GIT_REF=<a release tag whose installer can
  reinstall>` before `bash` in the install line: that release's installer
  finishes or undoes it instead.
- **"the downloaded bootstrap.sh does not match its pinned SHA-256"** (the install
  line) or **`sha256sum: WARNING: 1 computed checksum did NOT match`** (the long
  line): the download is not the pinned file, and nothing was run. Run the line
  again; if it keeps failing, copy it again from this README.
- **A Pi 5's NVMe drive disconnects** (`nvme nvme0: controller is down` in
  `journalctl -k`, and the Pi can no longer write to its disk): restart the Pi.
  If the bootstrap has not yet said "MoreBees is already installed on this Pi",
  run the install line again with `--add-nvme-power-settings`, or answer `y`
  when the bootstrap asks: it adds the NVMe power settings to the boot line and
  stops with status 5; restart the Pi again and run the same command once more.
  Once it says so, close MoreBees, then run the install line with `--only 10
  --add-nvme-power-settings`: the bootstrap adds the settings and stops with
  status 5 before phase 10 runs, so nothing is reinstalled, and after the
  restart nothing more is needed. When the line has them already, nothing is
  added and phase 10 (the system packages) runs again, which installs nothing
  new: it refreshes the package lists and finds its packages installed. On a Pi
  where a reinstall has not finished, `--only` is refused: run the install line
  with `--add-nvme-power-settings` and without `--only`; it adds the settings
  where this Pi needs them and stops with status 5 before it hands the Pi over,
  and after the restart the install line, run again, finishes the reinstall. To
  undo the settings, see [A Raspberry Pi 5 that starts from an NVMe
  drive](#a-raspberry-pi-5-that-starts-from-an-nvme-drive).

## For maintainers

### Tests and CI

`bash tests/run_tests.sh` runs the bootstrap end to end in a sandbox, with `gh`,
`sudo` and the installers stubbed, a stand-in device tree, boot folder, sysfs,
boot ID, `lsblk`, `sha256sum` (GNU's `-c --quiet`, which macOS lacks, so that the
undo command runs as printed) and kernel log for the NVMe check, and real git
against a small
stand-in for the app repository (Linux or macOS; it needs git and bash, and
python3 in `/usr/bin` or `/bin` for the reinstall journal's scenarios). No test
reads or changes the computer it runs on; `install.sh` runs there too, against a
stand-in `curl` and a stand-in bootstrap. The key registrar's script runs there
too, against a stand-in `gh api` and a real key from `ssh-keygen`, and its
workflow file is checked for its trigger, permissions and pinned actions. Every
shell file must be clean under ShellCheck 0.11.0:
`shellcheck *.sh scripts/*.sh tests/*.sh .github/scripts/*.sh`, and every
workflow file under actionlint 1.7.12: `actionlint`.
`.github/workflows/ci.yml` runs all three on every pull request and on every
push to `main`.

### The key registrar

`.github/workflows/register-deploy-key.yml` runs
`.github/scripts/register_deploy_key.sh` for every issue opened with a title
that starts `deploy key: ` (see [Your GitHub sign-in](#your-github-sign-in)). It
needs:

- the GitHub App **MoreBees Key Registrar**, owned by JConeLab, with the
  repository permission *Administration: Read and write* (and *Metadata*), no
  webhook, installed on the app repository only. Only an organization owner can
  install or approve it, because of that permission;
- the environment `key-registrar` in this repository, usable from `main` only,
  holding the secret `KEY_REGISTRAR_PRIVATE_KEY` (the App's private key, the
  whole `.pem`) and the variable `KEY_REGISTRAR_CLIENT_ID` (the App's client ID).

Whoever can land a change on `main` can use the App, so `main`'s review rule
guards the App as much as it guards what every computer installs.
`.github/CODEOWNERS` names the app repository's admins for every path; when
those admins change, change the file with them. The "Protect main" ruleset does
not require their review yet: until the current delivery is finished (planned
for 14 December 2026), any account that can write here can merge alone. Then it
is set to require one approving review from a code owner other than the
author, with the latest push approved. In the environment's settings, leave
"Allow administrators to bypass configured protection rules" off (it is off),
so that an admin cannot use it from another branch.

To rotate the App's key: generate a new private key on the App's settings page,
replace the secret, then delete the old key there. Keys the App added stay when
it is rotated, uninstalled or deleted, and when the person who asked for them
loses access: review the app repository's deploy keys now and then, and when
someone leaves, delete the keys whose titles name them. Each request's issue
shows its answer, and each run's log names the computer, the key's fingerprint
and the outcome.
To check it end to end, open an issue `deploy key: registrar-test` here with a
throwaway key's `.pub` line as its body, then delete that deploy key from the
app repository afterwards.

### Trying a branch on a Pi

Before release, run the bootstrap from a branch's raw URL; there is no checksum
to check, because a branch moves:

```sh
mb="$(mktemp)" && curl -fsSL -o "$mb" https://raw.githubusercontent.com/JConeLab/morebees-installer/<branch>/bootstrap.sh && bash "$mb" --standalone
```

### Releasing the bootstrap

A commit cannot contain its own hash, so the pin always follows the code:

1. Merge the bootstrap change into `main` through a pull request with green CI.
2. On a new branch from `main`, run `scripts/pin.sh <the merged commit>`. It
   writes that commit and the SHA-256 of `bootstrap.sh` there into `install.sh`
   and into this README's long line; `scripts/pin.sh --check` confirms the
   result, and that the two pins agree.
3. Open a pull request titled `release: pin <short sha>` with only that change,
   and merge it. From then on both lines run the new bootstrap.

Between steps 1 and 3 this README already describes the new bootstrap while the
lines still run the previous one, so keep that window short.

An older pin must keep working with newer app releases, because some people still
copy an old line. To undo a release, pin the previous commit again.
