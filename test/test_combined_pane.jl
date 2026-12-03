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
    # The rows are the primary's complete lines, the differing lines of the other ranks, whether they are in
    # the logs or still on the screens, and the primary's live rows, which here are its cursor row. A line that
    # every rank printed is one row.
    text = cp_text(s.view.rows)
    @test text[1:2] == ["same 1", "same 2"]
    @test sort(text[3:4]) == ["[1,3] pair", "[2] only 2"]
    @test text[5:end] == ["end 0", "[1] end 1", "[2] end 2", "[3] end 3", ""]
    @test !cp_sync!(s.view)
    @test s.view.nentries == length(s.view.rows) - length(CP.live_rows(s.view))
    # The label is marked, the text of the line is not.
    labelled = only(r for r in s.view.rows if occursin("only", r))
    @test occursin("background-color:#e0af68", labelled)
    @test count(r -> occursin("#e0af68", r), s.view.rows) == 5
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

    # The lines of another rank, one in its log and one on its screen, append two rows; the earlier entries are
    # neither removed nor rendered again.
    cp_print!(s, 1, "x\r\ny\r\n", 5)
    @test cp_sync!(s.view)
    @test all(first(r) > n0 for r in removed)
    @test count(r -> occursin("[1]", cp_plain(r)), pushed) == 2
    @test s.view.rows[1:n0] == base[1:n0]
    @test any(r -> cp_plain(r) == "[1] x", s.view.rows)

    # The primary later prints one of those lines: its row leaves, and a row of the primary's takes its place.
    empty!(removed); empty!(pushed)
    cp_print!(s, 0, "x\r\nlast\r\n", 40)
    @test cp_sync!(s.view)
    @test !any(r -> cp_plain(r) == "[1] x", s.view.rows)
    @test "x" in cp_text(s.view.rows)
    @test minimum(first, removed) <= n0 + 1
    @test cp_text(s.view.rows[1:s.view.nentries]) == ["a", "b", "c", "[1] y", "x", "last"]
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
    # Every line of every rank (none equals one of rank 0's) is in the pane: the entries of the logs, and the last
    # line, which is still on the screen above the cursor.
    @test all(length(l.entries) == 29 for l in s.logs)
    @test count(r -> !startswith(cp_plain(r), "["), s.view.rows[1:s.view.nentries]) == 30
    @test count(r -> occursin("[1] ", cp_plain(r)), s.view.rows) == 30
    @test count(r -> occursin("[2] ", cp_plain(r)), s.view.rows) == 30
    @test_throws "must be empty" CP.CombinedView(0:1, s.logs[1:2], 0, CP_PM.Pane(s.logs[1], 2); rows = ["x"])
    @test_throws "was given for rank" CP.CombinedView([1, 0], s.logs[1:2], 0, CP_PM.Pane(s.logs[1], 2))
end

# Logs of `n` ranks whose screens have `rows` rows, with the primary's pane attached, like `cp_setup`.
cp_setup_rows(n, rows; primary = 0) = begin
    logs = [CP_LL.RankLog(r) for r in 0:(n - 1)]
    terms = [CP_LL.begin_session!(l, 1, rows, 60) for l in logs]
    pane = CP_PM.Pane(logs[primary + 1], rows)
    CP_PM.attach!(pane, terms[primary + 1])
    (; logs, terms, view = CP.CombinedView(0:(n - 1), logs, primary, pane))
end

