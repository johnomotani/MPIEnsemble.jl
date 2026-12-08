# MPIEnsemble.jl

[![codecov](https://codecov.io/github/johnomotani/MPIEnsemble.jl/graph/badge.svg?token=0C9P9NW77H)](https://codecov.io/github/johnomotani/MPIEnsemble.jl)

A GUI utility to work interactively with MPI programs, mainly targeting Julia (although it
is possible to use with any program). If you prefer a terminal application, see the
excellent [tmpi](https://github.com/Azrael3000/tmpi) which inspired this app.

Can run multiple serial or MPI jobs in different tabs. MPI jobs can show the terminal
corresponding to each rank separately or condensed in various ways.

_[This package was mostly coded by AI agents (Claude Code), tested and reviewed by a
human.]_

## Installation

Install the package as an app, which creates an executable called `ensemble` in
`~/.julia/bin`. In your global julia environment, run:
```julia
pkg> app add MPIEnsemble
```
You probably want to put `~/.julia/bin` into your `PATH` (for example, in `~/.bashrc`):
```bash
export PATH="$HOME/.julia/bin:$PATH"
```

A simple workload is run during precompilation to reduce later start-up times. This will
pop up a window briefly during precompilation.

You can also install MPIEnsemble only into a particular project's environment. In that
case to start a session, replace `ensemble <args...>` with
```bash
julia --project -m MPIEnsemble <args...>
```

### Using to run non-Julia MPI programs

If you want to run non-Julia MPI programs with `ensemble`, you will probably not be
working under a Julia project. Use MPIPreferences in your global Julia environment to
select the appropriate MPI library and `mpiexec`. For example to use the system-installed
MPI:
```julia
using Pkg
Pkg.add("MPIPreferences")
using MPIPreferences
MPIPreferences.use_system_binary()
```
for other options see the documentation for [`MPIPreferences.use_system_binary()`](https://juliaparallel.org/MPI.jl/stable/reference/mpipreferences/#MPIPreferences.use_system_binary).
Running non-Julia MPI programs will probably work, but note that it has not been
extensively tested.

### Compiled app

An executable can be compiled with [JuliaC](https://github.com/JuliaLang/JuliaC.jl), which
further reduces the start-up time, although only modestly. Clone the package from github,
and then run the build script
```bash
git clone https://github.com/johnomotani/MPIEnsemble.jl
cd MPIEnsemble.jl
./scripts/build_app.sh
```
This will produce an executable `ensemble` in the `build/` subdirectory. For convenience,
add this executable to your `PATH`, one way would be to add a symbolic link in your local
`bin/` directory:
```bash
mkdir -p ~/bin && ln -s $PWD/build/ensemble ~/bin/
```
and make sure that `~/bin` is in your `PATH` (this directory is often auto-detected once
it exists, so if you only just added it try starting a new shell).

Using this method, if you update MPIEnsemble, you will have to re-build the executable.


## Usage

There are two kinds of tabs, serial and MPI. Serial tabs are included in case you want to
do post-processing or some other non-MPI tasks. MPI tabs launch multiple `julia` processes
using `mpiexec`. Which `mpiexec` is used is determined by the `MPIPreferences` settings in
the Julia project where `ensemble` was launched.

Running
```bash
ensemble
```
with no arguments will open a launcher pane where you can select which type of tab you
want to open first, and also give a command to use if you do not want the default `julia`,
for example `julia --project` or `julia +1.12 --project`. The version of `julia` that runs
under MPI does not have to be the same as the one that MPIEnsemble was installed into. The
commands should all behave as though you launched them with `mpiexec` in the directory
where `ensemble` is run (including environment variables, if this does not seem to be
happening please open an issue to report a bug).

As a shortcut, you can pass the number of MPI ranks to use in the first tab as the first
argument (with 0 for a serial tab), optionally followed by the command to use, e.g.
```bash
ensemble 4 julia --project -O3
```

When MPI programs error, they typically call `MPI.Abort()` to stop all ranks. When this
happens (or if one or more ranks exit, or if you use the `Kill MPI` button at the
top-right of the window), the pane will give you the option to restart a new instance
of the program you were running, while keeping the output from the run that ended
available in the panes.

### MPI tab modes

Several different modes are provided for MPI tabs. The default shows each MPI rank in a
separate pane, and is suggested for new users. Combined output mode combines all the MPI
ranks into a single pane, and group panel mode allows more complicated, customised
arrangements. If something goes wrong or is confusing in combined or group panel modes, it
is suggested to switch back to separate pane mode. The output from all ranks is stored
separately, so you can swich between modes without losing anything (they are different
views of the same state/information).

Change between them with the `Mode` menu. The default mode in which a new window or tab
will open can be configured in `Settings > Appearance...`.

### Separate pane mode

The default mode, where each pane corresponds to an individual MPI rank. Keyboard input is
normally sent to all ranks at once. You can select one or more ranks to receive input
(excluding all the others), using the check-boxes at the top-right of the panes, or zoom
in to a single rank (that pane is maximised, and input goes only to that rank) with the
magnifying glass icons in the top-right corners. Reset the views with the `Reset view`
button at the top-right of the window.

### Combined output mode

There is a single pane which represents all the MPI ranks. One rank (by default rank-0) is
designated as the 'primary', and is displayed in the pane. If other ranks have the same
output as the primary, or no output, then the primary's output is all that is shown. If
any ranks produce different output, that is also displayed, labelled by the ranks that
produced it.

### Group panes mode

Choose `Add group pane...` from the `Mode` menu and you can select a range of ranks
(comma-separated list of numbers `0,1,2`, or ranges `3-6`, or less than `<8`) to be
included in that pane, like a 'combined output' for a subset of ranks. You can create as
many 'group panes' as you like, and save the arrangement as a template from the
`Mode`menu.

## Rearranging panes

When there are multiple panes, in separate panes or group panes modes, you can use the
`Rearrange` menu to activate `Rearrange panes`, where you can drag panes to different
places or resize them. When you find an arrangement you like, save it as a layout
template.

## Keyboard shortcuts

Most buttons and menu items have a keyboard shortcut. These can be customized from
`Settings > Shortcuts...`. And set globally or per-Julia-project (local settings override
global ones).

## Appearance settings

Some properties, e.g. the initial size of the window and the font size, can be set in
`Settings > Appearance...`.


## Known issues

### Repeated display of lines in multi-line input

Due to the way history is handled, if a single input has too many lines then when moving
back in the input some lines may printed twice and overlay others, making it hard to edit
the input. If this happens try setting the environment variable
`MPIENSEMBLE_TALL_PTY_ROWS` to a large enough value, e.g.
```
MPIENSEMBLE_TALL_PTY_ROWS=200 ensemble
```

### Badly displayed full-screen terminal output

Some Julia programs display full-screen terminal output. When `MPIENSEMBLE_TALL_PTY_ROWS`
is set, in MPIEnsemble, the output from these programs may extend above the top of the
pane. Unsetting `MPIENSEMBLE_TALL_PTY_ROWS` might help in this case.

# Developer guidelines

This package is developed using AI agents with the help of
[beads](https://github.com/gastownhall/beads). Suggested workflow: use a fairly powerful
agent (e.g. Claude Sonnet) to create an 'epic' for development of a new feature, broken
down into a series of 'beads' (for manageable sub-tasks within the 'epic'); for each of
the 'beads' start a new cheap agent (e.g.  Claude Haiku) and ask it to work on the next
bead (start a new agent for each bead to avoid the context window becoming too full);
close each bead (or ask the agent to), and then the epic, once you are happy with them.
It might be more efficient (in agent tokens) to create PRs and write their descriptions
yourself. AI-written PR descriptions are acceptable, but please review them yourself and
edit for conciseness and clarity if necessary. AI-written commit messages are fine, and
need not be checked carefully. **Documentation (i.e. this README.md) should be written by
humans, not AI, and changes must be reviewed carefully before merging.**

It is useful to give the agents access to Github, especially to be able to push/pull
beads. This can be done by letting the agents use your ssh key, but that risks giving the
agent access to all repositories you have access to. It is recommended instead to set up a
[fine-grained personal access token](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens#fine-grained-personal-access-tokens),
which can be set up to allow access only to a specific repository, and let the agent use
that. Fine grained personal access tokens can be set up from the settings page here:
https://github.com/settings/credentials. (Remember to set a reasonably long, or infinite,
expiry date on the token for convenience!)
