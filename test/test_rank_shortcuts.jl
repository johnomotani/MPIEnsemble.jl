# The Select and Zoom shortcuts of an MPI tab, with the pane-number entry (Gui.shortcut_key_pane!), run on a job
# of 12 ranks so that two-digit pane numbers are used. The helpers are those of test_mpi_tab.jl. The fake ranks echo their input.

const RS_F1 = MPIEnsemble.KeyMap.KEY_F1
const RS_F2 = MPIEnsemble.KeyMap.KEY_F1 + 1
const RS_F3 = MPIEnsemble.KeyMap.KEY_F1 + 2
const RS_CTRL = MPIEnsemble.KeyMap.MOD_CTRL
const RS_RETURN = MPIEnsemble.KeyMap.KEY_RETURN
const RS_ESCAPE = MPIEnsemble.KeyMap.KEY_ESCAPE
const RS_BACKSPACE = MPIEnsemble.KeyMap.KEY_BACKSPACE
const RS_NRANKS = 12

rs_digit(d::Integer) = 0x30 + d

# Press a key in the focused rank pane of the MPI tab of `win`, as Pane.qml does before it sends the key. Returns
# whether the key was handled. The focused pane is the first one, as the tab starts with the focus there.
rs_press(win, key, modifiers = 0) = MT_GUI.shortcut_key_pane!(win, mt_mpi(win).views[1], key, modifiers)

# Type each digit of `digits` (a String), then press Enter.
function rs_enter_number(win, digits::AbstractString)
    for c in digits
        rs_press(win, rs_digit(parse(Int, c))) || error("digit $c was not handled")
    end
    return rs_press(win, RS_RETURN)
end

# Open an MPI tab of `RS_NRANKS` ranks in `win` and wait until its panes are sized and running.
function rs_start!(win)
    MT_GUI.open_mpi_tab!(win)
    mpi = mt_mpi(win)
    mt_run_until(() -> mpi.status !== :starting, win)
    mt_size!(win)
    mt_run_until(() -> all(occursin("resize 25 100", mt_text(v)) for v in mpi.views), win)
    return mpi
end

# The bar's text as QML shows it: the prompt and error while the entry is open, else the job's message.
rs_bar(mpi) = mpi.props["entry"] == "" ? "" : mpi.props["entry"] * (mpi.props["entryError"] == "" ? "" :
    "  " * mpi.props["entryError"])

@testset "MPI shortcuts: Select, then a 1-digit number, then Enter toggles that pane's Select box" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS)
        try
            mpi = rs_start!(win)
            @test rs_press(win, RS_F1)
            @test mpi.entry == MPIEnsemble.RankEntry.Entry(:select, "")
            @test occursin("Select pane: ", mpi.props["entry"])
            @test rs_press(win, rs_digit(3))
            @test occursin("Select pane: 3  (Enter applies", mpi.props["entry"])
            @test rs_press(win, RS_RETURN)
            # The same state as the Select button of pane 3 gives.
            @test mpi.selected == Set([3])
            @test mpi.entry === nothing
            @test mpi.props["entry"] == ""
            @test mpi.props["entryError"] == ""
            @test [v.props["selected"] for v in mpi.views] == [i == 3 for i in 0:(RS_NRANKS - 1)]
            @test [v.props["dimmed"] for v in mpi.views] == [i != 3 for i in 0:(RS_NRANKS - 1)]
            # The same shortcut sequence toggles it again, which clears the selection.
            @test rs_press(win, RS_F1) && rs_press(win, rs_digit(3)) && rs_press(win, RS_RETURN)
            @test isempty(mpi.selected)
            @test [v.props["selected"] for v in mpi.views] == fill(false, RS_NRANKS)
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end