@testset "combined rows: output that is still on the screens of the ranks" begin
    # Every rank prints its number, which stays on its screen: nothing has reached a log.
    s = cp_setup_rows(4, 10)
    for r in 0:3
        cp_print!(s, r, "$r\r\njulia> ", 10 + r)
    end
    @test all(isempty(l.entries) for l in s.logs)
    @test cp_sync!(s.view)
    text = cp_text(s.view.rows)
    @test text == ["0", "[1] 1", "[2] 2", "[3] 3", "julia>"]
    @test s.view.nentries == 4
    # The same text on every rank, such as a prompt or an echoed command, is one row, and the cursor's line
    # is not compared.
    s = cp_setup_rows(3, 10)
    for r in 0:2
        cp_print!(s, r, "julia> sqrt(2)\r\n", 5 + r)
        cp_print!(s, r, r == 0 ? "1.414\r\n\r\njulia> " : "1.4$r\r\n\r\njulia> ", 10 + r)
    end
    cp_sync!(s.view)
    @test cp_text(s.view.rows) == ["julia> sqrt(2)", "1.414", "", "[1] 1.41", "[2] 1.42", "julia>"]
    # A rank's unfinished line is not shown until it is finished.
    cp_print!(s, 1, "\r\e[2Kwaiting: ", 20)
    cp_sync!(s.view)
    @test !any(contains("waiting"), cp_text(s.view.rows))
    cp_print!(s, 1, "done\r\n", 21)
    cp_sync!(s.view)
    @test "[1] waiting: done" in cp_text(s.view.rows)
end

@testset "combined rows: a line moves from the screen into the log without a change" begin
    s = cp_setup_rows(3, 4)
    cp_print!(s, 0, "0\r\nprompt", 10)
    cp_print!(s, 1, "1\r\nprompt", 11)
    cp_print!(s, 2, "2\r\nprompt", 12)
    cp_sync!(s.view)
    @test cp_text(s.view.rows) == ["0", "[1] 1", "[2] 2", "prompt"]
    before = copy(s.view.rows[1:3])
    # Rank 1 prints more, so that its first line leaves the screen: the rows before the new ones are as they were.
    cp_print!(s, 1, "\r\nb\r\nc\r\nd\r\nprompt", 30)
    @test length(s.logs[2].entries) >= 1
    cp_sync!(s.view)
    text = cp_text(s.view.rows)
    @test text[1:3] == ["0", "[1] 1", "[2] 2"]
    @test s.view.rows[1:3] == before
    @test count(==("[1] 1"), text) == 1
    # Rank 1 finished its prompt line, which the primary has not.
    @test text[4:end] == ["[1] prompt", "[1] b", "[1] c", "[1] d", "prompt"]
    # Every line is shown once, whatever the pass at which it left the screen.
    cp_print!(s, 1, "\r\n" * join(("x$i" for i in 1:12), "\r\n") * "\r\n", 40)
    cp_sync!(s.view)
    text = cp_text(s.view.rows)
    for line in ("1", "b", "c", "d")
        @test count(==("[1] $line"), text) == 1
    end
    @test count(==("[1] prompt"), text) == 2
    @test count(contains("x"), text) == 12
end

@testset "combined rows: rows rewritten in place replace their earlier text" begin
    s = cp_setup_rows(2, 10)
    cp_print!(s, 0, "head\r\nprogress 0%\r\nprompt", 1)
    cp_print!(s, 1, "head\r\nprogress 0%\r\nprompt", 1)
    cp_sync!(s.view)
    @test cp_text(s.view.rows) == ["head", "progress 0%", "prompt"]
    for k in 1:3
        cp_print!(s, 1, "\e[2;1H\e[2Kprogress $(k * 30)%\e[3;7H", 2 + k)
        cp_sync!(s.view)
    end
    # The primary's own rows are replaced the same way.
    @test cp_text(s.view.rows) == ["head", "progress 0%", "[1] progress 90%", "prompt"]
    cp_print!(s, 0, "\e[2;1H\e[2Kprogress 90%\e[3;7H", 9)
    cp_sync!(s.view)
    @test cp_text(s.view.rows) == ["head", "progress 90%", "prompt"]
    # Text on the alternate screen is not output of the rank.
    cp_print!(s, 1, "\e[?1049hFULL SCREEN\r\nmore\r\n", 10)
    cp_sync!(s.view)
    @test cp_text(s.view.rows) == ["head", "progress 90%", "prompt"]
    cp_print!(s, 1, "\e[?1049l", 11)
    cp_sync!(s.view)
    @test cp_text(s.view.rows) == ["head", "progress 90%", "prompt"]
