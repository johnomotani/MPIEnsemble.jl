"""
    MPIEnsemble

A window of per-rank terminal panes for interactive MPI work in Julia.
"""
module MPIEnsemble

export run_single_repl

include("RankSpec.jl")
using .RankSpec: parse_launch_arguments

include("Pty.jl")
include("KeyMap.jl")
include("VTParse.jl")
include("LineLog.jl")
include("OutputCompare.jl")
include("CombinedStream.jl")
include("PtyOutput.jl")
include("Settings.jl")
include("Resources.jl")
include("MpiLauncher.jl")
include("ReplSession.jl")
include("PaneModel.jl")
include("ReplPane.jl")
include("TabSet.jl")
include("CombinedPane.jl")
include("RankEntry.jl")
include("PaneLayout.jl")

# `tall_rows` must be `nothing` or a positive integer. Its value is returned unchanged.
function check_tall_rows(tall_rows)
    tall_rows === nothing && return nothing
    if !(tall_rows isa Integer) || tall_rows isa Bool || tall_rows < 1
        throw(ArgumentError("tall_rows must be nothing or a positive integer, got $(repr(tall_rows))"))
    end
    return Int(tall_rows)
end

# `rank_count` must be `nothing` or a positive integer. Its value is returned as an `Int`, or `nothing`.
function check_rank_count(rank_count)
    rank_count === nothing && return nothing
    if !(rank_count isa Integer) || rank_count isa Bool || rank_count < 1
        throw(ArgumentError("rank count must be a positive integer, got $(repr(rank_count))"))
    end
    return Int(rank_count)
end

# The start-up count: `nothing` asks the launch dialog, 0 opens a serial Julia REPL, and a positive integer
# opens an MPI tab with that many ranks. Its value is returned as an `Int`, or `nothing`.
function check_startup_count(rank_count)
    rank_count === nothing && return nothing
    if !(rank_count isa Integer) || rank_count isa Bool || rank_count < 0
        throw(ArgumentError("rank count must be a non-negative integer (0 for a serial Julia REPL), " *
            "got $(repr(rank_count))"))
    end
    return Int(rank_count)
end

# The start-up command: a vector of strings, which is empty for the default command. It is only given with an
# MPI start-up, so it is checked against the start-up count (see `check_startup_count`).
function check_startup_command(command, rank_count)
    command isa AbstractVector{<:AbstractString} ||
        throw(ArgumentError("the command must be a vector of strings, got $(repr(command))"))
    isempty(command) && return String[]
    (rank_count isa Integer && rank_count >= 1) ||
        throw(ArgumentError("a command needs an MPI start-up with a rank count of 1 or more, got rank count " *
            "$(repr(rank_count))"))
    return String[String(a) for a in command]
end

# Gui imports the functions above, so it is included after them. It is part of the package, so it is precompiled with
# the rest. QML creates its Qt application when it loads, so loading this package needs a display, or
# QT_QPA_PLATFORM=offscreen for headless use (see `Gui`).
include("Gui.jl")

using PrecompileTools: @compile_workload

# Runs the window session of `Gui.workload!` when the package is precompiled, so that the methods it calls are in the
# package image and do not compile at start-up. It opens a window and an MPI job, so precompiling needs a display.
# The workload cannot run without a display. We record whether it did run so the tests (especially CI tests) can
# check that the workload did run.
const fully_precompiled::Bool = @compile_workload Gui.workload!()

"""
    run_single_repl(; tall_rows = nothing, rank_count = nothing, command = String[]) -> Nothing

Open the window and block until it is closed. `rank_count` sets the window's only tab at start-up: `0` gives a
serial Julia REPL tab, a positive integer gives an MPI tab with that many ranks, and `nothing` (the default)
gives no tab and a launch dialog asks for the first tab. `command` is the command that the start-up MPI tab's
ranks run, as a vector of arguments with the executable first; empty (the default) runs the default command
(see `MpiLauncher.launch`). A command needs a positive `rank_count`. See `Gui.run_single_repl`, which does the work.
Opening a window needs a display. Arguments are checked before the window is opened, so invalid ones are reported
without a display.
"""
function run_single_repl(; tall_rows = nothing, rank_count = nothing, command = String[], kwargs...)
    tall = check_tall_rows(tall_rows)
    ranks = check_startup_count(rank_count)
    cmd = check_startup_command(command, ranks)
    return Gui.run_single_repl(; tall_rows = tall, rank_count = ranks,
        command = cmd, kwargs...)
