# Starts one wrapper process per MPI rank under the MPI launcher and connects to each over a Unix
# socket. The frame format is the one documented in src/wrapper/wrapper.py, and it is encoded and
# decoded only in this file. Nothing here uses QML, so the launcher runs without a display.
module MpiLauncher

import MPIPreferences
import TOML
import Python_jll
import MPICH_jll
import OpenMPI_jll
import MPItrampoline_jll
import MPIABI_jll
using Sockets: listen, accept
import ..Settings: select_local_project, project_flag
import ..Resources

export Frame, Job, RankConnection, FrameDecoder, encode_frame, decode!, launch, shutdown!, kill!,
    take_frame!, is_closing, send_input!, send_resize!, send_interrupt!, exit_status, mpiexec_command, python_executable

const T_DATA = 0x01
const T_RESIZE = 0x02
const T_SIGNAL = 0x03
const T_HELLO = 0x04
const T_EXIT = 0x05
const KNOWN_TYPES = (T_DATA, T_RESIZE, T_SIGNAL, T_HELLO, T_EXIT)

const SIG_INTERRUPT = 0x02
const FRAME_HEADER_LENGTH = 5
const MAX_PAYLOAD = 1 << 24
const HELLO_LENGTH = 12
const EXIT_LENGTH = 8

# The socket path must be shorter than this many bytes, as the wrapper's socket address holds about 100.
const SOCKET_PATH_LIMIT = 100
const SOCKET_NAME = "ranks.sock"
const MIN_PYTHON = (3, 11)
const RANK_TERM = "xterm-256color"
# The separator between the entries of JULIA_LOAD_PATH.
const LOAD_PATH_SEPARATOR = Sys.iswindows() ? ";" : ":"
const RANK_FRAME_BUFFER = 256

# The JLL binaries of MPIPreferences that provide mpiexec on Linux. MicrosoftMPI_jll is Windows only.
const JLL_BINARIES = ("MPICH_jll", "OpenMPI_jll", "MPItrampoline_jll", "MPIABI_jll")

# LD_LIBRARY_PATH of this process when the package was loaded, or nothing when it was unset. Libraries that are
# loaded later, such as the Qt JLLs of the GUI, prepend their directories to LD_LIBRARY_PATH, and a rank must not
# load one of those libraries in place of the MPI library of its own environment.
const STARTUP_LD_LIBRARY_PATH = Ref{Union{Nothing, String}}(nothing)

function __init__()
    startup = startup_environment()
    STARTUP_LD_LIBRARY_PATH[] = startup === nothing ? get(ENV, "LD_LIBRARY_PATH", nothing) :
        get(startup, "LD_LIBRARY_PATH", nothing)
    restore_python_home!(startup)
    return nothing
end

# errno values on Linux.
const ESRCH = 3

"""
    Frame(type, payload)

One message between the parent and a wrapper. `type` is one of the frame types `T_DATA`, `T_RESIZE`,
`T_SIGNAL`, `T_HELLO` and `T_EXIT`, and `payload` holds its bytes.
"""
struct Frame
    type::UInt8
    payload::Vector{UInt8}
end

function check_type(type::Integer)
    type in KNOWN_TYPES || throw(ArgumentError("unknown frame type $type"))
    return nothing
end

"""
    encode_frame(type, payload = UInt8[]) -> Vector{UInt8}

The bytes of one frame: the type as one byte, the length of the payload as a 4-byte big-endian integer,
and then the payload. Throws `ArgumentError` for an unknown type or a payload longer than `MAX_PAYLOAD`.
"""
function encode_frame(type::Integer, payload::AbstractVector{UInt8} = UInt8[])
    check_type(type)
    n = length(payload)
    n <= MAX_PAYLOAD || throw(ArgumentError("payload of $n bytes is over the limit of $MAX_PAYLOAD"))
    io = IOBuffer()
    write(io, UInt8(type), hton(UInt32(n)), payload)
    return take!(io)
end

"""
    FrameDecoder()

Splits a byte stream into frames. Pass each chunk of bytes to `decode!`, which returns the frames that the
bytes complete. A frame may be split across any number of chunks.
"""
mutable struct FrameDecoder
    buffer::Vector{UInt8}
end

FrameDecoder() = FrameDecoder(UInt8[])

"""
    decode!(decoder, bytes) -> Vector{Frame}

Append `bytes` to the stream and return the complete frames it now holds, in order. Throws an error when a
frame header has an unknown type or a length over `MAX_PAYLOAD`. The header is checked as soon as it has
arrived, so a bad length is reported without waiting for the payload.
"""
function decode!(decoder::FrameDecoder, bytes::AbstractVector{UInt8})
    buffer = decoder.buffer
    append!(buffer, bytes)
    frames = Frame[]
    pos = 1
    while length(buffer) - pos + 1 >= FRAME_HEADER_LENGTH
        type = buffer[pos]
        type in KNOWN_TYPES || error("unknown frame type $type")
        n = (Int(buffer[pos + 1]) << 24) | (Int(buffer[pos + 2]) << 16) |
            (Int(buffer[pos + 3]) << 8) | Int(buffer[pos + 4])
        n <= MAX_PAYLOAD || error("frame of type $type has a payload of $n bytes, over the limit of $MAX_PAYLOAD")
        last = pos + FRAME_HEADER_LENGTH + n - 1
        last <= length(buffer) || break
        push!(frames, Frame(type, buffer[(pos + FRAME_HEADER_LENGTH):last]))
        pos = last + 1
    end
    deleteat!(buffer, 1:(pos - 1))
    return frames
