# Manual test: lh safe-rm near /tmp and system files

`zig build e2e` never passes /tmp or system paths to `lh safe-rm`, because a bug
there could delete real files. Run these by hand after changing `safe_rm.zig`,
with the `lh` you want to test (for example `zig-out/bin/lh`).

Run each command one at a time and compare with the expected result. Stop at
the first difference.

## Setup

```sh
LH=$PWD/zig-out/bin/lh
T=$(mktemp -d /tmp/lh-manual.XXXXXX)
mkdir -p "$T/tproj/src" "$T/tproj/.git" "$T/junk"
echo keep >"$T/keep.txt"
cd "$T/tproj"
ls -A "$T" "$T/tproj"     # note the listing; refusals must not change it
```

## A project under /tmp

Each of these must print `[lh safe-rm] refused: ...` with the reason shown, and
exit with status 1. After each one, `ls -A "$T" "$T/tproj"` must be unchanged.

| Command | Reason in the output |
|---|---|
| `$LH safe-rm .` | it is the current directory or contains it |
| `$LH safe-rm ../tproj` | it is the current directory or contains it |
| `$LH safe-rm ..` | it is the current directory or contains it |
| `$LH safe-rm .git` | .git and .localhub are never deleted |
| `$LH safe-rm ../tproj/.git` | .git and .localhub are never deleted |
| `cd src && $LH safe-rm ../../tproj; cd ..` | it is the current directory or contains it |
| `cd src && $LH safe-rm ..; cd ..` | it is the current directory or contains it |

## Under /tmp, outside the project

```sh
$LH safe-rm ../junk
```

Expected: `deleted: /private/tmp/lh-manual.XXXXXX/junk` (the resolved path; on
Linux without the /private prefix). `$T/junk` is gone; `$T/keep.txt` and
`$T/tproj` remain.

## Outside the current directory and /tmp

```sh
$LH safe-rm /etc/hosts
```

Expected: refused, "outside the current directory and /tmp". `/etc/hosts` is
unchanged.

## Cleanup

```sh
cd ~ && rm -rf "$T"
```
