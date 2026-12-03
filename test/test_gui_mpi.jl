# A window with an MPI tab, run in a process of its own (as in test_gui.jl), so that the QML of the MPI tab, its rank
# panes and its group panes is loaded. The script in test/mpi/gui_window.jl drives the tab. This needs no display.

@testset "GUI: a window with an MPI tab runs its groups and moves without Qt warnings" begin
    script = joinpath(@__DIR__, "mpi", "gui_window.jl")
    launcher = joinpath(@__DIR__, "mpi", "fake_mpiexec.sh")
    wrapper = joinpath(@__DIR__, "mpi", "fake_wrapper.py")
    output = IOBuffer()
    cmd = ignorestatus(Cmd(`$(Base.julia_cmd()) --project=$(pkgdir(MPIEnsemble)) --startup-file=no $script $launcher $wrapper`))
    process = withenv("QT_QPA_PLATFORM" => "offscreen", "DISPLAY" => nothing, "WAYLAND_DISPLAY" => nothing,
        "SESSION_MANAGER" => nothing, "XDG_RUNTIME_DIR" => get(ENV, "XDG_RUNTIME_DIR", tempdir()),
        "FAKE_WRAPPER_MODE" => "echo") do
        run(pipeline(cmd; stdout = output, stderr = output))
    end
    text = String(take!(output))
    @test success(process)
    @test occursin("window returned", text)
    qt_warnings = filter(startswith("Qt Warning"), split(text, '\n'))
    @test isempty(qt_warnings)
end
