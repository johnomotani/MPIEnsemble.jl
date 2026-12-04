# Tests for MpiLauncher. Most tests use a fake launcher (test/mpi/fake_mpiexec.sh), which starts the
# program once per rank, and either a fake wrapper (test/mpi/fake_wrapper.py, no julia) or the real
# wrapper with a julia REPL per rank. The wrapper runs with the Python from Python_jll, so these need only
# sh and setsid. The testset "real MPI launcher" needs an mpiexec on PATH and is not run otherwise.

using Artifacts: artifact_exists, artifact_hash
using TOML
using MPIEnsemble.MpiLauncher
using MPIEnsemble.MpiLauncher: MAX_PAYLOAD, T_DATA, T_RESIZE, T_SIGNAL, T_HELLO, T_EXIT, resize_payload,
    parse_hello, mpiexec_from_preference, JLL_BINARIES, MPIPreferences, python_executable

const FAKE_LAUNCHER = Cmd(["sh", joinpath(@__DIR__, "mpi", "fake_mpiexec.sh")])
const FAKE_WRAPPER = joinpath(@__DIR__, "mpi", "fake_wrapper.py")
# Seconds allowed for ranks with a julia REPL to start and answer.
const REPL_TIMEOUT = 180

# The ranks need XDG_RUNTIME_DIR for their socket. The tests use the session's directory, or the
# temporary directory where there is none.
with_runtime(f) = withenv(f, "XDG_RUNTIME_DIR" => get(ENV, "XDG_RUNTIME_DIR", tempdir()))

# Read DATA frames from `conn` until their text contains `text`, and return the text read. A timeout
# closes the connection with an error, which `take_frame!` throws.
function read_until(conn::RankConnection, text::AbstractString; timeout = REPL_TIMEOUT)
    output = IOBuffer()
    watchdog = Timer(timeout) do _
        isopen(conn.frames) && close(conn.frames, ErrorException("no output containing \"$text\" from rank $(conn.rank) within $timeout s"))
    end
    try
        while !occursin(text, String(take!(copy(output))))
            frame = take_frame!(conn)
            frame.type == T_EXIT && error("rank $(conn.rank) exited before printing \"$text\"")
            frame.type == T_DATA && write(output, frame.payload)
        end
    finally
        close(watchdog)
    end
    return String(take!(output))
end

# Take frames from `conn` until its EXIT frame, and return (code, signal).
function read_exit(conn::RankConnection; timeout = REPL_TIMEOUT)
    watchdog = Timer(timeout) do _
        isopen(conn.frames) && close(conn.frames, ErrorException("rank $(conn.rank) sent no EXIT frame within $timeout s"))
    end
    try
        while true
            frame = take_frame!(conn)
            frame.type == T_EXIT && return exit_status(frame)
        end
    finally
        close(watchdog)
    end
end

# Whether a process with `pid` still exists, as a zombie or not.
process_exists(pid::Integer) = ccall(:kill, Cint, (Cint, Cint), pid, 0) == 0

# Wait until the process with `pid` is gone. Returns whether it is gone.
function wait_gone(pid::Integer; timeout = 10)
    return timedwait(() -> !process_exists(pid), timeout; pollint = 0.05) === :ok
end

@testset "MpiLauncher frames" begin
    @test encode_frame(T_DATA, UInt8[0x61, 0x62]) == UInt8[0x01, 0x00, 0x00, 0x00, 0x02, 0x61, 0x62]
    @test encode_frame(T_SIGNAL, UInt8[0x02]) == UInt8[0x03, 0x00, 0x00, 0x00, 0x01, 0x02]
    @test encode_frame(T_EXIT) == UInt8[0x05, 0x00, 0x00, 0x00, 0x00]

    stream = vcat(encode_frame(T_DATA, collect(codeunits("hello"))), encode_frame(T_EXIT, zeros(UInt8, 8)),
        encode_frame(T_DATA), encode_frame(T_DATA, rand(UInt8, 1000)))

    # All at once.
    frames = decode!(FrameDecoder(), stream)
    @test length(frames) == 4
    @test [f.type for f in frames] == [T_DATA, T_EXIT, T_DATA, T_DATA]
    @test frames[1].payload == collect(codeunits("hello"))
    @test frames[2].payload == zeros(UInt8, 8)
    @test isempty(frames[3].payload)
    @test length(frames[4].payload) == 1000

    # One byte at a time, and in pieces of 7 bytes: the same frames come out.
    for chunk_size in (1, 7)
        decoder = FrameDecoder()
        got = Frame[]
        for i in 1:chunk_size:length(stream)
            append!(got, decode!(decoder, stream[i:min(i + chunk_size - 1, end)]))
        end
        @test [f.type for f in got] == [T_DATA, T_EXIT, T_DATA, T_DATA]
        @test got[1].payload == frames[1].payload
        @test got[4].payload == frames[4].payload
        @test isempty(decoder.buffer)
    end

    # A header with an unknown type or a length over the limit is an error, as soon as it arrives.
    @test_throws "unknown frame type 9" decode!(FrameDecoder(), UInt8[0x09, 0, 0, 0, 0])
    @test_throws "unknown frame type 0" decode!(FrameDecoder(), UInt8[0x00, 0, 0, 0, 0])
    oversized = vcat(UInt8[0x01], reinterpret(UInt8, [hton(UInt32(MAX_PAYLOAD + 1))]))
    @test_throws "over the limit" decode!(FrameDecoder(), oversized)
    @test_throws ArgumentError encode_frame(0x09, UInt8[])
    @test_throws "over the limit" encode_frame(T_DATA, zeros(UInt8, MAX_PAYLOAD + 1))

    @test resize_payload(24, 80) == UInt8[0x00, 0x18, 0x00, 0x50]
    @test_throws "rows must be from 1" resize_payload(0, 80)
    @test_throws "columns must be from 1" resize_payload(24, 70000)

    @test parse_hello(reinterpret(UInt8, [hton(UInt32(1)), hton(UInt32(4)), hton(UInt32(99))])) == (1, 4, 99)
    @test_throws "HELLO payload must be 12 bytes" parse_hello(UInt8[1, 2, 3])

    @test exit_status(Frame(T_EXIT, reinterpret(UInt8, [hton(Int32(-1)), hton(Int32(0))]))) == (-1, 0)
    @test exit_status(Frame(T_EXIT, reinterpret(UInt8, [hton(Int32(0)), hton(Int32(9))]))) == (0, 9)
    @test_throws "EXIT payload must be 8 bytes" exit_status(Frame(T_EXIT, UInt8[0]))
    @test_throws ArgumentError exit_status(Frame(T_DATA, UInt8[]))
