@testset "main: invalid arguments print a message and return 1" begin
    # Argument errors are reported before any window opens: a message on stderr and status 1.
    for (args, expected) in ((["x"], "non-negative integer"), (["-1"], "non-negative integer"),
            (["1.5"], "non-negative integer"), (["0", "julia", "-t2"], "takes no command"),
            (["julia", "-t2"], "rank count must be a non-negative integer"))
        message, status = mktemp() do path, io
            status = redirect_stderr(io) do
                MPIEnsemble.main(args)
            end
            close(io)
            (read(path, String), status)
        end
        @test status == 1
        @test startswith(message, "MPIEnsemble: ")
        @test occursin(expected, message)
    end
end

@testset "main: without a display on Linux, a message and status 1" begin
    if Sys.islinux()
        message, status = mktemp() do path, io
            status = withenv("DISPLAY" => nothing, "WAYLAND_DISPLAY" => nothing, "QT_QPA_PLATFORM" => nothing) do
                redirect_stderr(io) do
                    MPIEnsemble.main(["0"])
                end
            end
            close(io)
            (read(path, String), status)
        end
        @test status == 1
        @test startswith(message, "MPIEnsemble: no display")
    end
end

@testset "app declaration and entry point" begin
    # `pkg> app add` installs the executable `ensemble`, which runs `julia -m MPIEnsemble`.
    project = TOML.parsefile(joinpath(pkgdir(MPIEnsemble), "Project.toml"))
    @test haskey(project["apps"], "ensemble")
    @test project["apps"]["ensemble"] isa AbstractDict
    @test getfield(MPIEnsemble, Symbol("#__main_is_entrypoint__#")) === true
end

@testset "run_single_repl: a command needs a positive rank count, and no window opens" begin
    @test_throws "a command needs an MPI start-up with a rank count of 1 or more, got rank count nothing" begin
        MPIEnsemble.run_single_repl(command = ["julia"])
    end
    @test_throws "a command needs an MPI start-up with a rank count of 1 or more, got rank count 0" begin
        MPIEnsemble.run_single_repl(rank_count = 0, command = ["julia"])
    end
    @test_throws "the command must be a vector of strings" MPIEnsemble.run_single_repl(rank_count = 2, command = "julia")
end
