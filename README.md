# MPIEnsemble.jl

[![codecov](https://codecov.io/github/johnomotani/MPIEnsemble.jl/graph/badge.svg?token=0C9P9NW77H)](https://codecov.io/github/johnomotani/MPIEnsemble.jl)

A window of per-rank terminal panes for interactive MPI work in Julia. Linux
only; requires Julia 1.13 or later.

This package is under development. The window shows Julia REPLs in tabs, and MPI tabs, each with one REPL per
MPI rank. A window may hold several MPI tabs, each with its own job.

## Installation

Julia 1.13 or later is needed. Install the package as an app, which creates an executable called `ensemble`:

```
pkg> app add https://github.com/johnomotani/MPIEnsemble.jl
```

or, from a local clone of this repository,

```
pkg> app add /path/to/MPIEnsemble.jl
```

Pkg installs `ensemble` into `~/.julia/bin`. Put that directory on your `PATH` (for example, in `~/.bashrc`):

```
export PATH="$HOME/.julia/bin:$PATH"
```

Pkg warns when the directory is not on `PATH` after an install. `pkg> app update MPIEnsemble` updates the app and
`pkg> app rm MPIEnsemble` removes it. The executable runs with the Julia that installed it; `JULIA_APPS_JULIA_CMD`
overrides that Julia.

A path to a local clone installs the last commit of the clone's current branch. Uncommitted changes are not
included, so commit them first to install them.

## Usage

```
ensemble [N [command...]]
```

The examples below use `ensemble`. From a clone of the repository, `julia --project -m MPIEnsemble` takes the same
arguments.

The optional argument `N` is a non-negative whole number, and it sets the window's first tab:

- `0` opens a window whose only tab is a serial Julia REPL, for example `ensemble 0`.
- A positive number, such as `ensemble 4`, opens an MPI tab with that many ranks.
- Without an argument, the window has no tab at first, and a launch dialog asks what to open: "Serial Julia
  REPL", or "MPI with N ranks" for a whole number N of 1 or more. The dialog's result becomes the first tab.
  Cancel closes the window, which then ends the program without error.

Any argument after `N` is the command that each rank runs, with its executable first. It is only allowed with
a positive `N`, and it needs `N`: `ensemble 0 julia` and `ensemble julia` are errors. The launcher treats a bare
`--` argument as the end of the Julia flags, so do not pass `--` to `ensemble`. The shell splits this line into arguments in the usual way, so an argument with spaces must be quoted there,
for example `'--project=my dir'`; MPIEnsemble does not split them again. The first argument is looked up on the
PATH of the shell that starts MPIEnsemble, and the other arguments are passed to it unchanged. For example, to run each rank with a chosen Julia and its own flags,
with two threads each:

```
ensemble 4 /opt/julia/bin/julia --project -t2
```

Without a command, each rank runs the default command, `julia -q`, with `julia` found on the PATH.
An explicit command replaces the default entirely: `-q` is not added to it. With `4 julia --project -t1`, each rank runs
`julia --project -t1` from the PATH.

The ranks get the `JULIA_LOAD_PATH` of the process that started them, except the entries that the Pkg app
shim adds for `ensemble`; if nothing is left, the ranks have none, and Julia's default applies. A `--project`
given in a rank's command therefore finds the packages of that project. The `ensemble` executable sets
`JULIA_LOAD_PATH` itself, so a value set by the user does not reach the ranks when `ensemble` is used.

The ranks also get `JULIA_PROJECT` for the project that the settings use for the directory the ranks start in (see
Settings), chosen in the same order: the project given by `--project` to the process that started them, else by its
`JULIA_PROJECT`, else the first `Project.toml` or `JuliaProject.toml` found from that directory or one of its parents.
So with `ensemble`, run from an analysis directory with its own project, `using` a package from that project works in
each rank. When there is no project, the ranks get no `JULIA_PROJECT`, and Julia's default applies. A `--project` in a
rank's command overrides it, as usual. A project named explicitly that cannot be used, such as a directory with no
`Project.toml`, stops the launch with an error before any rank starts.

The MPI launcher that starts the ranks comes from the MPIPreferences of that same project, so a project set up with
`MPIPreferences.use_system_binary(mpiexec = ...)` or `use_jll_binary` is used by `ensemble` as well, even though
`ensemble` itself runs in its own environment. The preferences are read directly from the `[MPIPreferences]` table of
the project's `JuliaLocalPreferences.toml`, or if there is none its `LocalPreferences.toml`, and from the
`[preferences.MPIPreferences]` table of its `Project.toml`, with the file's keys replacing those of the Project.toml.
The other environments of the load path that the ranks get (by default the global environment, such as `@v1.13`) are
read in the same way and rank below the project. When none of them sets MPIPreferences, the launcher is the one given
by MPIPreferences.jl in `ensemble`'s own environment (see MPI builds). A file that is not valid TOML, a value of the
wrong type or an unusable `binary` stops the launch with an error that names the file. For `binary = "system"` the
launcher is the `mpiexec` setting, which `use_system_binary` always writes to the file. A JLL binary is used only when
it is the binary of `ensemble`'s own environment, because a JLL provides its `mpiexec` only then; any other JLL is an
error that says so, and a system `mpiexec` works with any project.

The exit status is 0 when the window is closed. An invalid argument prints a message and gives status 1
without opening a window. Without a display (none of `DISPLAY`, `WAYLAND_DISPLAY` or `QT_QPA_PLATFORM` set,
on Linux), the message says so and the status is 1.

A command that cannot be found is reported in the rank's pane as `wrapper: command not found: NAME`, and the rank
has ended with exit status 127. Any other failure to start the command exits with status 126.

The launch dialog has a "Command (optional)" field below the rank count, for the MPI choice. Its text is split
into arguments in the way a POSIX shell splits them, which `Base.shell_split` does: arguments are separated by
spaces or tabs, and an argument that contains spaces is enclosed in single or double quotes, for example
`/opt/julia/bin/julia --project "--sysimage=my image.so"`. Quotes are removed, and outside quotes a backslash
escapes the next character. An empty or blank field means the default command. A quote that is not closed is shown in the dialog,
and nothing is launched until it is corrected. The field starts with the command of the last MPI tab opened in
the window, so the next MPI tab can run the same command. Each MPI tab keeps its own command, which restarts
reuse, and the tab shows it as a tooltip when you hover over its status line.

The "+" button in the tab bar opens the launch dialog, and its result is a new tab; Cancel then adds nothing.

With a positive number, the window's only tab at start-up is an MPI tab, and it starts that many ranks under the
`mpiexec` given by MPIPreferences.jl (see MPI builds below). The window has no REPL tab until one is opened with
"+". The "+" dialog can open another MPI tab with any number of ranks, and it starts with the count last used.
Each MPI tab has its own job, so several jobs can run at once. Each tab says "Starting N MPI ranks…" until the
job has started, and this does not block the window, so the REPL tabs work meanwhile. Then the tab shows one
REPL pane per rank, in rank order, in a grid with ceil(sqrt(N)) columns and cells of equal size. Each pane shows
its rank number in its top-right corner. Each rank's REPL runs in its own Julia process. The keys, paste and mouse
selection work in a rank pane as they do in a REPL pane, and the pane resizes with the window. Clicking a pane gives it the keyboard focus: its border is
bright, and the other panes have dim borders. Keys and paste go only to the focused rank.

If the ranks do not start, for example because the launcher is not found or the ranks do not connect within
60 seconds, the MPI tab shows the error and the error is also printed to standard error. The REPL tabs keep
working. When a rank's Julia exits, its pane shows the exit code, and says that restarting needs the whole MPI
job to restart; a rank pane has no Restart button. If a rank's connection closes without its exit report,
the error is shown in that rank's pane, and the other ranks keep working.

Closing an MPI tab ends its job, and no other tab's job. Closing the window ends every job. Either way, the
wrapper processes and the launcher of each job stop.

The launcher that starts the ranks, `MpiLauncher.jl`, can also be used on its own.

The following are not implemented yet: input broadcast to all ranks, and restarting or killing a single rank.

The window needs a display (on Linux, for example, an X server or Wayland session).

The window has a tab bar across its top, with one tab for each REPL, titled "Julia 1", "Julia 2" and so on
in the order they were opened. The MPI tabs are titled "MPI", "MPI 2", "MPI 3" and so on, in the order they
were opened. Clicking a tab shows its REPL, and the "+" button at the end of the bar opens
another REPL tab and shows it. Each tab has its own REPL, output, scrollback, selection and restart prompt.
A tab's close button, or a middle-click on the tab, closes it and ends its REPL; the tab to its right is then
shown, or the tab to its left if there is none. Closing the last tab closes the window, and so does closing
the window itself, which ends every REPL. Tabs keep running while they are hidden. Apart from the Select and
Zoom shortcuts of MPI tabs (see below), tabs have no keyboard shortcuts yet, so keys such as Ctrl+Shift+T still go
to the REPL as before.

Keyboard input goes to the REPL: text, Return,
Tab, arrows, Home, End, Backspace, Delete, PageUp, PageDown, function keys, and Ctrl and Alt
combinations. Ctrl+Shift+V pastes the clipboard. Pasted text uses bracketed paste when the REPL has
enabled it. Ctrl+D at an empty prompt ends the REPL. A prompt at the bottom of the pane then says how it
ended, such as "Julia exited with code 0" or "Julia was killed by signal 9 (SIGKILL)", and offers a
Restart button; pressing Return also restarts. Restarting starts a new REPL in the same pane, after a
separator line, and the earlier output stays above it. The output stays selectable and scrollable while
the prompt is shown, and other keys are ignored until the REPL restarts. Scrolling up with the mouse
wheel stops the view following new output; typing returns it to the bottom. An MPI rank's prompt says
"The command" in place of "Julia", since the rank's command need not be Julia, and a rank cannot be
restarted on its own.

In an MPI tab, the Select and Zoom shortcuts (default `F1` and `F2`, see Settings) act on a rank pane from the
keyboard. Press the shortcut, type the pane number, which is the number in the pane's label, and press Enter. The
pane's Select box or Zoom button then toggles, as a click on it does. The bar above the panes shows the prompt, such
as "Select pane: 12". Digits add to the number, and Backspace removes one. Escape, or the same shortcut again,
cancels. A number that names no pane, or no number at all, shows an error in the bar, and the prompt stays open so
that the number can be corrected. Any other key is refused with a message, and no key typed at the prompt reaches a
rank. Outside the prompt, a rank pane takes keys as usual. In a serial REPL tab, the shortcuts do nothing.

The Select box at the top right of each rank pane chooses the ranks that receive typed input and pastes. A click
on it adds the rank to the selection, or removes it when it is already selected; a selected rank's box shows a
cross. Any number of ranks may be selected. Input from a rank pane then goes to the selected ranks only: their
panes are the highlighted ones, and the panes that do not receive input are dimmed. With no rank selected, input
goes to every rank.
The Reset button in the bar above the panes, and the Reset shortcut (default `F3`), act on an MPI tab as follows.
While a rank is zoomed, Reset ends the zoom, and the selection stays as it is, including any change made while zoomed.
Otherwise Reset clears the selection, so that input goes to every rank again. The Reset button is enabled while a rank
is selected or zoomed. The Reset shortcut acts at once, with no pane number, and also cancels a pane-number entry in
progress; with nothing selected and no zoom, it does nothing.
While the selection is not all the ranks, the bar says which panes receive input, such as "Input goes to panes 1
and 3". While a rank is zoomed, input goes to that rank alone, and the bar says so; a change to the selection made
while zoomed takes effect when the zoom ends. A selected rank keeps its place in the selection when it ends or its
job is killed, and it receives input again after the job is restarted.

The Mode menu applies to the selected tab, and is disabled when that is a serial REPL tab or no tab is open. Each MPI
tab has its own mode, which is either "Separate panes", the default, with one pane for each rank as described above,
or "Combined output". The checked item shows the mode of the selected tab. In Combined output, the rank panes are
replaced by one pane, headed "Combined output, primary rank N", and typed input and pastes go to every rank, whatever
the selection and the zoom are; the bar says so. The rank panes are hidden, not closed: they keep receiving and keeping
their output, and they are shown again in Separate panes. The selection and the zoom are kept while the mode is
Combined output, and apply again when it returns to Separate panes.
The "Primary rank" item of the Mode menu opens a dialog with a rank number, 0 by default, and it shows the current
primary rank. A number that is not a whole number, or not a rank of the tab, is refused with a message, and the
primary rank stays as it was. Each MPI tab has its own primary rank.

The combined pane merges the output of all ranks into one stream, built from the lines that the ranks have completed:
the lines in their scrollback, and the lines still on their screens above the line that holds the cursor, so a short
output, such as one number printed by every rank, is shown at once. It shows every line of the primary rank, as the primary printed it, with no
label. A line that a rank printed and the primary did not is shown too, and it starts with a label in square brackets
that names the ranks that printed it, on an amber background so that it is not mistaken for program output. Lines are
compared by their text, ignoring colours and trailing spaces, so a line that every rank printed appears once, as the
primary's. Ranks that print the same differing line share one entry and one label, which lists the ranks as
`[3]`, `[1,2]` or `[1-3,5]`; runs of three or more consecutive ranks are written as a range. A rank that prints such a
line twice is listed in the first two entries for it. Entries are ordered by the time their lines were completed, so lines printed at about the same time can appear in
either order. Input that ends a line, such as Return or a paste with a line break, is a barrier: the lines that the
other ranks print after it are placed below the primary's first line that completes after it, which is the echo of the
command, even when a rank answers before the primary has echoed it. At equal times the primary's line comes first.
Until the primary's line arrives, the answers of the other ranks are at the end of the pane. The
comparison does not depend on order across ranks: when the primary later prints a line that other ranks printed
earlier, the labelled entries for that line are withdrawn and the primary's line takes its place, so a line that is
only a little late in the primary does not stay marked as different. A line that is still on a screen can be changed by the program, for example by redrawing a progress line, and the
pane shows the change in place of the earlier text; a line keeps its position when it later leaves the screen. Lines
that a rank wrote on the alternate screen, as a full-screen program does, are not merged. The line that holds the
cursor is not merged either, so a prompt is not compared; the primary's own such line, the prompt, and any rows below
it, are shown at the end of the pane with the cursor. The pane follows the end of
the output until it is scrolled up; Shift+PageUp, Shift+PageDown, Ctrl+Home and Ctrl+End scroll it, and a key sent to
the ranks returns it to the end. It wraps long lines to its width, and has no text selection, Select box or Zoom button.
Switching to Combined output builds the pane from the complete scrollback of every rank, a part of each pass of the
window at a time, so a large scrollback appears over a short time; changing the primary rank builds it again, and
Separate panes discards it. While the pane is shown, its size, in rows and columns, is applied to every rank; the ranks
keep that size until their own panes are shown again, which resize them to the panes' sizes.

Programs in the window can ask the terminal for its cursor position, its screen size or its device
attributes, and the window answers, so a program that waits for the reply does not stall. Those replies
are not typed input: they do not scroll the pane or clear a selection.

Dragging with the left mouse button selects text in the pane, and double-clicking or triple-clicking
selects a word or a line. The selection is highlighted and its text becomes the system primary selection,
so that middle-click pastes it elsewhere; a click clears the highlight, and a key press clears it too,
except the jump keys below, which scroll and keep the selection.
With a selection, Shift-clicking or Shift-dragging moves its active end, keeping the other end where it
was, so the selection can be extended in either direction. Selecting does not send anything to the REPL.

The pane keeps all the output of the session, with no line limit, so its memory use grows with the
amount of output. The scrollbar and page jumps treat the view as at most 140 rows, so a pane taller than that moves by 139
rows per page and has a smaller thumb than its height suggests. A scrollbar at the right of the pane shows where the view is in all of it. The thumb
is sized and placed by fraction of the whole output, so dragging it reaches any line, whatever the
length. A click on the track above or below the thumb moves the view by one page. Shift+PageUp and
Shift+PageDown also move the view by one page, which is one row less than the number visible. Ctrl+Home
goes to the top of the output, and Ctrl+End goes to the bottom and resumes following new output. These
four keys are handled by the window and are not sent to the REPL. Typing any other key returns the view
to the bottom, as before.

By default the window's pseudo-terminal has as many rows as the pane shows. A multi-line input taller
than the pane then scrolls off the top of the REPL's screen, and the lines that scroll off appear in the
pane twice when the input is edited. Setting the environment variable `MPIENSEMBLE_TALL_PTY_ROWS` to a
positive integer, for example

```
MPIENSEMBLE_TALL_PTY_ROWS=200 ensemble
```

gives the pseudo-terminal that many rows, or the pane's rows when there are more. The pane then shows a
viewport onto the REPL's screen and the output above it, so an input of up to that many lines can be
edited from its first line. The pane follows the cursor row when the cursor is above the end of the
output. Window resizes change only the columns, unless the pane is taller than the setting. The side
effect is that the REPL's `displaysize` reports the tall row count instead of the pane height, so
output is not truncated to the pane height, and programs that use the terminal height see the tall
count. An invalid value, such as `0` or `abc`, is an error when the window is opened.

## Compiled app

The app can also be compiled with [JuliaC](https://github.com/JuliaLang/JuliaC.jl), which avoids most of the start-up
time. From the root of this project, run:

```
sh scripts/build_app.sh
```

The script creates the directory `build/` in the project. It installs JuliaC in `build/juliac-env`, which is a Julia
environment of its own, and builds the app into `build/`. The executable is `build/ensemble`. It is a symbolic link to
`build/bin/ensemble`, so keep the link and the rest of `build/` together. The build takes a few minutes.

If `build/` already exists, the script asks whether to overwrite the existing executable. A `y` answer removes
everything in `build/` except `build/juliac-env`, and updates JuliaC in that environment to the latest versions before
the build. Any other answer stops the script, and `build/` is not changed.

The app runs `julia` found on `PATH` for its ranks and its serial Julia REPL tab, and the bundle does not include
one, so a `julia` must be on `PATH` when the app runs.

On a display, the compiled app was run with a 2-rank MPI tab using the default command, and with a serial Julia REPL
tab (`build/ensemble 0`). Each rank and the REPL showed a `julia>` prompt.

## Settings

The Settings menu has a "Shortcuts..." item, which sets the keys of three actions: Select (default `F1`), Zoom
(default `F2`) and Reset (default `F3`). Each action needs its own shortcut.

In the dialog, a shortcut is set by pressing it: click a field, or use Tab to move to it, and press the key
combination, for example `F2`, `Ctrl+A` or `Ctrl+Meta+B`. The first field has the focus when the dialog opens. A field
with the focus shows a highlighted border. Tab and Shift+Tab move between the fields and the other controls, and
Return, Enter and Escape keep their usual meanings. A press of a modifier key alone is ignored. Any other key that is
not a shortcut key, such as Backspace, Delete or a punctuation key, leaves the value unchanged and shows an error in the
dialog. The Reset button restores the value from the layer below the local one. Select, Zoom and Reset apply to MPI
tabs (see Usage), and take effect as soon as the dialog is closed with OK.

A shortcut is a key, with optional modifiers before it. The modifiers are any set of `Ctrl`, `Alt`, `Shift` and
`Meta`, each at most once, in any order, and `Control` is accepted for `Ctrl`. The key is `F1` to `F12`, a letter or
a digit. In a settings file, the parts may be joined by `+` or `-`, or a mixture of both, and names are not
case-sensitive: `Ctrl-Meta-b` is read as `Ctrl+Meta+B`. A shortcut is shown and stored in the canonical Qt form, with
the modifiers in the order `Ctrl`, `Alt`, `Shift`, `Meta`, joined by `+`, and the key in upper case. Two spellings of the
same shortcut count as one, so they cannot be used for two actions.

Settings have two layers. For each action, the value is the first of these that is set:

1. the local value, in the `[MPIEnsemble]` table of the `LocalPreferences.toml` of the local project (see below), as
   `shortcut_select`, `shortcut_zoom` or `shortcut_reset`;
2. the global value, in the `[shortcuts]` table, with keys `select`, `zoom` and `reset`, of `mpiensemble.toml` in the
   `config` directory of the first depot, which is `~/.julia/config/mpiensemble.toml` by default;
3. the built-in default.

```toml
[shortcuts]
select = "F5"
```

The global file applies to every instance of MPIEnsemble. A key in `[shortcuts]` that is not one of these three is an
error, and so is a `shortcut_*` key in the `[MPIEnsemble]` table of a local file that is not one of its three. Other
tables and keys in either file are kept when MPIEnsemble writes it. Comments are not kept: MPIEnsemble rewrites the
file, so a comment in it is lost when a setting is changed. An unreadable file, an invalid shortcut, or an unknown
key stops MPIEnsemble with a message that names the file and the key, and the window does not open. Writing is atomic:
the new text is written to a temporary file in the same directory, which then replaces the file.

The local project is the one that Julia would use for the directory the program runs from, unless a project is named
explicitly:

1. the project given with `--project`, or else the one named by the `JULIA_PROJECT` environment variable. A directory
   names the project in it. `--project` alone, or `@.`, means the project found from the current directory, as in
   rule 2;
2. otherwise the project found from the current directory: the first `Project.toml` or `JuliaProject.toml` in it or
   in one of its parent directories;
3. otherwise there is no local project.

The Shortcuts dialog shows the file that will be used, and which rule chose it. Local values are stored in the
`LocalPreferences.toml` in the directory of that project. Writing one does not change `Project.toml`, and a
`LocalPreferences.toml` left with no content is removed.

In the Shortcuts dialog, ticking "Store for this project only" stores the shortcut in the local project. Unticking the
box stores it globally, and removes the local value. Reset removes the local value, and the dialog then shows the
global value or the default. Without a local project, the box is disabled and the dialog says why.

With `ensemble`, the local project is chosen the same way: the shim sets neither `--project` nor `JULIA_PROJECT`, so the
project is the one found from the directory that `ensemble` runs in, and outside a project there is none.

## Appearance

The Settings menu has an "Appearance..." item, with two settings that take effect the next time a window is opened:

- "Maximise window by default" (default on): the window starts maximised. Its size when not maximised is the size
  below.
- "Default window size": the width and height of the window when it is not maximised, in characters of the pane's
  monospace font (default 123 by 33, which is about 960 by 600 pixels with DejaVu Sans Mono at 13 pixels). The fields
  are greyed out while "Maximise window by default" is ticked, but keep their values.

The window's size includes the menu bar and the tab bar, so the terminal in the panes has a few rows fewer than the
height.

Each setting can be stored for this project only, with its own "Store for this project only" box, as the shortcuts are.
The width and the height are always stored together. The global file has a table `[appearance]`, with keys
`maximise_window`, `window_width` and `window_height`:

```toml
[appearance]
maximise_window = false
window_width = 100
window_height = 30
```

The local values are the keys `appearance_maximise_window`, `appearance_window_width` and `appearance_window_height` in
the `[MPIEnsemble]` table of `LocalPreferences.toml`. As for shortcuts, the local value overrides the global one, and
an unknown key or an invalid value in either file stops MPIEnsemble with a message that names the file and the key.

## MPI builds

The package installs the MPI builds MPICH_jll, OpenMPI_jll, MPItrampoline_jll and MPIABI_jll, which are
the MPI binaries that the launcher can use on Linux. MPIPreferences.jl chooses which one is used, and the
default is MPICH_jll. Each of these packages provides its MPI only when it is the one MPIPreferences.jl
selects. To use another, run `MPIPreferences.use_jll_binary("OpenMPI_jll")` (or the name of another build)
and restart Julia. To use an MPI installed on the system, run `MPIPreferences.use_system_binary()` and restart
Julia; its launcher is `mpiexec` on the PATH unless another command is given with the `mpiexec` keyword.

## Wrapper

`src/wrapper/wrapper.py` is the per-rank process that runs the rank's command (by default, a Julia REPL) in a
pseudo-terminal and relays it over a Unix socket to the window. It runs with the Python interpreter provided by the
Python_jll package, which is Python 3.11 or later, so no system Python is needed. Installing this package
downloads that interpreter, which is about 54 MB. The wrapper uses only the Python standard library and runs
on Linux only. Its docstring gives the environment variables, the command line, the frame format and the shutdown and
failure behaviour. The window starts one wrapper per rank under `mpiexec`, through `MpiLauncher.jl`. Its tests are in
`test/wrapper` (Python unit tests) and `test/test_wrapper.jl` (which runs them, and a round trip from Julia).
Both use the same Python_jll interpreter, so `python3` on the PATH is not used.

## Tests

```
julia --project -e 'using Pkg; Pkg.test()'
```