end

@testset "MpiLauncher launcher command" begin
    @test mpiexec_from_preference("mpiexec").exec == ["mpiexec"]
    @test mpiexec_from_preference(["/usr/bin/mpiexec", "--bind-to", "none"]).exec ==
        ["/usr/bin/mpiexec", "--bind-to", "none"]
    @test_throws "mpiexec preference is not set" mpiexec_from_preference(nothing)
    @test_throws "empty list" mpiexec_from_preference(String[])
    @test_throws "neither \"system\" nor a JLL" mpiexec_command("OpenMPI")
    # Binaries that are not provided on Linux are an error, not a guessed path.
    @test_throws "neither \"system\" nor a JLL binary supported on Linux" mpiexec_command("MicrosoftMPI_jll")
    @test_throws "neither \"system\" nor a JLL binary supported on Linux" mpiexec_command("NoSuchMPI_jll")
end

# The JLL that provides each binary name, and the MPI tag that the JLL's artefacts carry in Artifacts.toml.
const MPI_TAGS = Dict("MPICH_jll" => "mpich", "OpenMPI_jll" => "openmpi", "MPItrampoline_jll" => "mpitrampoline",
    "MPIABI_jll" => "mpiabi")

# Whether the artefact of `name` for x86_64 Linux (glibc, libgfortran 5) with MPI tag `tag` is installed. The
# artefact is not downloaded: only its directory is checked, so the JLL is not loaded.
function jll_artefact_installed(name::AbstractString, tag::AbstractString)
    pkgid = Base.identify_package(MPIEnsemble, name)
    pkgid === nothing && return false
    artifacts_toml = joinpath(dirname(dirname(Base.locate_package(pkgid))), "Artifacts.toml")
    isfile(artifacts_toml) || return false
    platform = Base.BinaryPlatforms.Platform("x86_64", "linux"; libc = "glibc", libgfortran_version = v"5",
        mpi = tag)
    for artefact in keys(TOML.parsefile(artifacts_toml))
        hash = artifact_hash(artefact, artifacts_toml; platform)
        hash !== nothing && artifact_exists(hash) && return true
    end
    return false
end

# A temporary project with MPIEnsemble as a path dependency, resolved from the local registry. Its
# LocalPreferences.toml sets MPIPreferences.binary when `binary` is given. Preferences are only read for the
# direct dependencies of the active project, so MPIPreferences is listed as one when it is set.
# Returns the project's directory.
function temporary_project(binary::Union{Nothing, AbstractString})
    dir = mktempdir()
    write(joinpath(dir, "Project.toml"), """
        [deps]
        MPIEnsemble = "842cab18-bf0f-4590-b351-c56cac5de6ce"
        $(binary === nothing ? "" : "MPIPreferences = \"3da0fdf6-3ccc-4f1b-acd9-58baa6c99267\"")

        [sources]
        MPIEnsemble = {path = "$(pkgdir(MPIEnsemble))"}
        """)
    if binary !== nothing
        write(joinpath(dir, "LocalPreferences.toml"), """
            [MPIPreferences]
            _format = "1.0"
            binary = "$binary"
            """)
    end
    # Pkg.test sets JULIA_LOAD_PATH, which leaves out the standard libraries, so the subprocess unsets it.
    withenv("JULIA_LOAD_PATH" => nothing) do
        run(pipeline(`$(Base.julia_cmd()) --project=$dir --startup-file=no -e 'using Pkg; Pkg.resolve()'`,
            stdout = devnull))
    end
    return dir
end

# Runs `mpiexec --version` through mpiexec_command() in a fresh julia process with the project `dir`, and
# returns the process's output. The process also reports whether the project itself depends on the binary's
# JLL, which must be false for the launcher to come from the package's own dependencies.
function mpiexec_in_project(dir::AbstractString)
    script = """
        using MPIEnsemble.MpiLauncher
        using MPIEnsemble.MpiLauncher: MPIPreferences
        cmd = mpiexec_command()
        println("binary=", MPIPreferences.binary)
        println("active_project_has_jll=", Base.identify_package(MPIPreferences.binary) !== nothing)
        print(read(`\$cmd --version`, String))
        """
    # Pkg.test sets JULIA_LOAD_PATH, which leaves out the standard libraries, so the subprocess unsets it.
    return withenv("JULIA_LOAD_PATH" => nothing) do
        read(`$(Base.julia_cmd()) --project=$dir --startup-file=no -e $script`, String)
    end
end

@testset "MpiLauncher finds the mpiexec of the JLL binaries" begin
    # MPIPreferences defaults to MPICH_jll on Linux. The in-process check uses whatever binary the test
    # process has, and is skipped unless the artefact is installed.
    @testset "default preferences, in this process" begin
        binary = MPIPreferences.binary
        if !(binary in JLL_BINARIES)
            @info "not testing the default mpiexec in this process: MPIPreferences.binary is \"$binary\""
        elseif !jll_artefact_installed(binary, MPI_TAGS[binary])
            @info "not testing the default mpiexec in this process: the artefact of $binary is not installed"
        else
            cmd = mpiexec_command()
            @test cmd isa Cmd
            @test isfile(first(cmd.exec))
            @test !isempty(read(`$cmd --version`, String))
        end
    end

    # Each JLL is only available when MPIPreferences.binary names it, so each one is tested in its own
    # process with its own LocalPreferences.toml. The default is tested without a LocalPreferences.toml.
    project = temporary_project(nothing)
    try
        @testset "default preferences, in a project that depends only on MPIEnsemble" begin
            if !jll_artefact_installed("MPICH_jll", MPI_TAGS["MPICH_jll"])
                @info "not testing the default mpiexec in a temporary project: " *
                    "the artefact of MPICH_jll is not installed"
            else
                out = mpiexec_in_project(project)
                @test occursin("binary=MPICH_jll\n", out)
                @test occursin("active_project_has_jll=false\n", out)
                @test length(split(strip(out), '\n')) > 3
            end
        end

        for name in JLL_BINARIES
            if !jll_artefact_installed(name, MPI_TAGS[name])
                @info "not testing $name: its artefact is not installed, and the tests do not download it"
                continue
            end
            @testset "$name" begin
                binary_project = temporary_project(name)
                try
                    out = mpiexec_in_project(binary_project)
                    @test occursin("binary=$name\n", out)
                    @test occursin("active_project_has_jll=false\n", out)
                    @test length(split(strip(out), '\n')) > 3
                finally
                    rm(binary_project; recursive = true, force = true)
                end
            end
        end
    finally
        rm(project; recursive = true, force = true)
    end
