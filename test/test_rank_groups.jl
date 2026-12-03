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
            @test [g.title for g in mpi.groups] == ["Ranks 0, 2", "Ranks 3", "Ranks 2, 3"]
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

@testset "rank groups in a window: keys and pastes go to the ranks of the selected group panes, and a line ends a barrier" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS)
        try
            mpi = cpw_start!(win)
            MT_GUI.add_rank_group!(win, only(t.id for t in win.tabs.tabs if t.kind === :mpi), "0,2")
            MT_GUI.add_rank_group!(win, only(t.id for t in win.tabs.tabs if t.kind === :mpi), "3")
            tab_id = only(t.id for t in win.tabs.tabs if t.kind === :mpi)
            pair, single = mpi.groups
            mt_run_until(() -> all(length(v.session.log) >= 0 for v in mpi.views) && rg_settled(mpi), win)

            # Without a selection, a key goes to every rank, as in the separate mode.
            @test MT_GUI.group_key!(win, tab_id, pair.id, 0, "all-key", 0) === true
            mt_run_until(() -> all(occursin("all-key", mt_text(v)) for v in mpi.views), win)

            # Selecting the pair sends a key to both of its ranks, and not to the other ranks.
            MT_GUI.toggle_group_selection_tab!(win, tab_id, pair.id)
            @test MT_GUI.group_key!(win, tab_id, pair.id, 0, "pair-key", 0) === true
            mt_run_until(() -> occursin("pair-key", mt_text(mpi.views[1])) && occursin("pair-key", mt_text(mpi.views[3])),
                win)
            @test !occursin("pair-key", mt_text(mpi.views[2]))
            @test !occursin("pair-key", mt_text(mpi.views[4]))

            # Input that ends a line is a barrier of the group that received it, and of no other group.
            before_single = length(single.barriers)
            @test MT_GUI.group_key!(win, tab_id, pair.id, 0x01000004, "\r", 0) === true
            @test length(pair.barriers) == 1
            @test length(single.barriers) == before_single

            # Selecting the single group instead moves the input to rank 3.
            MT_GUI.toggle_group_selection_tab!(win, tab_id, pair.id)
            MT_GUI.toggle_group_selection_tab!(win, tab_id, single.id)
            @test MT_GUI.group_paste!(win, tab_id, single.id, "pasted-text") === true
            mt_run_until(() -> occursin("pasted-text", mt_text(mpi.views[4])), win)
            @test !occursin("pasted-text", mt_text(mpi.views[1]))
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "rank groups in a window: removing a group removes its pane, and the last one leaves the groups mode" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS)
        try
            mpi = cpw_start!(win)
            tab_id = only(t.id for t in win.tabs.tabs if t.kind === :mpi)
            MT_GUI.add_rank_group!(win, tab_id, "0,2")
            MT_GUI.add_rank_group!(win, tab_id, "3")
            first, second = mpi.groups

            MT_GUI.remove_rank_group!(win, tab_id, first.id)
            @test [g.id for g in mpi.groups] == [second.id]
            @test length(mpi.group_list) == 1
            @test mpi.mode === :groups
            @test MT_GUI.group_key!(win, tab_id, first.id, 0, "gone", 0) === false
            # Removing a group twice changes nothing.
            MT_GUI.remove_rank_group!(win, tab_id, first.id)
            @test [g.id for g in mpi.groups] == [second.id]

            MT_GUI.remove_rank_group!(win, tab_id, second.id)
            @test isempty(mpi.groups)
            @test length(mpi.group_list) == 0
            @test mpi.mode === :separate
            @test mpi.props["groupMode"] == false
            @test !any(MT_GUI.zoom_hides(mpi, v) for v in mpi.views)
            # A group added afterwards gets a new id.
            @test MT_GUI.add_rank_group!(win, tab_id, "1") == ""
            @test only(mpi.groups).id == 3
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "rank groups in a window: a restart rebuilds the groups from the new logs" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS)
        try
            mpi = cpw_start!(win)
            tab = only(t for t in win.tabs.tabs if t.kind === :mpi)
            MT_GUI.add_rank_group!(win, tab.id, "0,2")
            mt_run_until(() -> rg_settled(mpi), win)
            group = only(mpi.groups)
            @test MT_GUI.kill_mpi!(win, tab.id) === nothing
            mt_run_until(() -> mpi.status === :killed, win)
            @test MT_GUI.restart_mpi!(win, tab.id) === nothing
            mt_run_until(() -> mpi.status === :running, win)
            mt_size!(win)
            mt_run_until(() -> all(occursin("resize 25 100", mt_text(v)) for v in mpi.views), win)

            cpw_send!(mpi, 2, "after-restart-group\r\n")
            mt_run_until(() -> rg_settled(mpi) && any(contains("after-restart-group"), rg_rows(group)), win)
            @test group.view.logs[1] === mpi.views[1].session.log
            @test group.view.logs[2] === mpi.views[3].session.log
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

