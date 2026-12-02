# The Mode menu's state of an MPI tab (Gui.jl): the display mode, the primary rank, and what each does to the panes
# and to the routing of input. Driven without QML, with the helpers of test_mpi_tab.jl.

function md_start!(win)
    MT_GUI.open_mpi_tab!(win)
    mpi = mt_mpi(win)
    mt_run_until(() -> mpi.status !== :starting, win)
    mt_size!(win)
    mt_run_until(() -> all(occursin("resize 25 100", mt_text(v)) for v in mpi.views), win)
    return mpi
end

@testset "Mode: a new MPI tab shows a pane per rank, with primary rank 0" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS)
        try
            @test win.props["modeEnabled"] == false
            mpi = md_start!(win)
            @test mpi.mode === :separate
            @test mpi.primary == 0
            @test win.props["modeEnabled"] == true
            @test win.props["mode"] == "separate"
            @test win.props["primaryRank"] == 0
            @test win.props["primaryCount"] == 5
            @test mpi.props["single"] == false
            @test all(v.session.visible for v in mpi.views)
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "Mode: the combined mode hides the rank panes and sends input to every rank" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS)
        try
            mpi = md_start!(win)
            tab = only(t for t in win.tabs.tabs if t.kind === :mpi)

            @test MT_GUI.set_primary_tab!(win, tab.id, "2") == ""
            @test mpi.primary == 2
            @test win.props["primaryRank"] == 2
            # The primary rank does not change the display of the separate panes.
            @test all(v.session.visible for v in mpi.views)

            # The selection and the zoom are left as they are, and have no effect on the routing while combined.
            MT_GUI.toggle_rank!(mpi, 4)
            MT_GUI.toggle_zoom!(mpi, 3)
            MT_GUI.show_selection!(win)
            @test MT_GUI.set_mode_tab!(win, tab.id, "combined") === nothing
            @test mpi.mode === :combined
            @test win.props["mode"] == "combined"
            @test mpi.selected == Set([4])
            @test mpi.zoomed == 3
            @test [v.session.visible for v in mpi.views] == fill(false, 5)
            @test [v.props["zoomHidden"] for v in mpi.views] == fill(true, 5)
            @test mpi.props["single"] == false
            @test mpi.props["combined"] == true
            @test mpi.props["combinedTitle"] == "Combined output, primary rank 2"
            @test startswith(mpi.props["routing"], "Combined output, primary rank 2")
            @test [v.rank for v in MT_GUI.route_targets(mpi)] == 0:4
            @test [v.props["dimmed"] for v in mpi.views] == fill(false, 5)
            @test occursin("every pane", mpi.props["routing"])

            @test MT_GUI.key_input!(win, mpi.views[3], 0, "combined-key", 0) === true
            mt_run_until(() -> mt_all_show(mpi.views, "combined-key"), win)

            # Output of the hidden ranks is kept, and the primary rank can be changed while combined.
            @test MT_GUI.set_primary_tab!(win, tab.id, " 0 ") == ""
            @test [v.session.visible for v in mpi.views] == fill(false, 5)
            @test mpi.props["combinedTitle"] == "Combined output, primary rank 0"
            @test startswith(mpi.props["routing"], "Combined output, primary rank 0")
            @test mt_all_show(mpi.views, "combined-key")

            # Back to separate panes: the earlier zoom and selection apply again.
            MT_GUI.set_mode_tab!(win, tab.id, "separate")
            @test mpi.mode === :separate
            @test win.props["mode"] == "separate"
            @test [v.session.visible for v in mpi.views] == [false, false, false, true, false]
            @test [v.rank for v in MT_GUI.route_targets(mpi)] == [3]
            MT_GUI.reset_selection!(win, mpi)
            @test all(v.session.visible for v in mpi.views)
            @test mpi.props["single"] == false
            @test mpi.props["routing"] == "Input goes to pane 4"
            @test mt_all_show(mpi.views, "combined-key")
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "Mode: an invalid primary rank or mode is an error and changes nothing" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS)
        try
            mpi = md_start!(win)
            tab = only(t for t in win.tabs.tabs if t.kind === :mpi)
            for text in ("5", "-1", "", "x", "1.5", "99999999999999999999")
                msg = MT_GUI.set_primary_tab!(win, tab.id, text)
                @test msg != ""
                @test mpi.primary == 0
            end
            @test occursin("0 to 4", MT_GUI.set_primary_tab!(win, tab.id, "5"))
            @test occursin("not a whole number", MT_GUI.set_primary_tab!(win, tab.id, "x"))
            @test_throws "is not one of the 5 ranks" MT_GUI.set_primary!(win, mpi, 5)
            @test_throws "is not one of the 5 ranks" MT_GUI.set_primary!(win, mpi, -1)
            @test mpi.primary == 0
            @test_throws "unknown mode" MT_GUI.set_mode_tab!(win, tab.id, "merged")
            @test mpi.mode === :separate
            @test win.props["primaryRank"] == 0
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "Mode: the menu follows the selected tab and is off for a REPL tab" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS)
        try
            mpi = md_start!(win)
            tab = only(t for t in win.tabs.tabs if t.kind === :mpi)
            MT_GUI.set_primary_tab!(win, tab.id, "3")
            MT_GUI.set_mode_tab!(win, tab.id, "combined")

            MT_GUI.new_tab!(win)
            repl_tab = only(t for t in win.tabs.tabs if t.kind === :repl)
            @test win.props["modeEnabled"] == false
            @test win.props["primaryCount"] == 0
            @test_throws "not an MPI tab" MT_GUI.set_mode_tab!(win, repl_tab.id, "combined")
            @test_throws "not an MPI tab" MT_GUI.set_primary_tab!(win, repl_tab.id, "0")

            MT_GUI.select_tab!(win, tab.id)
            @test win.props["modeEnabled"] == true
            @test win.props["mode"] == "combined"
            @test win.props["primaryRank"] == 3
            @test win.props["primaryCount"] == 4
            @test [v.session.visible for v in mpi.views] == fill(false, 4)

            # Each MPI tab keeps its own state.
            MT_GUI.open_mpi_tab!(win, 2)
            other = last(win.tabs.tabs).state
            @test other !== mpi
            @test win.props["mode"] == "separate"
            @test win.props["primaryCount"] == 2
            MT_GUI.select_tab!(win, tab.id)
            @test win.props["mode"] == "combined"
            @test other.mode === :separate && other.primary == 0
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "Rank group preview: the ranks a specification matches, or the error for it" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS)
        try
            md_start!(win)
            tab = only(t for t in win.tabs.tabs if t.kind === :mpi)
            @test MT_GUI.rank_spec_preview(win, tab.id, "0,2,3-4") == "matches:0, 2, 3, 4"
            @test MT_GUI.rank_spec_preview(win, tab.id, ">2") == "matches:3, 4"
            @test MT_GUI.rank_spec_preview(win, tab.id, "7") == "error:7 in \"7\" is not a rank of this MPI tab: " *
                "ranks are 0 to 4"
            @test startswith(MT_GUI.rank_spec_preview(win, tab.id, ""), "error:enter ranks")
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end