end

@testset "MpiLauncher JLL binaries that are not the selected one" begin
    # A JLL provides its MPI only when MPIPreferences.binary names it, so the other JLLs have no mpiexec here.
    for name in JLL_BINARIES
        name == MPIPreferences.binary && continue
        @test_throws "does not provide mpiexec for MPIPreferences.binary = \"$(MPIPreferences.binary)\"" mpiexec_command(name)
    end
end

@testset "MpiLauncher argument and environment errors" begin
    @test_throws ArgumentError launch(0, 24, 80; launcher = FAKE_LAUNCHER)
    @test_throws ArgumentError launch(1, 0, 80; launcher = FAKE_LAUNCHER)
    @test_throws ArgumentError launch(1, 24, 80; launcher = FAKE_LAUNCHER, timeout = 0)
    @test_throws "was not found" launch(1, 24, 80; launcher = Cmd(["/nonexistent/mpiexec"]))
    no_launch() = launch(1, 24, 80; launcher = FAKE_LAUNCHER)
    @test_throws "XDG_RUNTIME_DIR is not set" withenv(no_launch, "XDG_RUNTIME_DIR" => nothing)
    missing_python = joinpath(tempdir(), "no-such-python-$(getpid())")
    @test_throws "the Python interpreter \"$missing_python\" was not found or is not executable" launch(1, 24, 80;
        launcher = FAKE_LAUNCHER, python = missing_python)
    mktempdir() do dir
        old_python = joinpath(dir, "python")
        write(old_python, "#!/bin/sh\necho 3 10\n")
        chmod(old_python, 0o755)
        @test_throws "wrapper.py needs Python 3.11 or later, but \"$old_python\" is Python 3.10" launch(1, 24, 80;
            launcher = FAKE_LAUNCHER, python = old_python)
    end
    long = joinpath(tempdir(), "x"^70)
    mkpath(long)
    try
        @test_throws "must be shorter than 100" withenv(no_launch, "XDG_RUNTIME_DIR" => long)
    finally
        rm(long; recursive = true, force = true)
    end
end

@testset "MpiLauncher with a fake launcher and fake wrappers" begin
    with_runtime() do
        @testset "launcher exits before the ranks connect" begin
            @test_throws "exited before all 2 ranks connected" launch(2, 24, 80;
                launcher = Cmd(["sh", "-c", "exit 3"]), timeout = 30, wrapper = FAKE_WRAPPER)
        end

        @testset "ranks do not connect in time" begin
            withenv("FAKE_WRAPPER_MODE" => "silent") do
                @test_throws "only 0 of 2 ranks connected within 1 s" launch(2, 24, 80;
                    launcher = FAKE_LAUNCHER, timeout = 1, wrapper = FAKE_WRAPPER)
            end
        end

        @testset "HELLO with the wrong size" begin
            withenv("FAKE_WRAPPER_MODE" => "wrong_size") do
                @test_throws "reports a job of 3 ranks, but 2 were launched" launch(2, 24, 80;
                    launcher = FAKE_LAUNCHER, timeout = 30, wrapper = FAKE_WRAPPER)
            end
        end

        @testset "echo: frames both ways" begin
            withenv("FAKE_WRAPPER_MODE" => "echo") do
                job = launch(2, 24, 80; launcher = FAKE_LAUNCHER, timeout = 30, wrapper = FAKE_WRAPPER)
                try
                    @test [conn.rank for conn in job.ranks] == [0, 1]
                    @test all(conn -> conn.pid > 0, job.ranks)
                    c0, c1 = job.ranks
                    @test read_until(c0, "resize 24 80") == "resize 24 80\n"
                    @test read_until(c1, "resize 24 80") == "resize 24 80\n"
                    send_input!(c0, Vector{UInt8}(codeunits("abc")))
                    @test read_until(c0, "abc") == "abc"
                    send_resize!(c1, 30, 100)
                    @test read_until(c1, "resize 30 100") == "resize 30 100\n"
                    send_interrupt!(c0)
                    @test read_until(c0, "signal 2") == "signal 2\n"
                finally
                    shutdown!(job; exit_timeout = 10)
                end
                @test !isdir(job.directory)
                @test process_exited(job.process)
            end
        end

        @testset "EXIT frame is delivered" begin
            withenv("FAKE_WRAPPER_MODE" => "exit_frame") do
                job = launch(1, 24, 80; launcher = FAKE_LAUNCHER, timeout = 30, wrapper = FAKE_WRAPPER)
                try
                    conn = job.ranks[1]
                    @test read_until(conn, "bye") == "bye\n"
                    @test read_exit(conn) == (7, 0)
                finally
                    shutdown!(job; exit_timeout = 10)
                end
            end
        end

        @testset "socket closed without EXIT is an error" begin
            withenv("FAKE_WRAPPER_MODE" => "no_exit") do
                job = launch(1, 24, 80; launcher = FAKE_LAUNCHER, timeout = 30, wrapper = FAKE_WRAPPER)
                try
                    conn = job.ranks[1]
                    @test read_until(conn, "bye") == "bye\n"
                    err = try
                        take_frame!(conn)
                        nothing
                    catch e
                        e
                    end
                    @test err isa ErrorException
                    @test occursin("without an EXIT frame", err.msg)
                finally
                    shutdown!(job; exit_timeout = 10)
                end
            end
        end

        @testset "shutdown kills a launcher that does not exit" begin
            withenv("FAKE_WRAPPER_MODE" => "ignore_close") do
                job = launch(2, 24, 80; launcher = FAKE_LAUNCHER, timeout = 30, wrapper = FAKE_WRAPPER)
                pids = [conn.pid for conn in job.ranks]
                @test all(process_exists, pids)
                @test_logs (:warn, r"did not exit") shutdown!(job; exit_timeout = 1)
                @test process_exited(job.process)
                @test all(wait_gone, pids)
                @test !isdir(job.directory)
            end
        end
    end
end

@testset "loading the package leaves PYTHONHOME as the process started it" begin
    # Python_jll sets PYTHONHOME when it loads with the package, so each run starts a new process with PYTHONHOME
    # set to a value, or unset, and checks it after loading.
    script = """
        using MPIEnsemble.MpiLauncher: python_executable
        python = python_executable()
        println("ENVCHECK ", isfile(python), " ", repr(get(ENV, "PYTHONHOME", "unset")))
        """
    for value in ("/sentinel/home", nothing)
        out = withenv("PYTHONHOME" => value, "JULIA_LOAD_PATH" => nothing) do
            read(`$(Base.julia_cmd()) --project=$(Base.active_project()) --startup-file=no -e $script`, String)
        end
        expected = value === nothing ? "unset" : value
        @test occursin("ENVCHECK true $(repr(expected))", out)
    end