end

"""
    resize_payload(rows, cols) -> Vector{UInt8}

The payload of a RESIZE frame: the rows, then the columns, as unsigned 16-bit big-endian integers. Both must
be from 1 to 65535.
"""
function resize_payload(rows::Integer, cols::Integer)
    for (name, value) in (("rows", rows), ("columns", cols))
        1 <= value <= typemax(UInt16) || throw(ArgumentError("$name must be from 1 to $(typemax(UInt16)), got $value"))
    end
    io = IOBuffer()
    write(io, hton(UInt16(rows)), hton(UInt16(cols)))
    return take!(io)
end

"""
    parse_hello(payload) -> (rank, size, pid)

Read the payload of a HELLO frame: the rank, the number of ranks and the process id of the wrapper, as
unsigned 32-bit big-endian integers.
"""
function parse_hello(payload::AbstractVector{UInt8})
    length(payload) == HELLO_LENGTH || error("HELLO payload must be $HELLO_LENGTH bytes, got $(length(payload))")
    io = IOBuffer(payload)
    rank = Int(ntoh(read(io, UInt32)))
    size = Int(ntoh(read(io, UInt32)))
    pid = Int(ntoh(read(io, UInt32)))
    return (rank, size, pid)
end

"""
    exit_status(frame) -> (code, signal)

Read the payload of an EXIT frame: the exit code, then the terminating signal, as signed 32-bit big-endian
integers. The signal is 0 unless julia was killed by a signal, in which case the code is 0.
"""
function exit_status(frame::Frame)
    frame.type == T_EXIT || throw(ArgumentError("frame of type $(frame.type) is not an EXIT frame"))
    length(frame.payload) == EXIT_LENGTH || error("EXIT payload must be $EXIT_LENGTH bytes, got $(length(frame.payload))")
    io = IOBuffer(frame.payload)
    code = Int(ntoh(read(io, Int32)))
    signal = Int(ntoh(read(io, Int32)))
    return (code, signal)
end

"""
    mpiexec_from_preference(value) -> Cmd

The launcher given by the `mpiexec` preference of the system MPI, which is a command name or path, or a
list of its words (MPIPreferences stores a `Cmd` as a list). Throws when the preference is not set.
"""
function mpiexec_from_preference(value)
    value === nothing && error("the mpiexec preference is not set for the system MPI; set it with " *
        "MPIPreferences.use_system_binary(mpiexec = ...)")
    words = value isa AbstractString ? [String(value)] : String.(collect(value))
    isempty(words) && error("the mpiexec preference is an empty list")
    return Cmd(words)
end

"""
    mpiexec_command(binary = MPIPreferences.binary) -> Cmd

The MPI launcher for `binary`, which is the value of `MPIPreferences.binary`.

For `"system"`, the launcher is the `mpiexec` preference. For a JLL binary, the launcher is the `mpiexec()` of
that JLL, which is one of `JLL_BINARIES`. The JLL is a dependency of this package, so it is loaded from the
package's own manifest, whatever the active project is. Any other value throws an error.

This reads the MPIPreferences of the environment that loaded this package. `launch` uses the MPIPreferences of the
ranks' project instead (see `project_mpiexec`), and this only when that project sets none.
"""
function mpiexec_command(binary::AbstractString = MPIPreferences.binary)
    binary == "system" && return system_mpiexec()
    binary in JLL_BINARIES || error("MPIPreferences.binary is \"$binary\", which is neither \"system\" nor " *
        "a JLL binary supported on Linux (" * join(JLL_BINARIES, ", ") * ")")
    return jll_mpiexec(binary)
end

function system_mpiexec()
    isdefined(MPIPreferences, :System) || error("MPIPreferences.binary is \"system\", but MPIPreferences " *
        "did not load its system settings; restart Julia after changing the preferences")
    system = getfield(MPIPreferences, :System)
    return mpiexec_from_preference(getfield(system, :mpiexec_path))
end

# The MPI JLL module with the name `name`, one of JLL_BINARIES. The JLLs are imported with the package, so a compiled
# app built with JuliaC contains them.
function mpi_jll(name::AbstractString)
    jlls = (MPICH_jll, OpenMPI_jll, MPItrampoline_jll, MPIABI_jll)
    i = findfirst(==(name), JLL_BINARIES)
    i === nothing && error("$name is not one of the JLL binaries $(JLL_BINARIES)")
    return jlls[i]
end

# Return the mpiexec() of the named JLL.
function jll_mpiexec(name::AbstractString)
    jll = mpi_jll(name)
    isdefined(jll, :mpiexec) || error("$name does not provide mpiexec for MPIPreferences.binary = " *
        "\"$(MPIPreferences.binary)\"; a JLL provides its MPI only when MPIPreferences.binary names it, so set " *
        "MPIPreferences.binary to \"$name\" to use it")
    cmd = getfield(jll, :mpiexec)()
    cmd isa Cmd || error("$name.mpiexec() returned a $(typeof(cmd)), not a Cmd")
    return cmd
