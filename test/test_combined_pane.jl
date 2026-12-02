# The rows of the combined output pane (CombinedPane.jl), first from logs written directly, then in a window whose
# ranks are the fake job of test_mpi_tab.jl.

const CP = MPIEnsemble.CombinedPanes
const CP_LL = MPIEnsemble.LineLog
const CP_PM = MPIEnsemble.PaneModel

cp_bytes(s::AbstractString) = Vector{UInt8}(codeunits(s))
# Rich text without markup, as the pane shows it.
cp_plain(html::AbstractString) = replace(replace(replace(html, r"<[^>]*>" => ""), "&nbsp;" => " "), "&gt;" => ">", "&lt;" => "<", "&amp;" => "&")
cp_text(rows) = [strip(cp_plain(r)) for r in rows]

# Logs of `n` ranks with screens of 2 rows, so that every line but the last leaves the screen into the log; the
# primary rank is 0 and its pane is attached to its terminal.
function cp_setup(n; primary = 0, kwargs...)
    logs = [CP_LL.RankLog(r) for r in 0:(n - 1)]
    terms = [CP_LL.begin_session!(l, 1, 2, 60) for l in logs]
    pane = CP_PM.Pane(logs[primary + 1], 2)
    CP_PM.attach!(pane, terms[primary + 1])
    view = CP.CombinedView(0:(n - 1), logs, primary, pane; kwargs...)
    return (; logs, terms, view)
end

cp_print!(s, rank, text, t) = CP_LL.feed_output!(s.logs[rank + 1], s.terms[rank + 1], cp_bytes(text), t)

function cp_sync!(view)
    CP.feed_logs!(view, 10_000)
    return CP.publish!(view)
end

@testset "combined rows: equal lines once, differing lines labelled" begin
    s = cp_setup(4)
    for r in 0:3
        cp_print!(s, r, "same 1\r\nsame 2\r\n", 10 + r)
    end
    cp_print!(s, 2, "only 2\r\n", 20)
    cp_print!(s, 1, "pair\r\n", 21)
    cp_print!(s, 3, "pair\r\n", 22)
    cp_print!(s, 0, "end 0\r\n", 30)
    for r in 1:3
        cp_print!(s, r, "end $r\r\n", 30 + r)
    end
    @test cp_sync!(s.view)
    # The rows are the primary's completed lines, the differing lines of the other ranks, and the primary's live
    # rows, which here are its cursor row. A line that every rank printed is one row.
    text = cp_text(s.view.rows)
    @test text[1:2] == ["same 1", "same 2"]
    @test sort(text[3:4]) == ["[1,3] pair", "[2] only 2"]
    @test text[5:end] == ["end 0", ""]
    @test !cp_sync!(s.view)
    @test s.view.nentries == length(s.view.rows) - length(CP.live_rows(s.view))
    # The label is marked, the text of the line is not.
    labelled = only(r for r in s.view.rows if occursin("only", r))
    @test occursin("background-color:#e0af68", labelled)
    @test count(r -> occursin("#e0af68", r), s.view.rows) == 2
end

@testset "combined rows: later lines change only the rows from the first change on" begin
    removed = Tuple{Int, Int}[]
    pushed = String[]
    s = cp_setup(3;
        remove_rows = (rows, from, count) -> (push!(removed, (from, count)); deleteat!(rows, from:(from + count - 1))),
        push_row = (rows, row) -> (push!(pushed, row); push!(rows, row)))
    cp_print!(s, 0, "a\r\nb\r\nc\r\n", 1)
    cp_sync!(s.view)
    @test cp_text(s.view.rows) == ["a", "b", "c", ""]
    base = copy(s.view.rows)
    n0 = s.view.nentries
    empty!(removed); empty!(pushed)

    # A line of another rank appends one row; the earlier entries are neither removed nor rendered again.
    cp_print!(s, 1, "x\r\ny\r\n", 5)
    @test cp_sync!(s.view)
    @test all(first(r) > n0 for r in removed)
    @test count(r -> occursin("[1]", cp_plain(r)), pushed) == 1
    @test s.view.rows[1:n0] == base[1:n0]
    @test any(r -> cp_plain(r) == "[1] x", s.view.rows)

    # The primary later prints that line: its row leaves, and a row of the primary's takes its place.
    empty!(removed); empty!(pushed)
    cp_print!(s, 0, "x\r\nlast\r\n", 40)
    @test cp_sync!(s.view)
    @test !any(r -> occursin("[1]", cp_plain(r)), s.view.rows)
    @test "x" in cp_text(s.view.rows)
    @test minimum(first, removed) <= n0 + 1
    @test cp_text(s.view.rows[1:s.view.nentries]) == ["a", "b", "c", "x"]