end

# Environment variable that sets `tall_rows` for the single-REPL window.
const TALL_ROWS_ENV = "MPIENSEMBLE_TALL_PTY_ROWS"

# The `tall_rows` setting from `TALL_ROWS_ENV`, or `nothing` when it is not set. A set value must be
# a positive integer.
function tall_rows_from_env()
    haskey(ENV, TALL_ROWS_ENV) || return nothing
    value = ENV[TALL_ROWS_ENV]
    n = tryparse(Int, value)
    (n !== nothing && n >= 1) ||
        throw(ArgumentError("$TALL_ROWS_ENV must be a positive integer, got \"$value\""))
    return n
end

"""
    main(args = ARGS) -> Int

Run MPIEnsemble, which opens the window and blocks until it is closed.

The first argument, if any, is the rank count: `0` makes the window's only tab at start-up a serial Julia REPL, and
a positive integer `N` makes it an MPI tab with `N` ranks. Every argument after the rank count is the command that
each rank runs, with the executable first, as in `julia --project -m MPIEnsemble 4 julia --project -t2`. Each
argument is taken as it is given, with no splitting. Without a command, the ranks run the default command, which is
`julia` as found on the PATH (see `MpiLauncher.launch`). A command given with the rank count 0, or without a rank
count, is an error. Without an argument, the window has no tab until its launch dialog is answered: "Serial Julia
REPL" opens a REPL tab, and "MPI with N ranks" opens an MPI tab, which runs the command typed in the dialog's
command field, if any. Cancel closes the window. No MPI ranks are launched by this function itself.
The window's pseudo-terminal is sized to the pane unless the environment variable
`MPIENSEMBLE_TALL_PTY_ROWS` is set to a positive integer, which gives it that many rows or the pane's rows
if more; see `Gui.run_single_repl`.
Invalid arguments (a first argument that is not a non-negative integer, or a command without a positive rank
count) and an invalid environment variable are reported before any window opens: the message is printed to
`stderr` and the function returns `1`. Other errors are not caught. On Linux, when none of `DISPLAY`,
`WAYLAND_DISPLAY` or `QT_QPA_PLATFORM` is set, the same happens with a message about the display, because Qt
aborts the process without one.
A settings file that cannot be read, or holds an invalid shortcut, is reported on standard error, and the function
returns `1` before the window opens. See `Settings`.
Returns the process exit code: `0` after the window is closed, or `1` as described above.
"""
function main(args = ARGS)
    nranks, command, tall_rows = try
        (parse_launch_arguments(args)..., tall_rows_from_env())
    catch err
        err isa ArgumentError || rethrow()
        println(stderr, "MPIEnsemble: ", err.msg)
        return 1
    end
    if Sys.islinux() && !any(key -> !isempty(get(ENV, key, "")), ("DISPLAY", "WAYLAND_DISPLAY", "QT_QPA_PLATFORM"))
        println(stderr, "MPIEnsemble: no display: set DISPLAY (X11) or WAYLAND_DISPLAY (Wayland) to open the window")
        return 1
    end
    try
        Gui.run_single_repl(; tall_rows, rank_count = nranks, command)
    catch err
        err isa Settings.SettingsError || rethrow()
        println(stderr, "MPIEnsemble: ", err.msg)
        return 1
    end
    return 0
end

# Marks `main` as the entry point for `julia -m MPIEnsemble`. It must be a
# standalone statement: `(@main)(args) = ...` would define a second `main`.
@main

end # module MPIEnsemble