@testset "MPI shortcuts: Select, number, Enter adds or removes a pane from the selection" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS)
        try
            mpi = rs_start!(win)
            @test rs_press(win, RS_F1) && rs_enter_number(win, "1")
            @test rs_press(win, RS_F1) && rs_enter_number(win, "10")
            @test mpi.selected == Set([1, 10])
            @test [v.rank for v in MT_GUI.route_targets(mpi)] == [1, 10]
            @test mpi.props["routing"] == "Input goes to panes 1 and 10"
            @test [v.props["selected"] for v in mpi.views] == [i in (1, 10) for i in 0:(RS_NRANKS - 1)]
            @test [v.props["dimmed"] for v in mpi.views] == [!(i in (1, 10)) for i in 0:(RS_NRANKS - 1)]

            # The same sequence for pane 1 removes it, and the other selected pane stays selected.
            @test rs_press(win, RS_F1) && rs_enter_number(win, "1")
            @test mpi.selected == Set([10])
            @test mpi.props["routing"] == "Input goes to pane 10"
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end

@testset "MPI shortcuts: Zoom, then a 2-digit number, then Enter zooms that pane, and again unzooms it" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS)
        try
            mpi = rs_start!(win)
            @test rs_press(win, RS_F2)
            @test rs_press(win, rs_digit(1))
            @test rs_press(win, rs_digit(1))
            @test occursin("Zoom pane: 11", mpi.props["entry"])
            @test rs_press(win, RS_RETURN)
            @test mpi.zoomed == 11
            @test mpi.props["zoomed"] == true
            @test [v.props["zoomHidden"] for v in mpi.views] == [i != 11 for i in 0:(RS_NRANKS - 1)]
            @test mpi.props["entry"] == ""
            @test rs_press(win, RS_F2) && rs_enter_number(win, "11")
            @test mpi.zoomed === nothing
            @test [v.props["zoomHidden"] for v in mpi.views] == fill(false, RS_NRANKS)
            # A 2-digit Select number that starts with 1 selects that pane, and not pane 1.
            @test rs_press(win, RS_F1) && rs_enter_number(win, "10")
            @test mpi.selected == Set([10])
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end

@testset "MPI shortcuts: a number that names no pane is an error, and the entry stays open" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS)
        try
            mpi = rs_start!(win)
            @test rs_press(win, RS_F2)
            @test rs_press(win, rs_digit(1))
            @test rs_press(win, rs_digit(2))
            @test rs_press(win, RS_RETURN)
            @test mpi.entry == MPIEnsemble.RankEntry.Entry(:zoom, "12")
            @test mpi.entry_error == "There is no pane 12. This MPI tab has panes 0 to 11."
            @test occursin("There is no pane 12.", rs_bar(mpi))
            @test mpi.zoomed === nothing
            # Backspace corrects the number, and Enter then applies it.
            @test rs_press(win, RS_BACKSPACE)
            @test mpi.entry == MPIEnsemble.RankEntry.Entry(:zoom, "1")
            @test mpi.entry_error === nothing
            @test rs_press(win, rs_digit(1))
            @test rs_press(win, RS_RETURN)
            @test mpi.zoomed == 11
            @test mpi.entry === nothing
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end

@testset "MPI shortcuts: an empty entry and a non-digit key are errors, and Escape cancels" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS)
        try
            mpi = rs_start!(win)
            @test rs_press(win, RS_F1)
            @test rs_press(win, RS_RETURN)
            @test mpi.entry == MPIEnsemble.RankEntry.Entry(:select, "")
            @test mpi.entry_error == "Type a pane number before Enter."
            @test rs_press(win, 0x61)
            @test mpi.entry_error == "Type a pane number, then Enter. Escape cancels."
            @test mpi.entry == MPIEnsemble.RankEntry.Entry(:select, "")
            @test rs_press(win, RS_ESCAPE)
            @test mpi.entry === nothing
            @test mpi.entry_error === nothing
            @test mpi.props["entry"] == ""
            @test mpi.props["entryError"] == ""
            @test isempty(mpi.selected)
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end

@testset "MPI shortcuts: the same shortcut cancels the entry, and the other one switches the action" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS)
        try
            mpi = rs_start!(win)
            @test rs_press(win, RS_F1) && rs_press(win, rs_digit(4))
            @test rs_press(win, RS_F1)
            @test mpi.entry === nothing
            @test isempty(mpi.selected)
            @test rs_press(win, RS_F1) && rs_press(win, rs_digit(4))
            @test rs_press(win, RS_F2)
            @test mpi.entry == MPIEnsemble.RankEntry.Entry(:zoom, "")
            @test occursin("Zoom pane: ", mpi.props["entry"])
            @test rs_enter_number(win, "4")
            @test mpi.zoomed == 4
            @test isempty(mpi.selected)
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end