end

@testset "MpiLauncher does not look for python3 on PATH" begin
    # PATH holds only sh, setsid and julia, which launch and the default command need. The ranks start with the
    # Python from Python_jll.
    mktempdir() do dir
        bin = joinpath(dir, "bin")
        mkdir(bin)
        for tool in ("sh", "setsid", "julia")
            symlink(Sys.which(tool), joinpath(bin, tool))
        end
        with_runtime() do
            withenv("PATH" => bin) do
                @test Sys.which("python3") === nothing
                job = launch(1, 24, 80; launcher = FAKE_LAUNCHER, timeout = REPL_TIMEOUT)
                try
                    conn = job.ranks[1]
                    send_input!(conn, Vector{UInt8}(codeunits("println(\"rank-ok \", ENV[\"OMPI_COMM_WORLD_RANK\"])\r")))
                    @test occursin("rank-ok 0", read_until(conn, "rank-ok 0"))
                    send_input!(conn, Vector{UInt8}(codeunits("exit()\r")))
                    @test read_exit(conn) == (0, 0)
                finally
                    shutdown!(job)
                end
            end
        end
    end
end

# The first two DATA frames of a rank whose wrapper runs in the fake wrapper's argv mode: its arguments, then its PATH.
function argv_report(conn::RankConnection)
    frames = [take_frame!(conn) for _ in 1:2]
    all(f -> f.type == T_DATA, frames) || error("rank $(conn.rank) sent a frame other than DATA")
    return String(frames[1].payload), String(frames[2].payload)
end

@testset "MpiLauncher gives the command to each wrapper, and the PATH depends on it" begin
    with_runtime() do
        withenv("FAKE_WRAPPER_MODE" => "argv") do
            # The default command: the wrapper gets no arguments, and the PATH is this process's as it is.
            job = launch(2, 24, 80; launcher = FAKE_LAUNCHER, timeout = 30, wrapper = FAKE_WRAPPER)
            try
                for conn in job.ranks
                    arguments, path = argv_report(conn)
                    @test arguments == "[]\r\n"
                    @test path == "PATH '" * ENV["PATH"] * "'\r\n"
                end
            finally
                shutdown!(job)
            end

            # An explicit command: the arguments follow "--" unchanged, and the PATH is this process's as it is.
            job = launch(2, 24, 80; launcher = FAKE_LAUNCHER, timeout = 30, wrapper = FAKE_WRAPPER,
                command = ["/opt/julia bin/julia", "--project=a b", "-t2"])
            try
                for conn in job.ranks
                    arguments, path = argv_report(conn)
                    @test arguments == "['--', '/opt/julia bin/julia', '--project=a b', '-t2']\r\n"
                    @test path == "PATH '" * ENV["PATH"] * "'\r\n"
                end
            finally
                shutdown!(job)
            end
        end
    end
end

@testset "MpiLauncher with a command that cannot be found, and the real wrapper" begin
    with_runtime() do
        job = launch(1, 24, 80; launcher = FAKE_LAUNCHER, timeout = REPL_TIMEOUT,
            command = ["no-such-command-for-tests", "-t2"])
        try
            conn = job.ranks[1]
            output = read_until(conn, "wrapper: command not found: no-such-command-for-tests")
            @test occursin("wrapper: command not found: no-such-command-for-tests", output)
            @test read_exit(conn) == (127, 0)
        finally
            shutdown!(job)
        end
        @test process_exited(job.process)
    end
end

# The first DATA frame of a rank whose wrapper runs in the fake wrapper's load_path mode: its JULIA_LOAD_PATH.
function load_path_report(conn::RankConnection)
    frame = take_frame!(conn)
    frame.type == T_DATA || error("rank $(conn.rank) sent a frame other than DATA")
    return String(frame.payload)
end

@testset "rank_load_path removes only the app shim's entries" begin
    shim = ["/depot/environments/apps/MPIEnsemble", "/home/user/checkout"]
    rank_load_path = MPIEnsemble.MpiLauncher.rank_load_path
    @test rank_load_path(nothing, shim) === nothing
    @test rank_load_path("", shim) == ""
    @test rank_load_path("@:@stdlib:/my/env", shim) == "@:@stdlib:/my/env"
    @test rank_load_path("@:@stdlib:/my/env", []) == "@:@stdlib:/my/env"
    @test rank_load_path("/depot/environments/apps/MPIEnsemble", shim) === nothing
    # A trailing separator, or a redundant component, does not make another path.
    @test rank_load_path("/depot/environments/apps/MPIEnsemble/", shim) === nothing
    @test rank_load_path("/home/user/checkout/", shim) === nothing
    @test rank_load_path("/home/user/./checkout/:@:/my/env/", shim) == "@:/my/env/"
    @test rank_load_path("/home/user/checkout2/", shim) == "/home/user/checkout2/"
    @test rank_load_path("/", ["/"]) === nothing
    @test rank_load_path("/home/user/checkout:/depot/environments/apps/MPIEnsemble", shim) === nothing
    @test rank_load_path("/my/env:/depot/environments/apps/MPIEnsemble", shim) == "/my/env"
    @test rank_load_path("/depot/environments/apps/MPIEnsemble:@:/my/env", shim) == "@:/my/env"
end

@testset "MpiLauncher gives the ranks the JULIA_LOAD_PATH of its process, minus the app shim's entries" begin
    app_dir = joinpath(first(DEPOT_PATH), "environments", "apps", "MPIEnsemble")
    cases = (
        (nothing, "'unset'"),
        ("", "''"),
        ("@:@stdlib:/my/env", "'@:@stdlib:/my/env'"),
        (app_dir, "'unset'"),
        (app_dir * ":/my/env", "'/my/env'"),
        (app_dir * "/", "'unset'"),
        (pkgdir(MPIEnsemble) * "/", "'unset'"),
    )
    with_runtime() do
        for (value, expected) in cases
            withenv("FAKE_WRAPPER_MODE" => "load_path", "JULIA_LOAD_PATH" => value) do
                job = launch(1, 24, 80; launcher = FAKE_LAUNCHER, timeout = 30, wrapper = FAKE_WRAPPER)
                try
                    @test load_path_report(only(job.ranks)) == "JULIA_LOAD_PATH " * expected * "\r\n"
                finally
                    shutdown!(job)
                end
            end
        end
    end