end

# Fails unless the launcher's program exists and can be run.
function check_launcher(launcher::Cmd)
    program = first(launcher.exec)
    found = occursin('/', program) ? (isfile(program) && Sys.isexecutable(program)) : Sys.which(program) !== nothing
    found || error("the MPI launcher \"$program\" was not found or is not executable")
    return nothing
end

"""
    python_executable() -> String

The path of the Python interpreter from Python_jll, which runs wrapper.py in each rank. It is the program of
the command that `Python_jll.python()` returns. That command also sets LD_LIBRARY_PATH, which the interpreter
does not need, as it finds its library from its own location; so only the program is used.

Throws an error if the executable is missing.
"""
function python_executable()
    python = Python_jll.python()
    return String(first(python.exec))
end

# Python_jll's initialisation sets PYTHONHOME to its own directory in the process environment. The julia and MPI
# processes started later must not inherit that, so the variable is set back to its start-up value, or removed if the
# process started without one. Without a start-up environment (see `startup_environment`), it is removed.
function restore_python_home!(startup::Union{Nothing, AbstractDict})
    get(ENV, "PYTHONHOME", nothing) == Python_jll.artifact_dir || return nothing
    original = startup === nothing ? nothing : get(startup, "PYTHONHOME", nothing)
    if original === nothing
        delete!(ENV, "PYTHONHOME")
    else
        ENV["PYTHONHOME"] = original
    end
    return nothing
end

# The environment that the process started with, as a dictionary, read from /proc/self/environ. It is `nothing` where
# that file does not exist. Initialisers of packages loaded with this one change ENV, so it is read from the file.
function startup_environment()
    path = "/proc/self/environ"
    isfile(path) || return nothing
    env = Dict{String, String}()
    for entry in split(read(path, String), '\0'; keepempty = false)
        key, value = split(entry, '='; limit = 2)
        env[String(key)] = String(value)
    end
    return env
end

# Checks that `python` is an executable that runs Python 3.11 or later, and returns it. The check runs the
# interpreter that the ranks will run.
function check_python(python::AbstractString)
    (isfile(python) && Sys.isexecutable(python)) ||
        error("the Python interpreter \"$python\" was not found or is not executable")
    parts = split(readchomp(`$python -c "import sys; print(sys.version_info[0], sys.version_info[1])"`))
    version = parse.(Int, parts)
    (version[1], version[2]) >= MIN_PYTHON || error("wrapper.py needs Python $(join(MIN_PYTHON, ".")) or " *
        "later, but \"$python\" is Python $(join(version, "."))")
    return String(python)
end

# A new directory for the socket, made under XDG_RUNTIME_DIR, and the socket path in it.
function socket_directory()
    runtime = get(ENV, "XDG_RUNTIME_DIR", "")
    isempty(runtime) && error("XDG_RUNTIME_DIR is not set, so there is no directory for the MPI socket; " *
        "it is set by a login session")
    isdir(runtime) || error("XDG_RUNTIME_DIR is \"$runtime\", which is not a directory")
    directory = mktempdir(runtime; prefix = "mpiensemble-", cleanup = false)
    path = joinpath(directory, SOCKET_NAME)
    if ncodeunits(path) >= SOCKET_PATH_LIMIT
        rm(directory; recursive = true, force = true)
        error("the socket path \"$path\" is $(ncodeunits(path)) bytes, but must be shorter than $SOCKET_PATH_LIMIT; " *
            "use a shorter XDG_RUNTIME_DIR")
    end
    return directory, path
end

"""
    RankConnection

The connection to one rank's wrapper. `rank` and `pid` come from the wrapper's HELLO frame. Its DATA and
EXIT frames are read with `take_frame!`, and its input is written with `send_input!`, `send_resize!` and
`send_interrupt!`.
"""
mutable struct RankConnection
    const rank::Int
    const pid::Int
    const socket::IO
    const frames::Channel{Frame}
    const write_lock::ReentrantLock
    closing::Bool
end

"""
    Job

The running launcher and its connections. `ranks` holds one `RankConnection` per rank, in rank order.
`process` is the launcher, and `directory` holds the socket, which is removed by `shutdown!`.
"""
struct Job
    ranks::Vector{RankConnection}
    process::Base.Process
    directory::String
end

"""
    take_frame!(conn) -> Frame

Wait for the next DATA or EXIT frame from the rank. Throws the error that ended the connection if the
wrapper's socket closed without an EXIT frame. After an EXIT frame has been taken, or once the connection is
closing (see `is_closing`) and its frames are used up, the connection gives no more frames, and this throws
an `InvalidStateException`.
"""
take_frame!(conn::RankConnection) = take!(conn.frames)

"""
    is_closing(conn) -> Bool

Whether the connection was closed by the launcher, by `shutdown!` or `kill!`. The socket's end of stream is
then expected, and it is not an error.
"""
is_closing(conn::RankConnection) = conn.closing

function send_frame!(conn::RankConnection, type::UInt8, payload::AbstractVector{UInt8})
    bytes = encode_frame(type, payload)
    lock(conn.write_lock) do
        write(conn.socket, bytes)
    end
    return nothing
end