end

@testset "combined rows: the primary's lines are rows of the stream, and only its cursor line and below are live" begin
    s = cp_setup_rows(2, 10)
    cp_print!(s, 0, "a\r\nb\r\nprompt> ab", 1)
    cp_sync!(s.view)
    @test cp_text(s.view.rows) == ["a", "b", "prompt> ab"]
    @test s.view.nentries == 2
    @test length(CP.live_rows(s.view)) == 1
    # While the stream does not hold the tail of the primary, its screen rows are all live.
    s.view.tails_in_stream[1] = false
    @test length(CP.live_rows(s.view)) == 3
    # An unread backlog withholds the tail until the log is read.
    s = cp_setup_rows(2, 2)
    cp_print!(s, 0, "a\r\nb\r\nc\r\nprompt", 1)
    @test CP.feed_logs!(s.view, 1) == 1
    @test !s.view.tails_in_stream[1]
    CP.publish!(s.view)
    @test cp_text(s.view.rows)[end] == "prompt"
    while CP.backlog(s.view) > 0
        CP.feed_logs!(s.view, 1)
    end
    CP.feed_logs!(s.view, 1)
    @test s.view.tails_in_stream[1]
    CP.publish!(s.view)
    @test cp_text(s.view.rows) == ["a", "b", "c", "prompt"]
end

@testset "combined rows: a rank's answer is below the primary's line of the command, whichever is read first" begin
    s = cp_setup_rows(3, 10)
    cp_print!(s, 0, "julia> ", 1)
    for r in 1:2
        cp_print!(s, r, "julia> ", 1)
    end
    cp_sync!(s.view)
    # Return is sent at time 5; ranks 1 and 2 echo and answer before the primary reads the Return.
    barrier = CP.barrier!(s.view)
    @test barrier > 0
    for r in 1:2
        cp_print!(s, r, "cmd\r\n$r\r\n\r\njulia> ", barrier + r)
    end
    cp_sync!(s.view)
    # Until the primary's line of the command arrives, the answers follow everything.
    @test cp_text(s.view.rows) == ["[1,2] julia> cmd", "[1] 1", "[1,2]", "[2] 2", "julia>"]
    cp_print!(s, 0, "cmd\r\n0\r\n\r\njulia> ", barrier + 10)
    cp_sync!(s.view)
    @test cp_text(s.view.rows) == ["julia> cmd", "0", "", "[1] 1", "[2] 2", "julia>"]
    # A view made later from the same logs and barriers has the same rows.
    again = CP.CombinedView(0:2, s.logs, 0, s.view.pane; barriers = [barrier])
    cp_sync!(again)
    @test again.rows == s.view.rows
    # Without the barrier the answers come first.
    plain = CP.CombinedView(0:2, s.logs, 0, s.view.pane)
    cp_sync!(plain)
    @test cp_text(plain.rows)[1] != "julia> cmd"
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
            # The primary's log and tail, and the two lines of other ranks that it did not print.
            primary_log = mpi.views[1].session.log
            @test length(entries) == length(primary_log) + length(CP_LL.tail_lines(primary_log)) + 2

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

@testset "combined pane in a window: short output that stays on the screens is shown" begin
    mt_with() do
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS)
        try
            mpi = cpw_start!(win)
            tab = only(t for t in win.tabs.tabs if t.kind === :mpi)
            MT_GUI.set_mode_tab!(win, tab.id, "combined")
            # Each rank prints its number, which stays on its screen. The fake ranks write a line feed without
            # a carriage return, so the lines are indented by the width of what came before.
            for r in 0:3
                cpw_send!(mpi, r, "$r\r\n")
            end
            labelled(rows, r) = any(row -> occursin(Regex("^\\[$r\\]\\s+$r\$"), row), rows)
            mt_run_until(() -> all(labelled(cpw_rows(mpi), r) for r in 1:3) && "0" in cpw_rows(mpi), win)
            @test all(length(v.session.log) == 0 for v in mpi.views)
            rows = cpw_rows(mpi)
            @test count(==("0"), rows) == 1
            @test count(==("resize 25 100"), rows) == 1
            @test count(row -> startswith(row, "["), rows) == 3
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

