# Rank groups of an MPI tab in a window (Gui.jl): the groups added from rank specifications, the rows of their group
# panes, and the groups mode. Uses the helpers of test_combined_pane.jl, which must be included first.

# The text of the rows of a group pane, without markup.
rg_rows(group) = cp_text(Base.values(group.rows)[])

# Whether every view of the groups of `mpi` has read its logs and published its rows.
rg_settled(mpi) = all(g.view !== nothing && CP.backlog(g.view) == 0 && g.view.dirty == typemax(Int) for g in mpi.groups)

@testset "rank groups in a window: three groups, their rows, and the groups mode" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS)
        try
            mpi = cpw_start!(win)
            tab = only(t for t in win.tabs.tabs if t.kind === :mpi)
            block(r) = join(("common $i" for i in 1:30), "\r\n") * "\r\n" * (r == 2 ? "own 2\r\n" : "") *
                join(("tail $i" for i in 1:30), "\r\n") * "\r\n"
            for r in 0:3
                cpw_send!(mpi, r, block(r))
            end
            mt_run_until(() -> all(length(v.session.log) >= 30 for v in mpi.views), win)

            @test MT_GUI.add_rank_group!(win, tab.id, "0,2") == ""
            @test MT_GUI.add_rank_group!(win, tab.id, "3") == ""
            @test MT_GUI.add_rank_group!(win, tab.id, ">1") == ""
            @test mpi.mode === :groups
            @test mpi.props["groupMode"] == true
            @test [g.ranks for g in mpi.groups] == [[0, 2], [3], [2, 3]]
            @test [g.title for g in mpi.groups] == ["Group 1: ranks 0, 2", "Group 2: ranks 3", "Group 3: ranks 2, 3"]
            @test length(mpi.group_list) == 3
            # The rank panes are hidden while the groups are shown.
            @test all(MT_GUI.zoom_hides(mpi, v) for v in mpi.views)

            mt_run_until(() -> rg_settled(mpi), win)
            first_group = rg_rows(mpi.groups[1])[1:mpi.groups[1].view.nentries]
            @test count(==("common 1"), first_group) == 1
            # The line of rank 2 alone is labelled, since the group's primary is rank 0.
            @test "[2] own 2" in first_group
            second_group = rg_rows(mpi.groups[2])[1:mpi.groups[2].view.nentries]
            @test "common 1" in second_group
            @test !any(startswith(line, "[") for line in second_group)
            third_group = rg_rows(mpi.groups[3])[1:mpi.groups[3].view.nentries]
            @test "own 2" in third_group

            # Output that arrives later reaches the groups that include its rank.
            cpw_send!(mpi, 3, "late 3\r\n" * join(("fill $i" for i in 1:30), "\r\n") * "\r\n")
            mt_run_until(() -> "late 3" in rg_rows(mpi.groups[2]), win)
            @test "late 3" in rg_rows(mpi.groups[2])
            @test !any(contains("late 3"), rg_rows(mpi.groups[1]))

            # Switching back to the separate mode shows the rank panes again, and keeps the groups.
            MT_GUI.set_mode_tab!(win, tab.id, "separate")
            @test mpi.props["groupMode"] == false
            @test !any(MT_GUI.zoom_hides(mpi, v) for v in mpi.views)
            @test length(mpi.groups) == 3
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "rank groups in a window: a specification that does not parse adds no group" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS)
        try
            mpi = cpw_start!(win)
            tab = only(t for t in win.tabs.tabs if t.kind === :mpi)
            @test MT_GUI.add_rank_group!(win, tab.id, "9") ==
                  "9 in \"9\" is not a rank of this MPI tab: ranks are 0 to 3"
            @test MT_GUI.add_rank_group!(win, tab.id, "") == "enter ranks, for example 0,2, 3-5 or >0"
            @test isempty(mpi.groups)
            @test mpi.mode === :separate
            @test length(mpi.group_list) == 0
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end