"""
    send_input!(conn, bytes)

Send `bytes` to the rank's terminal as DATA frames, split into frames of at most `MAX_PAYLOAD` bytes.
"""
function send_input!(conn::RankConnection, bytes::AbstractVector{UInt8})
    for range in Iterators.partition(eachindex(bytes), MAX_PAYLOAD)
        send_frame!(conn, T_DATA, bytes[range])
    end
    return nothing
end

"""
    send_resize!(conn, rows, cols)

Set the size of the rank's terminal, in characters.
"""
send_resize!(conn::RankConnection, rows::Integer, cols::Integer) =
    send_frame!(conn, T_RESIZE, resize_payload(rows, cols))

"""
    send_interrupt!(conn)

Send an interrupt (SIGINT) to the rank's julia, as Ctrl+C in its terminal.
"""
send_interrupt!(conn::RankConnection) = send_frame!(conn, T_SIGNAL, UInt8[SIG_INTERRUPT])

# Stop the launcher and everything in its process group. Its process group is its own, from `setsid`.
function kill_process_group!(process::Base.Process)
    if !process_exited(process)
        pgid = getpid(process)
        ret = ccall(:kill, Cint, (Cint, Cint), -pgid, Cint(9))
        if ret != 0
            errno = Base.Libc.errno()
            errno == ESRCH || error("cannot kill process group $pgid: " * Base.Libc.strerror(errno))
        end
    end
    wait(process)
    return nothing
end

# Describes how the launcher ended, for error messages.
function describe_process(process::Base.Process)
    process.termsignal == 0 && return "status $(process.exitcode)"
    return "signal $(process.termsignal)"
end

# Accept connections on `server` and send each to `events` as (:connection, socket), until the server closes.
function accept_connections(server, events::Channel)
    try
        while true
            socket = accept(server)
            put!(events, (:connection, socket))
        end
    catch e
        isopen(server) && isopen(events) && put!(events, (:failure, e))
    end
    return nothing
end

# Read the HELLO frame of one connection and send (:hello, socket, rank, size, pid, decoder) to `events`.
# The decoder is returned with the socket, so that the rank's reader continues from the same stream.
function read_hello(socket::IO, events::Channel)
    decoder = FrameDecoder()
    try
        while true
            bytes = readavailable(socket)
            isempty(bytes) && error("a wrapper closed its connection before sending HELLO")
            frames = decode!(decoder, bytes)
            isempty(frames) && continue
            if length(frames) != 1 || frames[1].type != T_HELLO
                error("the first frame from a wrapper must be HELLO, and HELLO must be the only frame before RESIZE")
            end
            rank, size, pid = parse_hello(frames[1].payload)
            put!(events, (:hello, socket, rank, size, pid, decoder))
            return nothing
        end
    catch e
        isopen(events) && put!(events, (:failure, e))
    end
    return nothing
end

# Read the frames of one rank into its channel until its EXIT frame. Closing the socket without an EXIT
# frame closes the channel with an error, which `take_frame!` throws, unless the connection is closing, in
# which case the channel is closed without an error.
function read_frames(conn::RankConnection, decoder::FrameDecoder)
    try
        while true
            bytes = readavailable(conn.socket)
            if isempty(bytes)
                conn.closing || close(conn.frames, ErrorException("the wrapper for rank $(conn.rank) " *
                    "(pid $(conn.pid)) closed its socket without an EXIT frame"))
                isopen(conn.frames) && close(conn.frames)
                return nothing
            end
            for frame in decode!(decoder, bytes)
                frame.type in (T_DATA, T_EXIT) ||
                    error("unexpected frame of type $(frame.type) from the wrapper for rank $(conn.rank)")
                frame.type == T_EXIT && exit_status(frame)
                put!(conn.frames, frame)
                if frame.type == T_EXIT
                    close(conn.frames)
                    return nothing
                end
            end
        end
    catch e
        # Reading a socket that the launcher closed fails; that ends the reader without an error. Any other
        # failure is passed on.
        if conn.closing
            isopen(conn.frames) && close(conn.frames)
        elseif isopen(conn.frames)
            close(conn.frames, e)
        end
    end
    return nothing
end

# Wait for `nranks` HELLO frames on `server`, while `process` runs. Returns the connections in rank order.
# Every socket accepted is closed if this fails.
function connect_ranks(server, process::Base.Process, nranks::Integer, timeout::Real, resize::Vector{UInt8})
    events = Channel{Any}(Inf)
    accepted = IO[]
    hellos = Dict{Int, Tuple{IO, Int, FrameDecoder}}()
    accepter = @async accept_connections(server, events)
    exit_watch = @async begin
        wait(process)
        isopen(events) && put!(events, (:exited, nothing))
    end
    timer = Timer(timeout) do _
        isopen(events) && put!(events, (:timeout, nothing))
    end
    try
        while length(hellos) < nranks
            event = take!(events)
            kind = event[1]
            if kind === :connection
                push!(accepted, event[2])
                @async read_hello(event[2], events)
            elseif kind === :hello
                _, socket, rank, size, pid, decoder = event
                size == nranks || error("rank $rank reports a job of $size ranks, but $nranks were launched")
                0 <= rank < nranks || error("a wrapper reports rank $rank, outside 0 to $(nranks - 1)")
                haskey(hellos, rank) && error("two wrappers report rank $rank")
                hellos[rank] = (socket, pid, decoder)
            elseif kind === :exited
                error("mpiexec ($(describe_process(process))) exited before all $nranks ranks connected; " *
                    "$(length(hellos)) connected")
            elseif kind === :timeout
                error("only $(length(hellos)) of $nranks ranks connected within $timeout s")
            else
                throw(event[2])
            end
        end
    catch
        for socket in accepted
            isopen(socket) && close(socket)
        end
        rethrow()
    finally
        close(timer)
        close(server)
        close(events)
    end
    connections = RankConnection[]
    for rank in 0:(nranks - 1)
        socket, pid, decoder = hellos[rank]
        conn = RankConnection(rank, pid, socket, Channel{Frame}(RANK_FRAME_BUFFER), ReentrantLock(), false)
        send_frame!(conn, T_RESIZE, resize)
        @async read_frames(conn, decoder)
        push!(connections, conn)
    end
    return connections