# Run the window until the combined rows have not changed for `quiet` seconds, and return them.
function cpw_settle!(win, mpi; quiet = 0.5, timeout = 60)
    last = cpw_rows(mpi)
    changed = time()
    deadline = time() + timeout
    while time() - changed < quiet
        time() < deadline || error("the combined rows did not settle within $timeout s: $last")
        MT_GUI.check_failure!(win)
        MT_GUI.service!(win)
        sleep(0.002)
        rows = cpw_rows(mpi)
        rows == last || (last = rows; changed = time())
    end
    return last
end

# The fake REPL job: every rank shows its prompt.
function cpw_start_repl!(win)
    MT_GUI.open_mpi_tab!(win)
    mpi = mt_mpi(win)
    mt_run_until(() -> mpi.status !== :starting, win)
    mt_size!(win)
    mt_run_until(() -> all(v -> any(l -> startswith(l, "julia>"), MT_VT.screen_lines(v.session.repl.term)), mpi.views), win)
    return mpi
end

# Ranks that behave like julia REPLs and answer a line with their rank, in pieces of random size after random
# pauses, so that the number and its newline reach the window in separate reads and in any order across ranks.
# Whenever the output has settled, every rank's number is there once, whether the combined pane was shown before
# the command, was shown after it, or the keys were typed one by one.
@testset "combined pane in a window: ranks that answer slowly and in pieces all show" begin
    withenv("FAKE_WRAPPER_PAUSE" => "0.02") do
        for (trial, variant) in enumerate([:before, :after, :before, :after, :before, :after])
            mt_with(; mode = "repl") do
                win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS)
                try
                    mpi = cpw_start_repl!(win)
                    tab = only(t for t in win.tabs.tabs if t.kind === :mpi)
                    variant === :before && MT_GUI.set_mode_tab!(win, tab.id, "combined")
                    for c in "print(rank)"
                        variant === :before ? MT_GUI.combined_key!(win, tab.id, Int(c), string(c), 0) :
                            foreach(v -> MT_GUI.send_bytes!(v, cp_bytes(string(c))), mpi.views)
                    end
                    variant === :before ? MT_GUI.combined_key!(win, tab.id, 0x01000004, "\r", 0) :
                        foreach(v -> MT_GUI.send_bytes!(v, UInt8[13]), mpi.views)
                    mt_run_until(() -> all(v -> any(l -> strip(l) == string(v.rank), MT_VT.screen_lines(v.session.repl.term)), mpi.views), win)
                    variant === :after && MT_GUI.set_mode_tab!(win, tab.id, "combined")
                    rows = cpw_settle!(win, mpi)
                    @test sort(filter(startswith("["), rows)) == ["[1] 1", "[2] 2", "[3] 3"]
                    @test count(==("0"), rows) == 1
                    @test count(startswith("julia> print(rank)"), rows) == 1
                    @test win.failure === nothing
                finally
                    MT_GUI.shutdown!(win)
                end
            end
            @test mt_fake_processes_gone()
        end
    end
end

