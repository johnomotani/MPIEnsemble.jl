@testset "GUI files" begin
    # Gui.jl is not loaded by the package, so no QML or Qt initialisation is needed.
    @test !isdefined(MPIEnsemble, :Gui)
    for qml_dir in (joinpath(pkgdir(MPIEnsemble), "src", "qml"),
                    joinpath(dirname(pathof(MPIEnsemble)), "qml"))
        @test isfile(joinpath(qml_dir, "Main.qml"))
        @test isfile(joinpath(qml_dir, "Pane.qml"))
    end
    @test isfile(joinpath(dirname(pathof(MPIEnsemble)), "Gui.jl"))
end

@testset "GUI: a window run to completion prints no Qt warnings" begin
    # The window runs in a child process, so that Julia's exit is part of the test: the QML engine's
    # bindings must be gone before Julia finalizes the property maps. A timer ends the event loop, as closing
    # the window does. The serial tab is included, because its pane bindings read the property maps too.
    script = """
    using MPIEnsemble
    stop = MPIEnsemble.gui_function(:WINDOW_OPEN)
    Timer(t -> (stop[] = false), 3)
    MPIEnsemble.run_single_repl(; rank_count = 0)
    println("window returned")
    """
    output = IOBuffer()
    cmd = ignorestatus(Cmd(`$(Base.julia_cmd()) --project=$(pkgdir(MPIEnsemble)) --startup-file=no -e $script`))
    process = withenv("QT_QPA_PLATFORM" => "offscreen", "DISPLAY" => nothing, "WAYLAND_DISPLAY" => nothing,
        "SESSION_MANAGER" => nothing) do
        run(pipeline(cmd; stdout = output, stderr = output))
    end
    text = String(take!(output))
    @test success(process)
    @test occursin("window returned", text)
    qt_warnings = filter(startswith("Qt Warning"), split(text, '\n'))
    @test isempty(qt_warnings)
end