end

@testset "combined rows: the live rows of the primary rank end the pane" begin
    s = cp_setup(2)
    cp_print!(s, 0, "one\r\ntwo\r\nprompt> ", 1)
    cp_print!(s, 1, "one\r\nother\r\nmore\r\nprompt> ", 1)
    cp_sync!(s.view)
    text = cp_text(s.view.rows)
    @test text[1] == "one"
    @test text[end] == "prompt>"
    @test "[1] other" in text
    # Only the live rows change when the primary's screen changes.
    before = s.view.nentries
    cp_print!(s, 0, "ab", 2)
    @test cp_sync!(s.view)
    @test s.view.nentries == before
    @test startswith(cp_text(s.view.rows)[end], "prompt> ab")
end

@testset "combined rows: feeding is bounded and fair, and a backlog is worked off" begin
    s = cp_setup(3)
    for r in 0:2
        cp_print!(s, r, join(("r$r line $i" for i in 1:30), "\r\n") * "\r\n", 5)
    end
    total = CP.backlog(s.view)
    @test total == sum(length, s.logs)
    @test CP.feed_logs!(s.view, 9) == 9
    @test all(==(3), s.view.fed)
    @test CP.backlog(s.view) == total - 9
    while CP.backlog(s.view) > 0
        CP.feed_logs!(s.view, 40)
    end
    CP.publish!(s.view)
    # Everything of rank 0 and every line of ranks 1 and 2 (none equals one of rank 0's) are in the pane.
    @test count(r -> !startswith(cp_plain(r), "["), s.view.rows[1:s.view.nentries]) == length(s.logs[1])
    @test count(r -> occursin("[1] ", cp_plain(r)), s.view.rows) == length(s.logs[2])
    @test count(r -> occursin("[2] ", cp_plain(r)), s.view.rows) == length(s.logs[3])
    @test_throws "must be empty" CP.CombinedView(0:1, s.logs[1:2], 0, CP_PM.Pane(s.logs[1], 2); rows = ["x"])
    @test_throws "was given for rank" CP.CombinedView([1, 0], s.logs[1:2], 0, CP_PM.Pane(s.logs[1], 2))
end

# The window tests use the fake job: every rank echoes what it is sent, so lines sent to chosen ranks are that
# rank's output.
function cpw_start!(win)
    MT_GUI.open_mpi_tab!(win)
    mpi = mt_mpi(win)
    mt_run_until(() -> mpi.status !== :starting, win)
    mt_size!(win)
    mt_run_until(() -> all(occursin("resize 25 100", mt_text(v)) for v in mpi.views), win)
    return mpi
end

# The text of the combined model's rows, without markup.
cpw_rows(mpi) = cp_text(Base.values(mpi.combined_rows)[])

# Send `text` to the rank `rank`'s process alone, as if the rank printed it.
cpw_send!(mpi, rank, text) = MT_GUI.send_bytes!(mpi.views[rank + 1], cp_bytes(text))