# The primary answers 0.3 s after the other ranks, so the answers of the others are read before the primary's echo of
# the command. The rows of every command are below its command line, whether the command is typed or pasted, and
# a second command is below the first command's rows.
@testset "combined pane in a window: the answers of fast ranks are below the primary's command line" begin
    withenv("FAKE_WRAPPER_PAUSE" => "0.005", "FAKE_WRAPPER_SLOW_RANK" => "0", "FAKE_WRAPPER_SLOW" => "0.3") do
        mt_with(; mode = "repl") do
            win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS)
            try
                mpi = cpw_start_repl!(win)
                tab = only(t for t in win.tabs.tabs if t.kind === :mpi)
                MT_GUI.set_mode_tab!(win, tab.id, "combined")
                for (n, text) in enumerate(("first", "second"))
                    for c in text
                        MT_GUI.combined_key!(win, tab.id, Int(c), string(c), 0)
                    end
                    MT_GUI.combined_key!(win, tab.id, 0x01000004, "\r", 0)
                    n == 1 && mt_run_until(() -> all(v -> any(l -> strip(l) == string(v.rank), MT_VT.screen_lines(v.session.repl.term)), mpi.views), win)
                    n == 2 && mt_run_until(() -> all(v -> count(l -> strip(l) == string(v.rank), MT_VT.screen_lines(v.session.repl.term)) >= 2, mpi.views), win)
                    cpw_settle!(win, mpi; quiet = 0.8)
                end
                rows = cpw_rows(mpi)
                first_cmd = findfirst(==("julia> first"), rows)
                second_cmd = findfirst(==("julia> second"), rows)
                @test first_cmd == 1
                @test second_cmd !== nothing && first_cmd < second_cmd
                answer(r, from, to) = [i for i in from:to if rows[i] == (r == 0 ? "0" : "[$r] $r")]
                # Each command's answers lie between its line and the next command's line, once for each rank.
                @test all(length(answer(r, first_cmd + 1, second_cmd - 1)) == 1 for r in 0:3)
                @test all(length(answer(r, second_cmd + 1, length(rows))) == 1 for r in 0:3)
                @test win.failure === nothing
            finally
                MT_GUI.shutdown!(win)
            end
        end
        @test mt_fake_processes_gone()
    end
end

# Ranks that run julia under a real mpiexec, as in test_mpi_launcher.jl. Each prints the number of its rank, so
# the output of every rank differs, and short enough to stay on the rank's screen. Once the rows have settled,
# every rank's number is there once, in each of several jobs.
if Sys.which("mpiexec") === nothing
    @info "no mpiexec on PATH: the combined pane with julia ranks was not run"
else
    @testset "combined pane in a window: julia ranks that print their rank numbers" begin
        withenv("XDG_RUNTIME_DIR" => get(ENV, "XDG_RUNTIME_DIR", tempdir())) do
            for trial in 1:3
                win = MT_GUI.WindowState("", nothing, 4; launch_options = (launcher = Cmd([Sys.which("mpiexec")]), timeout = 180))
                try
                    MT_GUI.open_mpi_tab!(win)
                    mpi = mt_mpi(win)
                    tab = only(t for t in win.tabs.tabs if t.kind === :mpi)
                    mt_run_until(() -> mpi.status !== :starting, win; timeout = 180)
                    mt_size!(win)
                    MT_GUI.set_mode_tab!(win, tab.id, "combined")
                    prompt(v) = any(l -> startswith(l, "julia>"), MT_VT.screen_lines(v.session.repl.term))
                    mt_run_until(() -> all(prompt, mpi.views), win; timeout = 180)
                    MT_GUI.combined_paste!(win, tab.id, "println(ENV[\"OMPI_COMM_WORLD_RANK\"])")
                    MT_GUI.combined_key!(win, tab.id, 0x01000004, "\r", 0)
                    mt_run_until(() -> all(v -> any(l -> strip(l) == string(v.rank), MT_VT.screen_lines(v.session.repl.term)), mpi.views), win; timeout = 120)
                    # A rank can complete a line, such as the blank line after its output, a pass before the primary
                    # completes the same line, and the line is labelled until then.
                    rows = cpw_settle!(win, mpi)
                    # The echoed command and the prompt are the same on every rank, and so appear once.
                    @test count(startswith("julia> println("), rows) == 1
                    @test count(==("0"), rows) == 1
                    @test sort(filter(startswith("["), rows)) == ["[1] 1", "[2] 2", "[3] 3"]
                    @test all(length(v.session.log) == 0 for v in mpi.views)
                    @test win.failure === nothing
                finally
                    MT_GUI.shutdown!(win)
                end
            end
        end
    end