end

# `pkg> app develop` writes the package directory, with a trailing slash, as the whole JULIA_LOAD_PATH. A rank that
# inherited it would have no project in its LOAD_PATH, so `julia --project` could not load the project's package.
@testset "a rank under the app shim's JULIA_LOAD_PATH loads the package of the directory's project" begin
    with_runtime() do
        mktempdir() do root
            mkpath(joinpath(root, "src"))
            write(joinpath(root, "Project.toml"),
                "name = \"RankDummy\"\nuuid = \"5d5b0d6e-0b59-4a5e-9b42-0a1f3a6c0d12\"\nversion = \"0.1.0\"\n")
            write(joinpath(root, "src", "RankDummy.jl"), "module RankDummy\nanswer() = 42\nend\n")
            julia = joinpath(Sys.BINDIR, Base.julia_exename())
            code = "using RankDummy; println(\"ANSWER \", RankDummy.answer())"
            cd(root) do
                withenv("JULIA_LOAD_PATH" => pkgdir(MPIEnsemble) * "/", "JULIA_PROJECT" => nothing) do
                    job = launch(1, 24, 120; launcher = FAKE_LAUNCHER, timeout = REPL_TIMEOUT,
                        command = [julia, "--startup-file=no", "--project", "-e", code])
                    try
                        @test occursin("ANSWER 42", read_until(only(job.ranks), "ANSWER 42"; timeout = 120))
                    finally
                        shutdown!(job)
                    end
                end
            end
        end
    end
end

# rank_project and the JULIA_PROJECT of the ranks. The rule is tested with explicit arguments over temporary
# directory trees; the tests that start a process check it through the launch of a rank.
@testset "rank_project chooses the project as the settings do" begin
    rank_project = MPIEnsemble.MpiLauncher.rank_project
    mktempdir() do root
        proj = joinpath(root, "proj")
        nested = joinpath(proj, "sub", "deeper")
        mkpath(nested)
        projfile = joinpath(proj, "Project.toml")
        write(projfile, "name = \"Analysis\"\n")
        other = joinpath(root, "other")
        mkpath(other)
        otherfile = joinpath(other, "Project.toml")
        write(otherfile, "name = \"Other\"\n")
        outside = joinpath(root, "outside")
        mkpath(outside)
        # The temporary directory is not inside a project, so that "no project" is a real case here.
        @test Base.current_project(outside) === nothing

        # Without a flag or JULIA_PROJECT, the project found from the directory, and upwards from it.
        @test rank_project(nothing, nothing, proj) == projfile
        @test rank_project(nothing, nothing, nested) == projfile
        @test rank_project(nothing, nothing, outside) === nothing

        # The --project argument, as a directory, a relative directory or a file, overrides the directory.
        @test rank_project(other, nothing, nested) == otherfile
        @test rank_project(joinpath("..", "other"), nothing, outside) == otherfile
        @test rank_project(projfile, nothing, outside) == projfile

        # --project alone, or @., means the project found from the directory.
        @test rank_project("@.", nothing, nested) == projfile

        # JULIA_PROJECT is used when there is no flag, and the flag takes precedence over it.
        @test rank_project(nothing, other, nested) == otherfile
        @test rank_project(proj, other, outside) == projfile
        @test rank_project(nothing, "@.", nested) == projfile

        # Empty values are not given.
        @test rank_project("", "", nested) == projfile
        @test rank_project("", "", outside) === nothing

        # A named environment is passed through, since Julia expands it in each rank.
        @test rank_project("@v1.10", nothing, outside) == "@v1.10"
        @test rank_project(nothing, "@stdlib", outside) == "@stdlib"

        # A directory with JuliaProject.toml is a project too, and it is preferred to Project.toml there.
        julia_proj = joinpath(root, "julia_proj")
        mkpath(julia_proj)
        julia_project_file = joinpath(julia_proj, "JuliaProject.toml")
        write(julia_project_file, "name = \"JuliaProj\"\n")
        @test rank_project(julia_proj, nothing, outside) == julia_project_file

        # A project given explicitly that cannot be used is an error, and nothing else is chosen instead.
        missing_dir = joinpath(root, "missing")
        @test_throws "names $missing_dir, which does not exist" rank_project(missing_dir, nothing, proj)
        @test_throws "names $outside, which has no Project.toml" rank_project(outside, nothing, proj)
        @test_throws "JULIA_PROJECT names $missing_dir, which does not exist" rank_project(nothing, missing_dir, proj)
        @test_throws "--project is @., and no project was found" rank_project("@.", nothing, outside)
        @test_throws ArgumentError rank_project(missing_dir, nothing, proj)

        # A chosen Project.toml that is not TOML is an error, whichever rule chose it.
        bad = joinpath(root, "bad")
        mkpath(bad)
        write(joinpath(bad, "Project.toml"), "name = \n")
        @test_throws "is not valid TOML" rank_project(bad, nothing, outside)
        bad_nested = joinpath(bad, "run")
        mkpath(bad_nested)
        @test_throws "is not valid TOML" rank_project(nothing, nothing, bad_nested)
    end
end