end

"""
    kill!(job)

Stop the job at once, without waiting for its ranks to exit. The launcher's process group is killed with
SIGKILL, which stops the launcher and the wrappers, and every process that stayed in that group. Each
connection is marked as closing first, so its reader ends without an error. Output already received is still
returned by `take_frame!`. The socket directory is removed. Calling this on a job whose launcher has already
exited only closes the connections and removes the directory.
"""
function kill!(job::Job)
    for conn in job.ranks
        conn.closing = true
    end
    kill_process_group!(job.process)
    for conn in job.ranks
        isopen(conn.socket) && close(conn.socket)
    end
    rm(job.directory; recursive = true, force = true)
    return nothing
end

"""
    app_load_path_entries() -> Vector{String}

The entries that a Pkg app's shim puts in JULIA_LOAD_PATH: the app's environment, `environments/apps/MPIEnsemble`
in the first depot, for an app installed with `pkg> app add`, and the package's own directory for an app
installed with `pkg> app develop`. The shim does not record the JULIA_LOAD_PATH that it replaces, so these
entries are the only ones that are known to come from the shim.
"""
function app_load_path_entries()
    name = string(nameof(parentmodule(@__MODULE__)))
    return String[joinpath(first(DEPOT_PATH), "environments", "apps", name), pkgdir(parentmodule(@__MODULE__))]
end

# A path in a form in which two spellings of one directory are equal: normalised, without a trailing separator
# (`pkg> app develop` writes the package directory with one).
function canonical_entry(path::AbstractString)
    normalised = normpath(path)
    stripped = rstrip(normalised, Sys.iswindows() ? ['/', '\\'] : ['/'])
    return isempty(stripped) ? normalised : String(stripped)
end

"""
    rank_load_path(inherited, shim_entries) -> Union{String, Nothing}

The JULIA_LOAD_PATH that the ranks get, from `inherited`, the value of JULIA_LOAD_PATH in this process, which is
`nothing` when it is not set. The entries in `shim_entries` (see `app_load_path_entries`) are removed from it, and
the other entries are kept in their order, so a value set by the user is returned unchanged. The result is
`nothing` when no entries are left, which means the ranks get no JULIA_LOAD_PATH and Julia's default applies.
An empty `inherited` gives the empty string.

An entry that the user sets to one of `shim_entries` is removed as well, since it cannot be told apart from the
shim's entry. Entries are compared as normalised paths without a trailing separator.
"""
function rank_load_path(inherited::Union{Nothing, AbstractString}, shim_entries)
    inherited === nothing && return nothing
    isempty(inherited) && return String(inherited)
    shim = Set(canonical_entry.(shim_entries))
    kept = [entry for entry in split(inherited, LOAD_PATH_SEPARATOR) if !(canonical_entry(entry) in shim)]
    isempty(kept) && return nothing
    return join(kept, LOAD_PATH_SEPARATOR)
end

"""
    rank_project(flag, env_project, cwd) -> Union{String, Nothing}

The JULIA_PROJECT that the ranks get, for ranks that start in `cwd`. `flag` is the `--project` argument of this process
and `env_project` the value of JULIA_PROJECT in it; each is `nothing` when not given. The project is chosen as the
local settings choose theirs (see `Settings.select_local_project`): the project given by `flag`, else by `env_project`,
else the project that Julia finds from `cwd`. The result is the path of that project's Project.toml, or `nothing` when
there is no project, in which case the ranks get no JULIA_PROJECT and Julia's default applies.

A named environment given explicitly, such as `@v1.10`, is returned as it is, because Julia expands it in each rank.

Throws an `ArgumentError` when a project given explicitly cannot be used, or when the chosen Project.toml cannot be
parsed as TOML. Nothing falls back silently to another project.
"""
function rank_project(flag, env_project, cwd::AbstractString)
    given = if flag !== nothing && !isempty(flag)
        String(flag)
    elseif env_project !== nothing && !isempty(env_project)
        String(env_project)
    else
        nothing
    end
    if given !== nothing && startswith(given, "@") && given != "@." && given != "@"
        return given
    end
    selection = select_local_project(; flag, env_project, cwd)
    if selection.file === nothing
        given === nothing || throw(ArgumentError("the ranks cannot use the project chosen by the explicit setting: " *
            selection.rule))
        return nothing
    end
    try
        TOML.parsefile(selection.file)
    catch err
        throw(ArgumentError("the ranks cannot use the project $(selection.file), which is not valid TOML: " *
            sprint(showerror, err)))
    end
    return selection.file