end

# Random interleavings of output, passes with random budgets, and publishes: once the pane has read everything, its
# entries are those of the batch stream of every rank's log followed by its tail, and replaying the row changes that the
# view announced on a copy of the rows gives the rows themselves.
@testset "combined rows: random output and passes end in the batch result" begin
    seed = Ref(UInt32(4242))
    next(n) = (seed[] = seed[] * UInt32(1664525) + UInt32(1013904223); Int(seed[] >> 16) % n + 1)
    words = ["a", "b", "c", "d", "", "a ", "e"]
    chunk() = begin
        k = next(9)
        k <= 4 && return words[next(length(words))] * "\r\n"
        k == 5 && return words[next(length(words))]
        k == 6 && return "\e[1A\r\e[K" * words[next(length(words))] * "\r\n"
        k == 7 && return "\e[2J\e[H"
        k == 8 && return "\r\n"
        return "\e[?1049h" * words[next(length(words))] * "\r\n" * "\e[?1049l"
    end
    for trial in 1:60
        n = next(4) + 1
        primary = next(n) - 1
        rows = next(3) + 3
        s = cp_setup_rows(n, rows; primary)
        mirror = String[]
        removed_ok = Ref(true)
        view = CP.CombinedView(0:(n - 1), s.logs, primary, s.view.pane;
            remove_rows = (rs, from, count) -> (removed_ok[] &= from + count - 1 <= length(mirror); deleteat!(mirror, from:(from + count - 1)); deleteat!(rs, from:(from + count - 1))),
            push_row = (rs, row) -> (push!(mirror, row); push!(rs, row)))
        t = 0
        barriers = UInt64[]
        for step in 1:80
            if next(3) == 1
                CP.feed_logs!(view, next(4))
                CP.publish!(view)
            elseif next(8) == 1
                # Input that ends a line is sent: later output is ordered after the primary's next line.
                t = Int(CP.barrier!(view, t + next(3)))
                push!(barriers, t)
            else
                r = next(n) - 1
                t += next(3)
                cp_print!(s, r, chunk(), t)
                next(12) == 1 && MPIEnsemble.VTParse.resize_screen!(s.terms[r + 1], rows + next(3) - 1, 60)
                if next(25) == 1
                    # The rank's session ends and a new one starts, as when the job is restarted.
                    CP_LL.end_session!(s.logs[r + 1], s.terms[r + 1], t)
                    s.terms[r + 1] = CP_LL.begin_session!(s.logs[r + 1], t, rows, 60; previous = "restarted")
                    r == primary && CP_PM.attach!(s.view.pane, s.terms[r + 1])
                end
            end
        end
        while CP.backlog(view) > 0
            CP.feed_logs!(view, next(5))
            CP.publish!(view)
        end
        CP.feed_logs!(view, 10)
        CP.publish!(view)
        logs = Dict(r => vcat(CP_LL.window(s.logs[r + 1], 1:length(s.logs[r + 1])), CP_LL.tail_lines(s.logs[r + 1])) for r in 0:(n - 1))
        batch = MPIEnsemble.CombinedStreams.combined_stream(logs, primary; barriers)
        @test cp_text(view.rows[1:view.nentries]) == cp_text([CP.entry_row(e) for e in batch])
        @test mirror == view.rows
        @test removed_ok[]
        @test !CP.publish!(view)
    end
end

@testset "rich text: visible characters, and a highlight that never crosses a tag" begin
    sel = CP_PM.SELECTION_CSS
    html = "<span style=\"color:red\">ab&nbsp;c</span>&amp;d"
    @test CP.visible_chars(html) == collect("ab c&d")
    @test CP.highlight_html(html, 2, 4) ==
        "<span style=\"color:red\">a<span style=\"$sel\">b&nbsp;c</span></span>&amp;d"
    @test CP.highlight_html(html, 1, 0) == html
    # A run that starts inside one span and ends after its close tag is split at the tag.
    crossing = "<span style=\"x\">ab</span>cd"
    @test CP.highlight_html(crossing, 2, 3) == "<span style=\"x\">a<span style=\"$sel\">b</span></span><span style=\"$sel\">c</span>d"
    @test_throws ArgumentError CP.visible_chars("<span")
    @test_throws ArgumentError CP.visible_chars("a&bogus;b")