@testset "project_mpiexec reads the MPIPreferences of the ranks' environment" begin
    project_mpiexec = MPIEnsemble.MpiLauncher.project_mpiexec
    own = MPIPreferences.binary
    # "@" alone as the load path leaves out the default environments, which belong to the machine running the tests.
    mktempdir() do root
        function project(name, preferences; file = "LocalPreferences.toml", project_toml = "name = \"P\"\n")
            dir = joinpath(root, name)
            mkpath(dir)
            write(joinpath(dir, "Project.toml"), project_toml)
            preferences === nothing || write(joinpath(dir, file), preferences)
            return dir
        end
        pfile(dir) = joinpath(dir, "Project.toml")

        system = project("system", "[MPIPreferences]\nbinary = \"system\"\nmpiexec = \"/opt/mpi/bin/mpiexec\"\n")
        @test project_mpiexec(pfile(system), "@", system) == Cmd(["/opt/mpi/bin/mpiexec"])
        # The ranks' own load path, a project that is a directory, and the project found by "@." all work.
        @test project_mpiexec(system, "@", root) == Cmd(["/opt/mpi/bin/mpiexec"])
        @test project_mpiexec(nothing, "@.", system) == Cmd(["/opt/mpi/bin/mpiexec"])

        # A list of words, as use_system_binary writes a Cmd.
        words = project("words", "[MPIPreferences]\nbinary = \"system\"\nmpiexec = [\"srun\", \"--mpi=pmix\"]\n")
        @test project_mpiexec(pfile(words), "@", words) == Cmd(["srun", "--mpi=pmix"])

        # No table, no preferences file, and no project: the caller keeps its own launcher.
        other = project("other", "[SomethingElse]\nkey = 1\n")
        bare = project("bare", nothing)
        @test project_mpiexec(pfile(other), "@", other) === nothing
        @test project_mpiexec(pfile(bare), "@", bare) === nothing
        @test project_mpiexec(nothing, "@stdlib", bare) === nothing
        @test project_mpiexec(nothing, "@.", mkpath(joinpath(root, "outside"))) === nothing

        # A preference in a project above the current directory.
        nested = mkpath(joinpath(system, "run", "deeper"))
        chosen = MPIEnsemble.MpiLauncher.rank_project(nothing, nothing, nested)
        @test chosen == pfile(system)
        @test project_mpiexec(chosen, "@", nested) == Cmd(["/opt/mpi/bin/mpiexec"])
        @test project_mpiexec(nothing, "@.", nested) == Cmd(["/opt/mpi/bin/mpiexec"])

        # JuliaLocalPreferences.toml is read instead of LocalPreferences.toml when both exist, and Project.toml's
        # [preferences] is below them.
        both = project("both", "[MPIPreferences]\nbinary = \"system\"\nmpiexec = \"local\"\n")
        write(joinpath(both, "JuliaLocalPreferences.toml"), "[MPIPreferences]\nbinary = \"system\"\nmpiexec = \"julia-local\"\n")
        @test project_mpiexec(pfile(both), "@", both) == Cmd(["julia-local"])
        embedded = project("embedded", nothing; project_toml = "name = \"P\"\n[preferences.MPIPreferences]\n" *
            "binary = \"system\"\nmpiexec = \"embedded\"\n")
        @test project_mpiexec(pfile(embedded), "@", embedded) == Cmd(["embedded"])
        write(joinpath(embedded, "LocalPreferences.toml"), "[MPIPreferences]\nmpiexec = \"overridden\"\n")
        @test project_mpiexec(pfile(embedded), "@", embedded) == Cmd(["overridden"])

        # Other environments of the load path are below the project, in the order of the load path.
        low = project("low", "[MPIPreferences]\nbinary = \"system\"\nmpiexec = \"low\"\n")
        sep = MPIEnsemble.MpiLauncher.LOAD_PATH_SEPARATOR
        @test project_mpiexec(pfile(bare), join(["@", low], sep), bare) == Cmd(["low"])
        @test project_mpiexec(pfile(system), join(["@", low], sep), bare) == Cmd(["/opt/mpi/bin/mpiexec"])
        @test project_mpiexec(nothing, join([low, system], sep), root) == Cmd(["low"])
        # A project that is not in the load path is not consulted.
        @test project_mpiexec(pfile(system), low, root) == Cmd(["low"])
        @test project_mpiexec(pfile(system), "@stdlib", root) === nothing
        # __clear__ removes what the lower environments set.
        clearing = project("clearing", "[MPIPreferences]\n__clear__ = [\"mpiexec\"]\n")
        @test_throws "mpiexec preference is not set" project_mpiexec(pfile(clearing), join(["@", low], sep), root)

        # JLL binaries use the mpiexec of the JLL, which is only available for the binary of this process.
        if own in MPIEnsemble.MpiLauncher.JLL_BINARIES
            mine = project("mine", "[MPIPreferences]\n_format = \"1.0\"\nbinary = \"$own\"\n")
            if jll_artefact_installed(own, MPI_TAGS[own])
                @test project_mpiexec(pfile(mine), "@", mine) == MPIEnsemble.MpiLauncher.mpiexec_command(own)
            end
            # No binary in a table that has other keys is the default binary of MPIPreferences.
            default = project("default", "[MPIPreferences]\n_format = \"1.0\"\n")
            if own == "MPICH_jll" && jll_artefact_installed(own, MPI_TAGS[own])
                @test project_mpiexec(pfile(default), "@", default) == MPIEnsemble.MpiLauncher.mpiexec_command(own)
            end
        end
        foreign_name = first(filter(!=(own), MPIEnsemble.MpiLauncher.JLL_BINARIES))
        foreign = project("foreign", "[MPIPreferences]\nbinary = \"$foreign_name\"\n")
        @test_throws "$(joinpath(foreign, "LocalPreferences.toml")): MPIPreferences binary is \"$foreign_name\"" project_mpiexec(
            pfile(foreign), "@", foreign)
        @test_throws "provides its mpiexec only when" project_mpiexec(pfile(foreign), "@", foreign)

        # Unusable settings are errors that name the file.
        unknown = project("unknown", "[MPIPreferences]\nbinary = \"MicrosoftMPI_jll\"\n")
        @test_throws ArgumentError project_mpiexec(pfile(unknown), "@", unknown)
        @test_throws "$(joinpath(unknown, "LocalPreferences.toml")): MPIPreferences binary is \"MicrosoftMPI_jll\", which is neither" project_mpiexec(
            pfile(unknown), "@", unknown)
        invalid = project("invalid", "[MPIPreferences\nbinary = \n")
        @test_throws "$(joinpath(invalid, "LocalPreferences.toml")) is not valid TOML" project_mpiexec(pfile(invalid), "@", invalid)
        badtype = project("badtype", "[MPIPreferences]\nbinary = 3\n")
        @test_throws "MPIPreferences binary must be a string, not a Int64" project_mpiexec(pfile(badtype), "@", badtype)
        badexec = project("badexec", "[MPIPreferences]\nbinary = \"system\"\nmpiexec = 3\n")
        @test_throws "mpiexec must be a string or a list of strings" project_mpiexec(pfile(badexec), "@", badexec)
        noexec = project("noexec", "[MPIPreferences]\nbinary = \"system\"\n")
        @test_throws "binary is \"system\", and the mpiexec preference is not set" project_mpiexec(pfile(noexec), "@", noexec)
        badtable = project("badtable", "MPIPreferences = 1\n")
        @test_throws "MPIPreferences must be a table" project_mpiexec(pfile(badtable), "@", badtable)
        badformat = project("badformat", "[MPIPreferences]\n_format = \"2.0\"\nbinary = \"system\"\nmpiexec = \"x\"\n")
        @test_throws "_format is \"2.0\"" project_mpiexec(pfile(badformat), "@", badformat)
        badclear = project("badclear", "[MPIPreferences]\n__clear__ = 3\n")
        @test_throws "__clear__ in MPIPreferences must be a list of strings" project_mpiexec(pfile(badclear), "@", badclear)
    end