end

# The entries of `load_path`, the JULIA_LOAD_PATH of the ranks (`nothing` when they get none), as Julia splits them: an
# empty entry between separators stands for the default load path, and an empty value is an empty load path.
function load_path_entries(load_path::Union{Nothing, AbstractString})
    default = ["@", "@v#.#", "@stdlib"]
    load_path === nothing && return default
    isempty(load_path) && return String[]
    entries = String[]
    for entry in split(load_path, LOAD_PATH_SEPARATOR; keepempty = true)
        isempty(entry) ? append!(entries, default) : push!(entries, String(entry))
    end
    return entries
end

# The project file of a load path environment `path`, which is a directory with a project file or the file itself, or
# `nothing`.
function environment_project_file(path::AbstractString)
    if isdir(path)
        for name in Base.project_names
            file = joinpath(path, name)
            isfile(file) && return file
        end
        return nothing
    end
    return isfile(path) ? String(path) : nothing
end

# The project files of the load path of the ranks, in the order of the load path, for ranks that start in `cwd`. `project`
# is their JULIA_PROJECT, which stands for the entry "@". Without one, "@" is the default environment, as in Julia. The
# standard libraries have no preferences. Entries that name no project file are left out.
function preference_projects(project::Union{Nothing, AbstractString}, load_path::Union{Nothing, AbstractString},
        cwd::AbstractString)
    files = String[]
    for entry in load_path_entries(load_path)
        file = if entry == "@"
            project === nothing ? Base.load_path_expand("@v#.#") :
                startswith(project, "@") ? Base.load_path_expand(project) : environment_project_file(project)
        elseif entry == "@."
            Base.current_project(cwd)
        elseif entry == "@stdlib"
            nothing
        elseif startswith(entry, "@")
            Base.load_path_expand(entry)
        else
            environment_project_file(abspath(cwd, expanduser(entry)))
        end
        file isa AbstractString && isfile(file) && push!(files, String(file))
    end
    return unique(files)
end

# The `[MPIPreferences]` table that the environment of `project_file` sets, as pairs of a key and the file that sets
# it, in the order of Preferences.jl: the `[preferences.MPIPreferences]` table of the Project.toml, then the
# JuliaLocalPreferences.toml next to it, or if there is none the LocalPreferences.toml.
function environment_mpi_preferences(project_file::AbstractString)
    sources = Pair{String, Dict{String, Any}}[]
    function add_table!(file, path...)
        data = try
            TOML.parsefile(file)
        catch err
            throw(ArgumentError("the MPIPreferences of the ranks' project cannot be read: $file is not valid " *
                "TOML: " * sprint(showerror, err)))
        end
        for key in (path..., "MPIPreferences")
            data isa Dict || throw(ArgumentError("$file: the preferences must be a table, not a $(typeof(data))"))
            haskey(data, key) || return nothing
            data = data[key]
        end
        data isa Dict || throw(ArgumentError("$file: MPIPreferences must be a table, not a $(typeof(data))"))
        push!(sources, file => Dict{String, Any}(data))
        return nothing
    end
    add_table!(project_file, "preferences")
    for name in Base.preferences_names
        file = joinpath(dirname(project_file), name)
        if isfile(file)
            add_table!(file)
            break
        end
    end
    return sources
end

# Merges the tables in `sources`, which are in order from the lowest precedence to the highest, as Preferences.jl does:
# a later table's keys replace the earlier ones, and the keys it lists in `__clear__` are removed first. Returns the
# merged table and the file that set each of its keys.
function merge_mpi_preferences(sources)
    merged = Dict{String, Any}()
    origin = Dict{String, String}()
    for (file, table) in sources
        clear = get(table, "__clear__", nothing)
        if clear !== nothing
            clear isa AbstractVector && all(k -> k isa AbstractString, clear) ||
                throw(ArgumentError("$file: __clear__ in MPIPreferences must be a list of strings"))
            for key in clear
                delete!(merged, key)
                delete!(origin, key)
            end
        end
        for (key, value) in table
            key == "__clear__" && continue
            merged[key] = value
            origin[key] = file
        end
    end
    return merged, origin
end

