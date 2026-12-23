# zmk - Claude Code Instructions

`.pre-commit-config.yaml` runs shellcheck, shfmt and the bats suite in `tests/` on every commit,
and its comments say why shfmt takes no formatting flags.

## Dev vs installed

This repo is the source; `~/.local/share/zmk/` is the installed clone that `~/.local/bin/zmk`
points at. Never edit the installed copy — change it here, push, and run `zmk update`, which moves
the installed checkout to the newest tag. The installed clone sits on a tag, not on `main`.

## Building firmware is not a unit test

Every code path past `check_requirements` runs Docker and takes minutes, so the fast checks are
`shellcheck`, `shfmt -d`, `zmk --help` and `zmk check` in a real config repo. A real verification
is a build:

```sh
cd <config-repo> && zmk build
```

The Zephyr module is the `shared/` directory beside the config repo's main checkout, bind-mounted
into the container. Each keyboard's config repo sits beside it and consumes it. A worktree finds
its main checkout through `git rev-parse --git-common-dir`, so it mounts the same module.

## Two flag traps, both learned the hard way

**`ZMK_EXTRA_MODULES`, never `ZEPHYR_EXTRA_MODULES`.** ZMK sets the latter itself to register its
own board definitions, and passing it as a CLI `-D` clobbers that list. It surfaces as
`No board named 'nice_nano' found`, which points nowhere near the cause.

**A bad `-D` persists in `CMakeCache.txt`.** After changing any CMake flag, the next build needs
`--pristine` to clear it, or the fixed script still fails the same way. `--pristine` only wipes the
build directory; it does not re-download the west workspace.

## The workspace cache is keyed on a basename

`ZMK_WORKSPACE` defaults to `~/.cache/zmk/<basename of the main checkout>`, so a worktree builds in
its main checkout's workspace rather than fetching its own. Two keyboard repos with the same
directory name would share a workspace and thrash `west update` between them. That has not
happened, and is the thing to remember before renaming a config repo.

`~/.local/share/zmk/` is where the tool's own clone installs, so no workspace may live there. Both
the tool and the installer move a workspace they find there to the cache path. Letting the clone
replace it would remove several gigabytes of west checkout. Where the cache already holds a
workspace of that name, both keep the cached one. The installer then removes the other copy with
the directory it replaces.

## `yq`, `git` and the build container each have one door

Every `yq` read goes through a getter. `get_targets` reads every build target's fields in one call,
and `get_drawn_layers_json` reads the drawer yaml. A new read gets a getter beside them. A verb
that reads targets runs `load_targets` once, which fills one `TARGET_*` array per field, so no
verb starts yq for each field of each target. A new build.yaml field joins `get_targets` and gets
an array of its own.

yq answers a missing key by succeeding, so a getter's exit status says nothing about whether the
field was there. An empty board is the one empty field that is a defect. `targets_without_board`
is the check on it, which `build` refuses on and `check` reports. The comment above that function
lists why every other field's empty value is legitimate. A new required field joins that check.

A `build.yaml` value reaches the container as an argument to `build_target`'s fixed script, never as
text inside it, so a quote in one cannot become a command. A new field joins `west_args` there. An
output name also becomes part of host paths, and `targets_with_unsafe_name` is the check on it.

Every container that builds or updates the workspace starts through `run_in_container`, which runs
it as the caller with `HOME=/tmp`. `reclaim_from_root` is the one `docker run` outside it. It runs
as the image's root on purpose, because only root can hand root-owned files back to the caller.

Every `git` call goes through `run_git`, which each of `bin/zmk` and `install.sh` defines for
itself. The installer cannot source `bin/zmk` before it has cloned it. In `bin/zmk`,
`main_checkout`, `get_version` and `no_answer_from_remote` call it. In `install.sh`, the two clones,
the pull and the rev-parse call it. The bashselfupdate library is the sanctioned exception: it runs its own `git`
for `zmk update`, the release notice and the installer's move to the newest tag.

The other tools zmk drives each run from one place: `keymap-align` in `cmd_align`, `keymap` in
`cmd_draw`, `udisksctl` and `findmnt` in `mount_new_device`, and `python3` in
`check_layer_drift`. `bin/zmk` resolves its own symlink with `readlink`, so only `check` starts
`python3`.

A program's exit code never becomes zmk's own, because 2 and 4 already mean something here. A bare
call to a program that can fail ends in `|| exit_after_failed_program <program> "$?"`, which exits 1.

## `draw` renders, it does not parse

The drawer YAML is hand-written, with labels the keymap does not carry, and `draw` only renders it
to SVG. `keymap parse` reads these keymaps, but it writes each binding as the keymap spells it:
`&tmux_zoom` where the drawing says `ZOOM`, even with `keymap_drawer.config.yaml` passed.

So a keymap change never reaches the drawing, and `check` is what catches it. `check_layer_drift` in
`bin/zmk` is the comparison, and the README's `check` section lists each kind of drift it reports.

A YAML generated by `keymap parse` could not drift, so generating it would make the drift
comparison redundant, at the cost of those labels.

## The tests pin `--help` and `update`, and flashing cannot run in CI

`tests/help.bats` checks that every verb answers `--help` and `-h` with its own usage instead of
running. `tests/self-update.bats` runs `zmk update` and the update notice against a stub
`bashselfupdate` library, and checks that both pass it the same checkout and remote. No other verb's
behavior is tested. `bin/zmk` ends in a bare `main "$@"`, so sourcing it runs a command, and no
function can be called on its own from a test.

Flashing could not be tested in CI even then. It needs real hardware in bootloader mode, so nothing
there exercises `cmd_flash`. The parts worth re-reading before changing it: detection is a set difference against what was already attached
rather than a label match, because labels differ per board; `INFO_UF2.TXT` is what confirms the new
volume is a bootloader; and `cp` is expected to fail, since the board reboots mid-write.