end

@testset "combined rows: selection is drawn, copied with labels, and dropped by a change at it" begin
    s = cp_setup(2)
    cp_print!(s, 0, "alpha beta\r\n", 10)
    cp_print!(s, 1, "gamma delta\r\n", 11)
    @test cp_sync!(s.view)
    v = s.view
    i = findfirst(r -> occursin("alpha", r), cp_text(v.rows))
    j = findfirst(r -> occursin("gamma", r), cp_text(v.rows))
    @test i < j
    # The selection runs from the 'b' of "beta" to the end of the labelled line, and copies the label with its line.
    CP.row_select_start!(v, i, 7)
    CP.row_select_extend!(v, j, 9)
    @test CP.row_selected_text(v) == "beta\n[1] gamma"
    @test occursin(CP_PM.SELECTION_CSS, v.rows[i])
    @test !occursin(CP_PM.SELECTION_CSS, v.base[i])
    # A later line at the end of the output leaves the selection as it was.
    cp_print!(s, 0, "later\r\n", 20)
    @test cp_sync!(s.view)
    @test v.selection !== nothing
    @test CP.row_selected_text(v) == "beta\n[1] gamma"
    # A line that comes before the selected rows changes them, so the selection is dropped.
    cp_print!(s, 1, "early\r\n", 5)
    @test cp_sync!(s.view)
    @test v.selection === nothing
    @test !any(r -> occursin(CP_PM.SELECTION_CSS, r), v.rows)
end

@testset "combined rows: word, line, click and clear" begin
    s = cp_setup(2)
    cp_print!(s, 0, "alpha beta\r\n", 10)
    cp_print!(s, 1, "gamma delta\r\n", 11)
    cp_sync!(s.view)
    v = s.view
    i = findfirst(r -> occursin("alpha", r), cp_text(v.rows))
    j = findfirst(r -> occursin("gamma", r), cp_text(v.rows))
    CP.row_select_word!(v, i, 2)
    @test CP.row_selected_text(v) == "alpha"
    # The label of a line of another rank is not part of a word.
    CP.row_select_word!(v, j, 1)
    @test v.selection === nothing
    CP.row_select_line!(v, i)
    @test CP.row_selected_text(v) == "alpha beta"
    # A press that does not move leaves no selection; a word or line selection is kept.
    CP.row_select_start!(v, i, 2)
    CP.row_select_end!(v)
    @test v.selection === nothing
    CP.row_select_line!(v, i)
    CP.row_select_end!(v)
    @test CP.row_selected_text(v) == "alpha beta"
    CP.row_clear_selection!(v)
    @test CP.row_selected_text(v) === nothing
    @test !any(r -> occursin(CP_PM.SELECTION_CSS, r), v.rows)
    # A column past the end of a row selects up to its end; a row outside the view is an error.
    CP.row_select_start!(v, i, 99)
    CP.row_select_extend!(v, i, 1)
    @test CP.row_selected_text(v) == "alpha beta"
    @test_throws ArgumentError CP.row_select_start!(v, length(v.rows) + 1, 1)
end

@testset "combined rows: the labels of other ranks are copied with their lines" begin
    s = cp_setup(2)
    cp_print!(s, 0, "alpha beta\r\n", 10)
    cp_print!(s, 1, "gamma delta\r\n", 11)
    cp_sync!(s.view)
    v = s.view
    j = findfirst(r -> occursin("gamma", r), cp_text(v.rows))
    CP.row_select_line!(v, j)
    @test CP.row_selected_text(v) == "[1] gamma delta"
end