# The launcher that the merged MPIPreferences table `prefs` selects, interpreted as MPIPreferences does when it loads:
# `binary` defaults to the default binary of MPIPreferences, and the `mpiexec` of a system binary has no default
# here, since `MPIPreferences.use_system_binary` stores its default "mpiexec" in the file.
function mpiexec_from_table(prefs::Dict{String, Any}, origin::Dict{String, String})
    from(key) = get(origin, key, "(unknown)")
    format = get(prefs, "_format", "1.0")
    ok = format isa AbstractString && (v = tryparse(VersionNumber, format); v !== nothing && v <= v"1.1")
    ok || throw(ArgumentError("$(from("_format")): MPIPreferences _format is $(repr(format)), which is not " *
        "supported (1.0 and 1.1 are)"))
    binary = get(prefs, "binary", Sys.iswindows() ? "MicrosoftMPI_jll" : "MPICH_jll")
    binary isa AbstractString || throw(ArgumentError("$(from("binary")): MPIPreferences binary must be a " *
        "string, not a $(typeof(binary))"))
    if binary == "system"
        value = get(prefs, "mpiexec", nothing)
        if value !== nothing && !(value isa AbstractString || value isa AbstractVector && all(w -> w isa AbstractString, value))
            throw(ArgumentError("$(from("mpiexec")): MPIPreferences mpiexec must be a string or a list of " *
                "strings, not a $(typeof(value))"))
        end
        try
            return mpiexec_from_preference(value)
        catch err
            err isa ErrorException || rethrow()
            throw(ArgumentError("$(from("binary")): MPIPreferences binary is \"system\", and " * err.msg))
        end
    end
    binary in JLL_BINARIES || throw(ArgumentError("$(from("binary")): MPIPreferences binary is \"$binary\", " *
        "which is neither \"system\" nor a JLL binary supported on Linux (" * join(JLL_BINARIES, ", ") * ")"))
    binary == MPIPreferences.binary || throw(ArgumentError("$(from("binary")): MPIPreferences binary is " *
        "\"$binary\", but a JLL provides its mpiexec only when the MPIPreferences of the process that loads " *
        "MPIEnsemble name it, and this process has \"$(MPIPreferences.binary)\"; use a system binary, or set the " *
        "same binary in the environment of MPIEnsemble"))
    return jll_mpiexec(binary)
end

"""
    project_mpiexec(project, load_path, cwd) -> Union{Cmd, Nothing}

The MPI launcher that the MPIPreferences of the ranks' environment select, or `nothing` when no environment sets any.
`project` is the JULIA_PROJECT of the ranks (see `rank_project`), `load_path` their JULIA_LOAD_PATH (see
`rank_load_path`), each `nothing` when the ranks get none, and `cwd` is where they start.

The preferences are read as Preferences.jl reads them for a Julia process with that project and load path, directly from
the TOML files, since this process does not run in that environment. For each environment of the load path, the
`[preferences.MPIPreferences]` table of its Project.toml is read, then the `[MPIPreferences]` table of the
JuliaLocalPreferences.toml next to it, or if there is none of its LocalPreferences.toml. Later tables replace the keys of
earlier ones, and the keys listed in `__clear__` are removed first. The environments are merged from the last entry of
the load path to the first, so the project, which is the entry `@`, has the highest precedence. Not followed are the
workspace of a project, and the requirement that an environment depends on MPIPreferences to have preferences for it.
The depots of this process are used to find the named environments, such as `@v1.13`.

The merged table is interpreted as MPIPreferences interprets it when it loads. `binary` defaults to `"MPICH_jll"`.
For `"system"` the launcher is `mpiexec`, a command or a list of its words, which has no default here:
`MPIPreferences.use_system_binary` stores its default `"mpiexec"` in the file. A JLL binary is accepted when it is the
binary of the MPIPreferences loaded in this process, because a JLL provides its `mpiexec` only then (see
`mpiexec_command`). Throws an `ArgumentError`, naming the file, for a file that is not valid TOML, a value of the
wrong type, an unsupported `_format` or an unusable binary.
"""
function project_mpiexec(project::Union{Nothing, AbstractString}, load_path::Union{Nothing, AbstractString},
        cwd::AbstractString)
    sources = Pair{String, Dict{String, Any}}[]
    for file in reverse(preference_projects(project, load_path, cwd))
        append!(sources, environment_mpi_preferences(file))
    end
    prefs, origin = merge_mpi_preferences(sources)
    isempty(prefs) && return nothing
    return mpiexec_from_table(prefs, origin)
end

# The environment that the launcher and so the ranks inherit: the launcher's own environment if it has one,
# otherwise this process's. LD_LIBRARY_PATH is as it was when this package was loaded if that was set. Otherwise
# it is the launcher's own value, which the MPI JLL's mpiexec sets to find its libraries, or removed when the
# launcher has no environment of its own. JULIA_LOAD_PATH is set to `load_path`, or removed when `load_path` is
# `nothing`, and JULIA_PROJECT is set to `project`, or removed when `project` is `nothing`.
function launcher_environment(launcher_env, load_path::Union{Nothing, AbstractString},
        project::Union{Nothing, AbstractString})
    env = if launcher_env === nothing
        Dict{String, String}(ENV)
    else
        Dict{String, String}(let (key, value) = split(entry, "="; limit = 2)
            String(key) => String(value)
        end for entry in launcher_env)
    end
    # The launcher's environment can carry a LD_LIBRARY_PATH that a JLL set when it loaded (the MPI JLL's mpiexec
    # command does so in a compiled app). The launcher and the ranks use the one from the start of the process.
    # Without one at start-up, the MPI JLL's mpiexec still needs the directories that its command adds, such as
    # the Hwloc_jll library, so its own value is kept. A copy of this process's environment is not used for that:
    # it can hold directories that Qt added after the package loaded.
    startup = STARTUP_LD_LIBRARY_PATH[]
    if startup !== nothing
        env["LD_LIBRARY_PATH"] = startup
    elseif launcher_env === nothing
        delete!(env, "LD_LIBRARY_PATH")
    end
    delete!(env, "JULIA_LOAD_PATH")
    load_path === nothing || (env["JULIA_LOAD_PATH"] = String(load_path))
    delete!(env, "JULIA_PROJECT")
    project === nothing || (env["JULIA_PROJECT"] = String(project))
    return env
