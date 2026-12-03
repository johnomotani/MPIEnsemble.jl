# The Rearrange panes state of an MPI tab (Gui.jl): the block of each rank pane and each group pane, the placement that QML
# reads from their properties, and the mode checks. Driven without QML, with the helpers of test_mpi_tab.jl. The layout
# rules are tested in test_pane_layout.jl.

function ra_start!(win)
    MT_GUI.open_mpi_tab!(win)
    mpi = mt_mpi(win)
    mt_run_until(() -> mpi.status !== :starting, win)
    mt_size!(win)
    mt_run_until(() -> all(occursin("resize 25 100", mt_text(v)) for v in mpi.views), win)
    return mpi
end

ra_cell(view) = (view.props["gridRow"], view.props["gridColumn"], view.props["gridRowSpan"], view.props["gridColumnSpan"])
ra_mpi_tab(win) = only(t for t in win.tabs.tabs if t.kind === :mpi)

# Whether no two panes of `layout` share a block.
function ra_disjoint(layout)
    for i in eachindex(layout), j in eachindex(layout)
        i < j || continue
        a, b = layout[i], layout[j]
        (a.row < b.row + b.rows && b.row < a.row + a.rows && a.col < b.col + b.cols && b.col < a.col + a.cols) && return false
    end
    return true
end