# The ranks of the group panes of the tab `mpi`, as the test reads them: the rank `r` has the pane `r + 1`.
rg_rank_text(mpi, r) = mt_text(mpi.views[r + 1])

# Press `key` in the group pane `group_id` of the tab `tab_id`, as the pane does before it sends a key. Returns the
# result of `group_shortcut_key!`.
rg_press(win, tab_id, group_id, key, modifiers = 0) = MT_GUI.group_shortcut_key!(win, tab_id, group_id, key, modifiers)

# Type the group number `number` and press Enter, after a Select or Zoom shortcut has started the entry.
function rg_enter_number!(win, tab_id, group_id, number::Integer)
    rg_press(win, tab_id, group_id, 0x30 + number) === true || error("digit $number was not handled")
    return rg_press(win, tab_id, group_id, MPIEnsemble.KeyMap.KEY_RETURN)
end

@testset "rank groups in a window: input goes to the selected group panes, which are chosen by number" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS)
        try
            mpi = cpw_start!(win)
            tab_id = only(t.id for t in win.tabs.tabs if t.kind === :mpi)
            for spec in ("0,2", "2,3", "0-2")
                @test MT_GUI.add_rank_group!(win, tab_id, spec) == ""
            end
            first, second, third = mpi.groups
            mt_run_until(() -> rg_settled(mpi), win)
            routing() = mpi.props["routing"]
            key_f1 = MPIEnsemble.KeyMap.KEY_F1
            key_f2 = key_f1 + 1
            key_f3 = key_f1 + 2

            # Panes are numbered from 0 in the order they were added.
            @test [g.props["label"] for g in mpi.groups] == ["0: Ranks 0, 2", "1: Ranks 2, 3", "2: Ranks 0, 1, 2"]

            # Without a selection, a key goes to every rank, and the bar says nothing about it.
            @test MT_GUI.group_key!(win, tab_id, first.id, 0, "all-key", 0) === true
            mt_run_until(() -> all(occursin("all-key", mt_text(v)) for v in mpi.views), win)
            @test routing() == ""

            # Select shortcut, then the number 1 and Enter, selects the second group pane.
            @test rg_press(win, tab_id, first.id, key_f1) === true
            @test mpi.entry !== nothing
            @test startswith(mpi.props["entry"], "Select pane: ")
            @test rg_enter_number!(win, tab_id, first.id, 1) === true
            @test mpi.entry === nothing
            @test second.props["selected"] == true
            @test routing() == "Input goes to group panes 1"

            # Its ranks receive input, and no other rank does.
            @test MT_GUI.group_key!(win, tab_id, third.id, 0, "selected-key", 0) === true
            mt_run_until(() -> occursin("selected-key", mt_text(mpi.views[3])), win)
            @test occursin("selected-key", mt_text(mpi.views[4]))
            @test !any(occursin("selected-key", mt_text(mpi.views[r + 1])) for r in (0, 1))

            # A number that is not a group pane is an error, which keeps the entry open until Escape.
            @test rg_press(win, tab_id, first.id, key_f1) === true
            @test rg_enter_number!(win, tab_id, first.id, 9) === true
            @test mpi.entry !== nothing
            @test mpi.entry_error == "There is no group pane 9. The group panes are 0 to 2."
            @test rg_press(win, tab_id, first.id, MPIEnsemble.KeyMap.KEY_ESCAPE) === true
            @test mpi.entry === nothing

            # Zoom by number shows that group pane alone, and its ranks alone receive input. The selection is kept.
            @test rg_press(win, tab_id, first.id, key_f2) === true
            @test rg_press(win, tab_id, first.id, 0x32) === true
            @test rg_press(win, tab_id, first.id, MPIEnsemble.KeyMap.KEY_RETURN) === true
            @test mpi.props["groupZoomed"] == true
            @test third.props["zoomed"] == true
            @test routing() == "Input goes to group pane 2 only, while zoomed"
            @test MT_GUI.group_key!(win, tab_id, second.id, 0, "zoom-key", 0) === true
            mt_run_until(() -> occursin("zoom-key", mt_text(mpi.views[1])), win)
            @test !occursin("zoom-key", mt_text(mpi.views[4]))
            @test second.props["selected"] == true

            # Reset ends the zoom first, and clears the selection on the next press.
            @test rg_press(win, tab_id, first.id, key_f3) === true
            @test mpi.zoomed_group === nothing
            @test mpi.props["groupZoomed"] == false
            @test !isempty(mpi.selected_groups)
            @test rg_press(win, tab_id, first.id, key_f3) === true
            @test isempty(mpi.selected_groups)
            @test mpi.props["canReset"] == false
            @test routing() == ""

            # Keys other than the shortcuts and the entry's digits are not handled.
            @test rg_press(win, tab_id, first.id, Int(0x61)) === false

            # Removing the first pane renumbers the others from 0, and drops it from the selection and zoom.
            MT_GUI.toggle_group_zoom_tab!(win, tab_id, first.id)
            MT_GUI.remove_rank_group!(win, tab_id, first.id)
            @test mpi.zoomed_group === nothing
            @test [g.props["label"] for g in mpi.groups] == ["0: Ranks 2, 3", "1: Ranks 0, 1, 2"]
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "rank groups in a window: typed input shows in every group pane that holds the receiving rank" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS)
        try
            mpi = cpw_start!(win)
            tab_id = only(t.id for t in win.tabs.tabs if t.kind === :mpi)
            for spec in ("0,2", "2,3", "0-2")
                @test MT_GUI.add_rank_group!(win, tab_id, spec) == ""
            end
            mt_run_until(() -> rg_settled(mpi), win)

            # Rank 2 is in every group pane, so text typed without a line end shows in each of them, before Enter.
            @test MT_GUI.group_key!(win, tab_id, mpi.groups[1].id, 0, "typing", 0) === true
            for group in mpi.groups
                mt_run_until(() -> any(contains("typing"), rg_rows(group)), win)
                @test any(contains("typing"), rg_rows(group))
            end
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "end banners in a window: the combined and group panes name the ranks that have ended" begin
    mt_with(mode = "exit_frame@1") do
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS)
        try
            MT_GUI.open_mpi_tab!(win)
            mpi = mt_mpi(win)
            tab = only(t for t in win.tabs.tabs if t.kind === :mpi)
            mt_run_until(() -> mpi.status !== :starting, win)
            mt_size!(win)
            @test MT_GUI.add_rank_group!(win, tab.id, "0,2") == ""
            @test MT_GUI.add_rank_group!(win, tab.id, "1,2") == ""
            @test mpi.props["combinedEndText"] == ""
            @test all(g.props["endText"] == "" for g in mpi.groups)

            # Only rank 1 exits, so only the panes that show it have a banner.
            mt_run_until(() -> MPIEnsemble.ReplSession.has_ended(MT_GUI.rank_view(mpi, 1).session.repl), win)
            clause = "Rank 1 ended: The command exited with code 7."
            note = "Restarting needs the whole MPI job to restart."
            @test mpi.props["combinedEndText"] == "$clause $note"
            @test mpi.groups[1].props["endText"] == ""
            @test mpi.groups[2].props["endText"] == "$clause $note"

            # A kill ends the ranks that were still running. Rank 1 keeps its own exit.
            @test MT_GUI.kill_mpi!(win, tab.id) === nothing
            MT_GUI.service!(win)
            @test mpi.props["combinedEndText"] ==
                "Rank 0 ended: the MPI job was killed. $clause Rank 2 ended: the MPI job was killed. " *
                "Rank 3 ended: the MPI job was killed. $note"
            @test mpi.groups[1].props["endText"] == "Rank 0 ended: the MPI job was killed. " *
                "Rank 2 ended: the MPI job was killed. $note"
            @test mpi.groups[2].props["endText"] == "$clause Rank 2 ended: the MPI job was killed. $note"
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end