end

"""
    launch(nranks, rows, cols; launcher = nothing, python = python_executable(),
        timeout = 60, wrapper = Resources.resource_path("wrapper", "wrapper.py"), command = String[]) -> Job

Start `nranks` wrappers under `launcher`, as `launcher -n nranks python wrapper [-- command...]`, and return once
all of them have connected and been sent the initial terminal size of `rows` by `cols` characters.

`launcher` is a command, such as `mpiexec_command()`, which overrides the default. By default the launcher is the one
that the MPIPreferences of the ranks' project select (see `project_mpiexec`), read from that project's
LocalPreferences.toml and the other environments of the load path, and `mpiexec_command()` when none of them sets
MPIPreferences. `python` is the path of a Python 3.11 or later
interpreter, by default the one from Python_jll. The launcher, the wrappers and their child processes run in
a new session, so that `shutdown!` can stop all of them. Each child process is `command`, which is a vector of
arguments with the executable first, run as given. It is looked up on the PATH of this process, and receives
TERM=xterm-256color. Their JULIA_LOAD_PATH is this process's, with the entries of the Pkg app shim removed (see
`rank_load_path`); it is not set when nothing is left. Their JULIA_PROJECT is the project that the local settings
choose for the current directory (see `rank_project`); it is not set when there is none, so Julia's default applies.
A `--project` given in `command` overrides JULIA_PROJECT, as in any Julia process. An empty `command`, the default,
runs `julia -q`, with `julia` found on the PATH of this process.
`timeout` is the number of seconds allowed for all the ranks to connect.

Throws an error, after stopping the launcher, if the launcher is not found, exits before all ranks connect,
a wrapper sends a HELLO with the wrong number of ranks or an invalid rank, or the ranks do not all connect
within `timeout` seconds. Also throws if `python` is not an executable or is older than 3.11, or if
XDG_RUNTIME_DIR is unset or leads to a socket path of 100 bytes or more. Throws an `ArgumentError`, before anything
is started, if the project given by `--project` or JULIA_PROJECT cannot be used (see `rank_project`), or if its
MPIPreferences cannot be used (see `project_mpiexec`).
"""
function launch(nranks::Integer, rows::Integer, cols::Integer; launcher::Union{Cmd, Nothing} = nothing,
        python::AbstractString = python_executable(), timeout::Real = 60, wrapper::AbstractString = Resources.resource_path("wrapper", "wrapper.py"),
        command::AbstractVector{<:AbstractString} = String[])
    nranks >= 1 || throw(ArgumentError("the number of ranks must be at least 1, got $nranks"))
    timeout > 0 || throw(ArgumentError("the timeout must be positive, got $timeout"))
    resize = resize_payload(rows, cols)
    python = check_python(python)
    project = rank_project(project_flag(), get(ENV, "JULIA_PROJECT", nothing), pwd())
    load_path = rank_load_path(get(ENV, "JULIA_LOAD_PATH", nothing), app_load_path_entries())
    if launcher === nothing
        launcher = something(project_mpiexec(project, load_path, pwd()), Some(mpiexec_command()))
    end
    check_launcher(launcher)
    setsid = Sys.which("setsid")
    setsid === nothing && error("setsid is not on PATH; it starts the MPI launcher in its own session")
    directory, socket_path = socket_directory()
    server = listen(socket_path)
    process = nothing
    try
        environment = Pair{String, String}["MPIENSEMBLE_SOCKET" => socket_path, "PATH" => get(ENV, "PATH", ""),
            "TERM" => RANK_TERM]
        argv = [setsid; launcher.exec; "-n"; string(nranks); python; String(wrapper)]
        # The command follows "--", so that the wrapper reads it whatever its arguments are.
        if !isempty(command)
            push!(argv, "--")
            append!(argv, String.(command))
        end
        cmd = setenv(Cmd(argv), launcher_environment(launcher.env, load_path, project))
        cmd = addenv(cmd, environment...)
        process = run(pipeline(cmd; stdin = devnull); wait = false)
        ranks = connect_ranks(server, process, nranks, timeout, resize)
        return Job(ranks, process, directory)
    catch
        close(server)
        process === nothing || kill_process_group!(process)
        rm(directory; recursive = true, force = true)
        rethrow()
    end
end

"""
    shutdown!(job; exit_timeout = 15)

Close every rank's connection, which makes each wrapper stop its julia, then wait up to `exit_timeout` seconds
for the launcher to exit. If it has not, the launcher's process group is killed with SIGKILL and a warning
is logged. Afterwards the socket directory is removed.
"""
function shutdown!(job::Job; exit_timeout::Real = 15)
    for conn in job.ranks
        conn.closing = true
        isopen(conn.socket) && close(conn.socket)
    end
    if timedwait(() -> process_exited(job.process), exit_timeout; pollint = 0.05) === :timed_out
        @warn "mpiexec did not exit $exit_timeout s after its connections closed; killing its process group"
    end
    kill_process_group!(job.process)
    rm(job.directory; recursive = true, force = true)
    return nothing
end

end # module MpiLauncher