@testset "Rearrange: panes start in the grid, and each pane's props give its block" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS)
        try
            mpi = ra_start!(win)
            @test mpi.rearranging == false
            @test win.props["rearranging"] == false
            @test mpi.layout == MT_GUI.PaneLayout.default_layout(5, 3)
            @test mpi.props["columns"] == 3
            # Zero-based, for GridLayout: rank 4 is at row 1, column 1.
            @test [ra_cell(v) for v in mpi.views] == [(0, 0, 1, 1), (0, 1, 1, 1), (0, 2, 1, 1), (1, 0, 1, 1), (1, 1, 1, 1)]
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "Rearrange: a move is refused unless Rearrange panes is ticked" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS)
        try
            mpi = ra_start!(win)
            @test_throws "can be moved only while Rearrange panes is ticked" MT_GUI.resize_rank!(mpi, 4, 1, 2)
            @test_throws "can be moved only while Rearrange panes is ticked" MT_GUI.move_rank!(mpi, 0, 3)
            @test mpi.layout == MT_GUI.PaneLayout.default_layout(5, 3)
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "Rearrange: ticking the item sets the menu's state and the tab's property" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS)
        try
            mpi = ra_start!(win)
            MT_GUI.set_rearranging!(win, mpi, true)
            @test mpi.rearranging
            @test mpi.props["rearranging"] == true
            @test win.props["rearranging"] == true
            MT_GUI.set_rearranging!(win, mpi, false)
            @test !mpi.rearranging
            @test win.props["rearranging"] == false
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "Rearrange: a resize pushes the panes it covers, and a chain of them shifts along" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS)
        try
            mpi = ra_start!(win)
            MT_GUI.set_rearranging!(win, mpi, true)
            # Rank 4 is at (2, 2), and block (2, 3) is free, so it grows without pushing anything.
            MT_GUI.resize_rank!(mpi, 4, 1, 2)
            @test mpi.layout[5] == MT_GUI.PaneLayout.Cell(2, 2, 1, 2)
            @test ra_cell(mpi.views[5]) == (1, 1, 1, 2)
            # Rank 2 grows down over block (2, 3), which rank 4 covers. Rank 4 moves to (3, 1), below the grid.
            MT_GUI.resize_rank!(mpi, 2, 2, 1)
            @test mpi.layout[3] == MT_GUI.PaneLayout.Cell(1, 3, 2, 1)
            @test mpi.layout[5] == MT_GUI.PaneLayout.Cell(3, 1, 1, 2)
            @test ra_cell(mpi.views[5]) == (2, 0, 1, 2)
            @test mpi.grid_columns == 3
            @test ra_disjoint(mpi.layout)
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "Rearrange: a resize past the last column widens the grid, and the layout stays disjoint" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS)
        try
            mpi = ra_start!(win)
            MT_GUI.set_rearranging!(win, mpi, true)
            MT_GUI.resize_rank!(mpi, 0, 1, 4)
            @test mpi.layout[1] == MT_GUI.PaneLayout.Cell(1, 1, 1, 4)
            @test mpi.grid_columns == 4
            @test mpi.props["columns"] == 4
            @test ra_disjoint(mpi.layout)
            @test length(mpi.layout) == 5
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "Rearrange: a move takes the place of another pane, and the panes in its way shift along" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS)
        try
            mpi = ra_start!(win)
            MT_GUI.set_rearranging!(win, mpi, true)
            # Rank 4 moves onto rank 0's place. Rank 0 is pushed into the block that rank 4 has left, (2, 2), which is
            # empty, so no other rank moves.
            MT_GUI.move_rank!(mpi, 4, 0)
            @test mpi.layout == [MT_GUI.PaneLayout.Cell(2, 2, 1, 1), MT_GUI.PaneLayout.Cell(1, 2, 1, 1),
                MT_GUI.PaneLayout.Cell(1, 3, 1, 1), MT_GUI.PaneLayout.Cell(2, 1, 1, 1), MT_GUI.PaneLayout.Cell(1, 1, 1, 1)]
            @test ra_cell(mpi.views[5]) == (0, 0, 1, 1)
            @test ra_cell(mpi.views[1]) == (1, 1, 1, 1)
            @test mpi.grid_columns == 3
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "Rearrange groups: the default grid is about square, and each group's properties give its block" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS)
        try
            mpi = ra_start!(win)
            tab_id = ra_mpi_tab(win).id
            @test MT_GUI.add_rank_group!(win, tab_id, "0,1") == ""
            @test MT_GUI.add_rank_group!(win, tab_id, "2") == ""
            @test MT_GUI.add_rank_group!(win, tab_id, "3") == ""
            @test mpi.group_layout === nothing
            @test mpi.props["groupColumns"] == 2
            @test [(g.props["gridRow"], g.props["gridColumn"]) for g in mpi.groups] == [(0, 0), (0, 1), (1, 0)]
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "Rearrange groups: a resize pushes the groups it covers, and a move shifts a chain of them" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS)
        try
            mpi = ra_start!(win)
            tab_id = ra_mpi_tab(win).id
            MT_GUI.add_rank_group!(win, tab_id, "0,1")
            MT_GUI.add_rank_group!(win, tab_id, "2")
            MT_GUI.add_rank_group!(win, tab_id, "3")
            g1, g2, g3 = (g.id for g in mpi.groups)
            MT_GUI.set_rearranging!(win, mpi, true)
            # Group 1 grows over group 2, which fills the empty block (2, 2). Group 3 stays where it is.
            MT_GUI.resize_group!(mpi, g1, 1, 2)
            @test mpi.group_layout == [MT_GUI.PaneLayout.Cell(1, 1, 1, 2), MT_GUI.PaneLayout.Cell(2, 2, 1, 1),
                MT_GUI.PaneLayout.Cell(2, 1, 1, 1)]
            @test mpi.group_columns == 2
            @test (mpi.groups[2].props["gridRow"], mpi.groups[2].props["gridColumn"]) == (1, 1)
            @test mpi.groups[1].props["gridColumnSpan"] == 2
            # Group 3 moves onto group 1's place. Group 1 is two blocks wide, so it moves to (2, 1), and group 2 fills the
            # block (1, 2), which is free.
            MT_GUI.move_group!(mpi, g3, g1)
            @test mpi.group_layout == [MT_GUI.PaneLayout.Cell(2, 1, 1, 2), MT_GUI.PaneLayout.Cell(1, 2, 1, 1),
                MT_GUI.PaneLayout.Cell(1, 1, 1, 1)]
            @test ra_disjoint(mpi.group_layout)
            # A new group goes to the first free block in a grid made wide enough for it.
            @test MT_GUI.add_rank_group!(win, tab_id, "4") == ""
            @test length(mpi.group_layout) == 4
            @test mpi.group_layout[4] == MT_GUI.PaneLayout.Cell(1, 3, 1, 1)
            @test mpi.group_columns == 3
            # Removing every group returns the tab to the count-based grid.
            for id in [g.id for g in mpi.groups]
                MT_GUI.remove_rank_group!(win, tab_id, id)
            end
            @test mpi.group_layout === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "Rearrange: a rank pane cannot be moved in the groups mode, and a group cannot in the separate mode" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS)
        try
            mpi = ra_start!(win)
            tab_id = ra_mpi_tab(win).id
            MT_GUI.add_rank_group!(win, tab_id, "0,1")
            MT_GUI.set_rearranging!(win, mpi, true)
            @test_throws "the rank panes of this tab can be moved only in the separate mode" MT_GUI.resize_rank!(mpi, 0, 1, 2)
            MT_GUI.set_mode!(win, mpi, :separate)
            @test_throws "the group panes of this tab can be moved only in the groups mode" MT_GUI.resize_group!(mpi, mpi.groups[1].id, 1, 2)
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "Rearrange: a pane can move into an empty block" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS)
        try
            mpi = ra_start!(win)
            MT_GUI.set_rearranging!(win, mpi, true)
            # Rank 0 moves to the empty block at zero-based row 1, column 2, which is block (2, 3). Nothing is pushed.
            MT_GUI.move_rank_to!(mpi, 0, 1, 2)
            @test mpi.layout == [MT_GUI.PaneLayout.Cell(2, 3, 1, 1), MT_GUI.PaneLayout.Cell(1, 2, 1, 1),
                MT_GUI.PaneLayout.Cell(1, 3, 1, 1), MT_GUI.PaneLayout.Cell(2, 1, 1, 1), MT_GUI.PaneLayout.Cell(2, 2, 1, 1)]
            @test ra_cell(mpi.views[1]) == (1, 2, 1, 1)
            @test mpi.grid_columns == 3
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "Reset layout: the rank panes and the group panes return to the default placement" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS)
        try
            mpi = ra_start!(win)
            tab_id = ra_mpi_tab(win).id
            default = MT_GUI.PaneLayout.default_layout(5, 3)
            @test mpi.props["canResetLayout"] == true
            MT_GUI.set_rearranging!(win, mpi, true)
            MT_GUI.move_rank!(mpi, 4, 0)
            @test mpi.layout != default

            # The Reset layout shortcut is F4, and it works from a rank pane.
            @test rs_press(win, MPIEnsemble.KeyMap.KEY_F1 + 3)
            @test mpi.layout == default
            @test mpi.grid_columns == 3
            @test ra_cell(mpi.views[5]) == (1, 1, 1, 1)

            # The button does the same, and a placement that was already the default is left as it is.
            MT_GUI.resize_rank!(mpi, 0, 2, 2)
            @test MT_GUI.reset_layout_tab!(win, tab_id) === nothing
            @test mpi.layout == default
            @test MT_GUI.reset_layout_tab!(win, tab_id) === nothing
            @test mpi.layout == default

            # In the groups mode the groups return to the default grid, and the rank panes are not changed.
            MT_GUI.add_rank_group!(win, tab_id, "0,1")
            MT_GUI.add_rank_group!(win, tab_id, "2")
            MT_GUI.add_rank_group!(win, tab_id, "3,4")
            g1 = mpi.groups[1].id
            MT_GUI.resize_group!(mpi, g1, 1, 2)
            @test mpi.group_layout !== nothing
            @test mpi.mode === :groups
            @test_throws "the rank panes of this tab can be moved only in the separate mode" MT_GUI.resize_rank!(mpi, 0, 1, 2)
            rank_layout = copy(mpi.layout)
            @test rs_press(win, MPIEnsemble.KeyMap.KEY_F1 + 3)
            @test mpi.group_layout === nothing
            @test mpi.props["groupColumns"] == 2
            @test mpi.layout == rank_layout
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end