@testset "MPI shortcuts: no key of the entry reaches a rank" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS)
        try
            mpi = rs_start!(win)
            @test rs_press(win, RS_F1)
            for key in (rs_digit(7), 0x78, 0x41, RS_BACKSPACE, RS_ESCAPE)
                @test rs_press(win, key)
            end
            @test mpi.entry === nothing
            # The fake ranks echo the keys that reach them. The probe is sent after the entry's keys, so an
            # entry key that had reached the ranks would be echoed before it. The resize text has no 7 or x.
            @test MT_GUI.key_input!(win, mpi.views[1], 0, "probe-ok", 0) === true
            mt_run_until(() -> mt_all_show(mpi.views, "probe-ok"), win)
            @test all(!occursin("7", mt_text(v)) && !occursin("x", mt_text(v)) for v in mpi.views)
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end

@testset "MPI shortcuts: a key that is not a shortcut is not handled outside the entry" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS)
        try
            mpi = rs_start!(win)
            @test rs_press(win, 0x41) === false
            @test rs_press(win, rs_digit(1)) === false
            @test rs_press(win, RS_F1 + 4) === false
            @test mpi.entry === nothing
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end

@testset "MPI shortcuts: a serial REPL pane handles none of the keys" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS)
        try
            MT_GUI.new_tab!(win)
            mpi = rs_start!(win)
            repl = win.tabs.tabs[1].state
            MT_GUI.pane_sized!(repl, 400, 800, 8, 16)
            @test MT_GUI.mpi_tab_of(win, repl) === nothing
            @test MT_GUI.shortcut_key_pane!(win, repl, RS_F1, 0) === false
            @test MT_GUI.shortcut_key_pane!(win, repl, RS_F1 + 1, 0) === false
            @test MT_GUI.shortcut_key_pane!(win, repl, rs_digit(1), 0) === false
            @test MT_GUI.shortcut_key_pane!(win, repl, RS_RETURN, 0) === false
            @test mpi.entry === nothing
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end

@testset "MPI shortcuts: a changed shortcut applies without a restart" begin
    root = mktempdir()
    @assert Base.current_project(root) === nothing
    global_file = joinpath(root, "config", "mpiensemble.toml")
    locations = MPIEnsemble.Settings.Locations(global_file = global_file,
        project = MPIEnsemble.Settings.LocalProject(nothing, "test: no project"))
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS, locations = locations)
        try
            mpi = rs_start!(win)
            mkpath(dirname(global_file))
            write(global_file, "[shortcuts]\nselect = \"Ctrl+K\"\n")
            MT_GUI.reload_shortcuts!(win)
            @test rs_press(win, RS_F1) === false
            @test rs_press(win, 0x4b, MPIEnsemble.KeyMap.MOD_CTRL) === true
            @test mpi.entry == MPIEnsemble.RankEntry.Entry(:select, "")
            @test rs_enter_number(win, "2")
            @test mpi.selected == Set([2])
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end

@testset "MPI shortcuts: Reset clears one selected rank, and typing then reaches every rank" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS)
        try
            mpi = rs_start!(win)
            @test rs_press(win, RS_F1) && rs_enter_number(win, "3")
            @test mpi.selected == Set([3])
            @test mpi.props["canReset"] == true
            # Reset acts at once, with no pane number, and the key is handled, so no rank receives it.
            @test rs_press(win, RS_F3) === true
            @test isempty(mpi.selected)
            @test mpi.entry === nothing
            @test mpi.props["canReset"] == false
            @test mpi.props["routing"] == ""
            @test [v.props["selected"] for v in mpi.views] == fill(false, RS_NRANKS)
            @test [v.props["dimmed"] for v in mpi.views] == fill(false, RS_NRANKS)
            @test MT_GUI.key_input!(win, mpi.views[1], 0, "reset-typed", 0) === true
            mt_run_until(() -> mt_all_show(mpi.views, "reset-typed"), win)
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end