end

@testset "load_path_entries splits a JULIA_LOAD_PATH as Julia does" begin
    load_path_entries = MPIEnsemble.MpiLauncher.load_path_entries
    sep = MPIEnsemble.MpiLauncher.LOAD_PATH_SEPARATOR
    @test load_path_entries(nothing) == ["@", "@v#.#", "@stdlib"]
    @test load_path_entries("") == String[]
    @test load_path_entries("/a$(sep)$(sep)/b") == ["/a", "@", "@v#.#", "@stdlib", "/b"]
end

@testset "launcher_environment sets JULIA_PROJECT only for a chosen project" begin
    launcher_environment = MPIEnsemble.MpiLauncher.launcher_environment
    withenv("JULIA_PROJECT" => "/inherited/project") do
        @test !haskey(launcher_environment(nothing, nothing, nothing), "JULIA_PROJECT")
        @test launcher_environment(nothing, nothing, "/chosen/Project.toml")["JULIA_PROJECT"] == "/chosen/Project.toml"
        launcher_env = ["JULIA_PROJECT=/launcher/project", "KEEP=1"]
        env = launcher_environment(launcher_env, nothing, nothing)
        @test !haskey(env, "JULIA_PROJECT")
        @test env["KEEP"] == "1"
        @test launcher_environment(launcher_env, nothing, "/chosen/Project.toml")["JULIA_PROJECT"] ==
            "/chosen/Project.toml"
    end
end

@testset "launcher_environment's LD_LIBRARY_PATH without one at start-up" begin
    launcher_environment = MPIEnsemble.MpiLauncher.launcher_environment
    startup = MPIEnsemble.MpiLauncher.STARTUP_LD_LIBRARY_PATH
    saved = startup[]
    try
        launcher_env = ["LD_LIBRARY_PATH=/jll/lib:/jll/hwloc", "KEEP=1"]
        startup[] = nothing
        # The launcher's own value is kept, so that the MPI JLL's mpiexec finds its libraries.
        @test launcher_environment(launcher_env, nothing, nothing)["LD_LIBRARY_PATH"] == "/jll/lib:/jll/hwloc"
        # A copy of this process's environment is not used, so a value set after start-up is removed.
        withenv("LD_LIBRARY_PATH" => "/qt/lib") do
            @test !haskey(launcher_environment(nothing, nothing, nothing), "LD_LIBRARY_PATH")
        end
        # The start-up value takes precedence over the launcher's own.
        startup[] = "/start/lib"
        @test launcher_environment(launcher_env, nothing, nothing)["LD_LIBRARY_PATH"] == "/start/lib"
    finally
        startup[] = saved
    end
end

# The first DATA frame of a rank whose wrapper runs in the fake wrapper's project mode: its JULIA_PROJECT.
function project_report(conn::RankConnection)
    frame = take_frame!(conn)
    frame.type == T_DATA || error("rank $(conn.rank) sent a frame other than DATA")
    return String(frame.payload)
end

@testset "MpiLauncher gives the ranks the project of the current directory and of the flag" begin
    expected = MPIEnsemble.MpiLauncher.rank_project(MPIEnsemble.MpiLauncher.project_flag(),
        get(ENV, "JULIA_PROJECT", nothing), pwd())
    expected_report = "JULIA_PROJECT " * (expected === nothing ? "'unset'" : "'$expected'") * "\r\n"
    with_runtime() do
        withenv("FAKE_WRAPPER_MODE" => "project") do
            job = launch(2, 24, 80; launcher = FAKE_LAUNCHER, timeout = 30, wrapper = FAKE_WRAPPER)
            try
                for conn in job.ranks
                    @test project_report(conn) == expected_report
                end
            finally
                shutdown!(job)
            end
        end
    end
end

# A launcher for the ranks' project: its LocalPreferences.toml names a copy of the fake mpiexec that leaves a marker.
@testset "launch uses the mpiexec of the ranks' project" begin
    mktempdir() do root
        proj = joinpath(root, "proj")
        mkpath(proj)
        write(joinpath(proj, "Project.toml"), "name = \"Analysis\"\n")
        marker = joinpath(root, "marker")
        recorder = joinpath(root, "recording_mpiexec.sh")
        write(recorder, "#!/bin/sh\nprintf '%s ' \"\$@\" > $(repr(marker))\nexec sh " *
            "$(repr(joinpath(@__DIR__, "mpi", "fake_mpiexec.sh"))) \"\$@\"\n")
        write(joinpath(proj, "LocalPreferences.toml"),
            "[MPIPreferences]\nbinary = \"system\"\nmpiexec = [\"sh\", $(repr(recorder))]\n")
        script = """
            push!(LOAD_PATH, $(repr(pkgdir(MPIEnsemble))))
            using MPIEnsemble.MpiLauncher
            try
                job = launch(1, 24, 80; timeout = 60, wrapper = $(repr(FAKE_WRAPPER)))
                shutdown!(job)
                print("LAUNCHED")
            catch err
                print("ERROR ", sprint(showerror, err))
            end
            """
        run_launch(dir) = with_runtime() do
            withenv("JULIA_LOAD_PATH" => nothing, "JULIA_PROJECT" => nothing, "FAKE_WRAPPER_MODE" => "echo") do
                read(Cmd(`$(Base.julia_cmd()) --startup-file=no -e $script`; dir), String)
            end
        end
        @test endswith(run_launch(proj), "LAUNCHED")
        @test startswith(read(marker, String), "-n 1 ")

        # An explicit launcher overrides the project's setting.
        rm(marker)
        with_runtime() do
            withenv("FAKE_WRAPPER_MODE" => "echo") do
                cd(proj) do
                    job = launch(1, 24, 80; launcher = FAKE_LAUNCHER, timeout = 30, wrapper = FAKE_WRAPPER)
                    shutdown!(job)
                end
            end
        end
        @test !isfile(marker)

        # An unusable setting is an error before anything starts.
        write(joinpath(proj, "LocalPreferences.toml"), "[MPIPreferences]\nbinary = \"NoSuchMPI\"\n")
        out = run_launch(proj)
        @test occursin("ERROR ArgumentError: $(joinpath(proj, "LocalPreferences.toml")): MPIPreferences binary is", out)
        @test !isfile(marker)
    end