@testset "combined pane in a window: modes, labels, withdrawal" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS)
        try
            mpi = cpw_start!(win)
            tab = only(t for t in win.tabs.tabs if t.kind === :mpi)
            @test mpi.combined === nothing
            @test isempty(cpw_rows(mpi))
            # Rows from before the switch are part of the combined pane. A line needs 25 more behind it to
            # reach the log, so each rank prints a block of lines.
            block(r) = join(("common $i" for i in 1:30), "\r\n") * "\r\n" * (r == 2 ? "own 2\r\n" : "") *
                (r in (1, 3) ? "pair\r\n" : "") * join(("tail $i" for i in 1:30), "\r\n") * "\r\n"
            for r in 0:3
                cpw_send!(mpi, r, block(r))
            end
            mt_run_until(() -> all(length(v.session.log) >= 30 for v in mpi.views), win)

            MT_GUI.set_mode_tab!(win, tab.id, "combined")
            @test mpi.combined !== nothing
            @test mpi.props["combined"] == true
            @test mpi.props["combinedTitle"] == "Combined output, primary rank 0"
            mt_run_until(() -> CP.backlog(mpi.combined) == 0 && mpi.combined.dirty == typemax(Int), win)
            rows = cpw_rows(mpi)
            entries = rows[1:mpi.combined.nentries]
            @test count(==("common 1"), entries) == 1
            @test count(==("tail 1"), entries) == 1
            @test "[2] own 2" in entries
            @test "[1,3] pair" in entries
            @test count(contains("common"), entries) == 30
            @test length(entries) == length(mpi.views[1].session.log) + 2

            # Output that arrives while combined is merged as it comes.
            cpw_send!(mpi, 3, "late 3\r\n" * join(("fill $i" for i in 1:30), "\r\n") * "\r\n")
            mt_run_until(() -> "[3] late 3" in cpw_rows(mpi), win)
            # The primary prints the line later: the row is withdrawn.
            cpw_send!(mpi, 0, "late 3\r\n" * join(("fill $i" for i in 1:30), "\r\n") * "\r\n")
            mt_run_until(() -> !("[3] late 3" in cpw_rows(mpi)), win)
            @test count(==("late 3"), cpw_rows(mpi)) == 1

            # Changing the primary rank rebuilds the pane from the complete logs.
            MT_GUI.set_primary_tab!(win, tab.id, "2")
            @test mpi.props["combinedTitle"] == "Combined output, primary rank 2"
            @test mpi.combined.primary == 2
            mt_run_until(() -> CP.backlog(mpi.combined) == 0 && mpi.combined.dirty == typemax(Int), win)
            entries = cpw_rows(mpi)[1:mpi.combined.nentries]
            @test "own 2" in entries
            @test !("[2] own 2" in entries)
            @test "[1,3] pair" in entries

            # Back to separate panes: the combined rows are dropped, and the ranks' own output is complete.
            MT_GUI.set_mode_tab!(win, tab.id, "separate")
            @test mpi.combined === nothing
            @test isempty(cpw_rows(mpi))
            @test mpi.props["combined"] == false
            @test all(v.session.visible for v in mpi.views)
            @test all(occursin("late 3", mt_text(v)) for v in mpi.views[[1, 4]])
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "combined pane in a window: keys and pastes reach every rank, and the size is applied to every rank" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 3; launch_options = MT_OPTIONS)
        try
            mpi = cpw_start!(win)
            tab = only(t for t in win.tabs.tabs if t.kind === :mpi)
            @test_throws "not in the combined mode" MT_GUI.combined_key!(win, tab.id, 0, "x", 0)
            MT_GUI.set_mode_tab!(win, tab.id, "combined")
            MT_GUI.set_primary_tab!(win, tab.id, "1")
            @test MT_GUI.combined_key!(win, tab.id, 0, "typed-key", 0) === true
            @test MT_GUI.combined_paste!(win, tab.id, "pasted-text") === true
            mt_run_until(() -> mt_all_show(mpi.views, "typed-key") && mt_all_show(mpi.views, "pasted-text"), win)

            MT_GUI.combined_sized!(win, tab.id, 480, 200, 8, 16)
            mt_run_until(() -> all(occursin("resize 12 60", mt_text(v)) for v in mpi.views), win)
            @test win.failure === nothing

            MT_GUI.set_mode_tab!(win, tab.id, "separate")
            # A report that arrives after the pane has gone is ignored.
            @test MT_GUI.combined_sized!(win, tab.id, 800, 400, 8, 16) === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end