@testset "MPI shortcuts: Reset clears several selected ranks, and a paste then reaches every rank" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS)
        try
            mpi = rs_start!(win)
            @test rs_press(win, RS_F1) && rs_enter_number(win, "1")
            @test rs_press(win, RS_F1) && rs_enter_number(win, "10")
            @test mpi.selected == Set([1, 10])
            @test rs_press(win, RS_F3) === true
            @test isempty(mpi.selected)
            @test mpi.props["routing"] == ""
            @test [v.props["dimmed"] for v in mpi.views] == fill(false, RS_NRANKS)
            @test MT_GUI.paste_input!(win, mpi.views[1], "reset-pasted") === true
            mt_run_until(() -> mt_all_show(mpi.views, "reset-pasted"), win)
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end

@testset "MPI shortcuts: Reset during a pane-number entry cancels it and clears the selection" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS)
        try
            mpi = rs_start!(win)
            @test rs_press(win, RS_F1) && rs_enter_number(win, "2")
            @test mpi.selected == Set([2])
            # Start a Zoom entry with a digit typed, then press Reset: the entry ends, and so does the selection.
            @test rs_press(win, RS_F2) && rs_press(win, rs_digit(5))
            @test mpi.entry == MPIEnsemble.RankEntry.Entry(:zoom, "5")
            @test rs_press(win, RS_F3) === true
            @test mpi.entry === nothing
            @test mpi.entry_error === nothing
            @test mpi.props["entry"] == ""
            @test mpi.props["entryError"] == ""
            @test isempty(mpi.selected)
            @test mpi.zoomed === nothing
            # The digit that followed is no longer part of an entry, so it reaches the pane as typed input.
            @test rs_press(win, rs_digit(5)) === false
            @test mpi.entry === nothing
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end

@testset "MPI shortcuts: Reset during a zoom ends the zoom and keeps the selection, then clears it" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS)
        try
            mpi = rs_start!(win)
            @test rs_press(win, RS_F1) && rs_enter_number(win, "3")
            @test rs_press(win, RS_F2) && rs_enter_number(win, "5")
            @test mpi.zoomed == 5
            @test mpi.selected == Set([3])
            @test rs_press(win, RS_F3) === true
            @test mpi.zoomed === nothing
            @test mpi.selected == Set([3])
            @test mpi.props["routing"] == "Input goes to pane 3"
            @test [v.props["zoomHidden"] for v in mpi.views] == fill(false, RS_NRANKS)
            @test rs_press(win, RS_F3) === true
            @test isempty(mpi.selected)
            @test mpi.props["canReset"] == false
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end

@testset "MPI shortcuts: Reset with nothing selected is harmless and gives no error" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS)
        try
            mpi = rs_start!(win)
            @test isempty(mpi.selected)
            @test rs_press(win, RS_F3) === true
            @test isempty(mpi.selected)
            @test mpi.entry === nothing
            @test mpi.props["entryError"] == ""
            @test mpi.props["routing"] == ""
            @test mpi.props["canReset"] == false
            @test [v.props["dimmed"] for v in mpi.views] == fill(false, RS_NRANKS)
            # Repeated presses change nothing.
            @test rs_press(win, RS_F3) === true
            @test isempty(mpi.selected)
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end

@testset "MPI shortcuts: a changed Reset shortcut applies, and the default F3 no longer resets" begin
    root = mktempdir()
    @assert Base.current_project(root) === nothing
    global_file = joinpath(root, "config", "mpiensemble.toml")
    locations = MPIEnsemble.Settings.Locations(global_file = global_file,
        project = MPIEnsemble.Settings.LocalProject(nothing, "test: no project"))
    mt_with() do
        win = MT_GUI.WindowState("", nothing, RS_NRANKS; launch_options = MT_OPTIONS, locations = locations)
        try
            mpi = rs_start!(win)
            mkpath(dirname(global_file))
            write(global_file, "[shortcuts]\nreset = \"Ctrl+T\"\n")
            MT_GUI.reload_shortcuts!(win)
            @test rs_press(win, RS_F1) && rs_enter_number(win, "4")
            @test mpi.selected == Set([4])
            # F3 is no longer a shortcut, so it is not handled, and the selection stays.
            @test rs_press(win, RS_F3) === false
            @test mpi.selected == Set([4])
            @test rs_press(win, 0x54, RS_CTRL) === true
            @test isempty(mpi.selected)
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
end