end

# A julia process started in `dir` with `flags`, and with JULIA_PROJECT set to `env_project` (or unset). It loads
# MPIEnsemble from the checkout, which is on its LOAD_PATH, so that the flags alone choose the project. It prints the
# active project of the process and then the JULIA_PROJECT of a rank, or the error that launch throws.
const RANK_CHECK_SCRIPT = """
push!(LOAD_PATH, $(repr(pkgdir(MPIEnsemble))))
using MPIEnsemble.MpiLauncher
println("ACTIVE ", repr(Base.active_project()))
try
    job = launch(1, 24, 80; launcher = Cmd(["sh", $(repr(joinpath(@__DIR__, "mpi", "fake_mpiexec.sh")))]),
        timeout = 60, wrapper = $(repr(FAKE_WRAPPER)))
    try
        print("RANK ", String(take_frame!(only(job.ranks)).payload))
    finally
        shutdown!(job)
    end
catch err
    print("ERROR ", sprint(showerror, err))
end
"""

function rank_check(dir::AbstractString, flags::Vector{String}; env_project = nothing)
    script = RANK_CHECK_SCRIPT
    env = Pair{String, Any}["JULIA_LOAD_PATH" => nothing, "JULIA_PROJECT" => env_project,
        "FAKE_WRAPPER_MODE" => "project"]
    return with_runtime() do
        withenv(env...) do
            cmd = Cmd(`$(Base.julia_cmd()) $flags --startup-file=no -e $script`; dir)
            read(cmd, String)
        end
    end
end

@testset "a rank started from a directory uses the project of that directory" begin
    mktempdir() do root
        proj = joinpath(root, "proj")
        nested = joinpath(proj, "sub")
        mkpath(nested)
        projfile = joinpath(proj, "Project.toml")
        write(projfile, "name = \"Analysis\"\n")
        other = joinpath(root, "other")
        mkpath(other)
        otherfile = joinpath(other, "Project.toml")
        write(otherfile, "name = \"Other\"\n")
        outside = joinpath(root, "outside")
        mkpath(outside)

        # No project in the directory or above it: the ranks get no JULIA_PROJECT, so Julia's default applies. That
        # default is not a project of this process's own choosing, so the active project is not checked here.
        out = rank_check(outside, String[])
        @test endswith(out, "RANK JULIA_PROJECT 'unset'\r\n")

        # A project in the directory, and one in a parent of it.
        out = rank_check(proj, String[])
        @test endswith(out, "RANK JULIA_PROJECT '$projfile'\r\n")
        out = rank_check(nested, String[])
        @test endswith(out, "RANK JULIA_PROJECT '$projfile'\r\n")

        # --project=DIR overrides the directory, and the ranks get the same project as the process.
        out = rank_check(nested, ["--project=$other"])
        @test occursin("ACTIVE \"$otherfile\"\n", out)
        @test endswith(out, "RANK JULIA_PROJECT '$otherfile'\r\n")

        # A bare --project means the project of the directory.
        out = rank_check(nested, ["--project"])
        @test occursin("ACTIVE \"$projfile\"\n", out)
        @test endswith(out, "RANK JULIA_PROJECT '$projfile'\r\n")

        # JULIA_PROJECT is used when there is no flag, and the flag takes precedence over it.
        out = rank_check(outside, String[]; env_project = other)
        @test endswith(out, "RANK JULIA_PROJECT '$otherfile'\r\n")
        out = rank_check(nested, ["--project=$other"]; env_project = proj)
        @test endswith(out, "RANK JULIA_PROJECT '$otherfile'\r\n")

        # An explicit setting that cannot be used stops the launch before anything starts.
        missing_dir = joinpath(root, "missing")
        out = rank_check(nested, String[]; env_project = missing_dir)
        @test occursin("ERROR ArgumentError", out)
        @test occursin("does not exist", out)
        @test !occursin("RANK ", out)
    end
end

@testset "MpiLauncher with the real wrapper and julia, using the fake launcher" begin
    with_runtime() do
        # The ranks inherit this process's environment. The expected values are read before the launch, which
        # loads Python_jll, so a PYTHONHOME or LD_LIBRARY_PATH from the interpreter would make them differ.
        expected_env = "ENVCHECK " * repr(get(ENV, "PYTHONHOME", "unset")) * " " *
            repr(get(ENV, "LD_LIBRARY_PATH", "unset"))
        job = launch(2, 24, 80; launcher = FAKE_LAUNCHER, timeout = REPL_TIMEOUT)
        try
            for conn in job.ranks
                send_input!(conn, Vector{UInt8}(codeunits("println(\"hello from \", ENV[\"OMPI_COMM_WORLD_RANK\"])\r")))
            end
            for conn in job.ranks
                @test occursin("hello from $(conn.rank)", read_until(conn, "hello from $(conn.rank)"))
                check_env = "println(\"ENVCHECK \", repr(get(ENV, \"PYTHONHOME\", \"unset\")), \" \", " *
                    "repr(get(ENV, \"LD_LIBRARY_PATH\", \"unset\")))\r"
                send_input!(conn, Vector{UInt8}(codeunits(check_env)))
                @test occursin(expected_env, read_until(conn, expected_env; timeout = 60))
            end
            for conn in job.ranks
                send_input!(conn, Vector{UInt8}(codeunits("exit()\r")))
                @test read_exit(conn) == (0, 0)
            end
        finally
            shutdown!(job)
        end
        @test process_exited(job.process)
        @test !isdir(job.directory)
    end
end

const REAL_MPIEXEC = Sys.which("mpiexec")
if REAL_MPIEXEC === nothing
    @info "no mpiexec on PATH: the MpiLauncher tests with a real MPI launcher were not run"
else
    @testset "MpiLauncher with a real MPI launcher" begin
        with_runtime() do
            job = launch(2, 24, 80; launcher = Cmd([REAL_MPIEXEC]), timeout = REPL_TIMEOUT)
            try
                for conn in job.ranks
                    send_input!(conn, Vector{UInt8}(codeunits("println(\"hello from \", ENV[\"OMPI_COMM_WORLD_RANK\"])\r")))
                end
                for conn in job.ranks
                    @test occursin("hello from $(conn.rank)", read_until(conn, "hello from $(conn.rank)"))
                end
                for conn in job.ranks
                    send_input!(conn, Vector{UInt8}(codeunits("exit()\r")))
                    @test read_exit(conn) == (0, 0)
                end
            finally
                shutdown!(job)
            end
            @test process_exited(job.process)
        end
    end
end
