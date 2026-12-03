# Rows of the combined output pane, built without QML.
#
# A `CombinedView` follows the `RankLog`s of an MPI job and keeps a `CombinedStream` of their completed
# lines up to date. Its rows are what the pane shows, as HTML in the style of `PaneModel`: one row for each
# entry of the stream, then the live rows of the primary rank (see `live_rows`). A row of a line that the
# primary did not print starts with the label of the ranks that did, in colours that the program output
# does not use. Rows are not wrapped: the view wraps them to its width.
#
# The lines of a rank are its log entries followed by its tail, the complete lines that are still on its
# screen (see `LineLog.tail_lines`). A short output, such as one number printed by every rank, is
# therefore shown while it is on the screens. The tail can change until its lines leave the screen, and
# the rows of the stream change with it.
#
# `feed_logs!` reads the new entries and the tails of the logs into the stream, at most a given number of
# entries per call and shared fairly between the ranks. `publish!` brings the rows up to date with the stream
# and the live rows of the live rank, which is the primary unless `set_live!` says otherwise.
# Only the rows from the first change onwards are removed and added, through the callbacks of the view, so
# that a model can announce exactly those. Rows before the first change are not rendered again.
module CombinedPanes

using ..LineLog: RankLog, LogEntry, read_from
using ..CombinedStreams: CombinedStream, StreamEntry, feed!, add_barrier!, latest, entries, version, source_label
using ..VTParse: cursor_line_start
using ..PaneModel: Pane, entry_html, span_html, cells_html, shown_rows, cursor_position
using ..TabSet: drain_fairly!

export CombinedView, feed_logs!, publish!, barrier!, live_rows, entry_row, backlog, set_live!

# The label of a differing line: dark text on amber, so that it cannot be taken for program output.
const LABEL_CSS = "color:#1a1b26;background-color:#e0af68"

"""
    CombinedView(ranks, logs, primary, pane; rows = String[], remove_rows, push_row, barriers = [])

The combined output of the ranks `ranks`, whose logs are `logs` (the same length, in the same order), with
`primary` the primary rank and `pane` the primary rank's `Pane`, whose screen supplies the live rows until
`set_live!` changes them. `rows` is the vector that holds the pane's rows, and it must be empty. The view changes it
through `remove_rows(rows, from, count)`, which removes `count` rows from position `from`, and `push_row(rows, row)`,
which appends one. By default they change `rows` directly; a caller that announces changes to a model passes
functions that do so first. `barriers` are the times of earlier calls of `barrier!`, which a view made later keeps.
"""
mutable struct CombinedView
    const primary::Int
    # The rank whose screen supplies the live rows, and its pane.
    live::Int
    const ranks::Vector{Int}
    const logs::Vector{RankLog}
    const fed::Vector{Int}
    # Version of each log (see `LineLog.read_from`) when its tail was last read, or 0.
    const versions::Vector{Int}
    const stream::CombinedStream
    pane::Pane
    const rows::Vector{String}
    const remove_rows::Function
    const push_row::Function
    # For each rank, whether the stream holds its tail. The live rows of the live rank start at the cursor's line
    # when it does.
    const tails_in_stream::Vector{Bool}
    # Number of rows of `rows` that are entries of the stream; the rest are live rows.
    nentries::Int
    # Lowest stream position changed since the last `publish!`, or `typemax(Int)`.
    dirty::Int
    # Where the next `feed_logs!` starts its rounds (see `TabSet.drain_fairly!`).
    offset::Int
end

default_remove_rows(rows::Vector{String}, from::Integer, count::Integer) = deleteat!(rows, from:(from + count - 1))
default_push_row(rows::Vector{String}, row::String) = push!(rows, row)

function CombinedView(ranks::AbstractVector{<:Integer}, logs::AbstractVector{RankLog}, primary::Integer,
        pane::Pane; rows::Vector{String} = String[], remove_rows = default_remove_rows, push_row = default_push_row,
        barriers::AbstractVector{<:Integer} = UInt64[])
    length(ranks) == length(logs) ||
        throw(ArgumentError("$(length(ranks)) ranks were given with $(length(logs)) logs"))
    for (rank, log) in zip(ranks, logs)
        log.rank == rank || throw(ArgumentError("the log of rank $(log.rank) was given for rank $rank"))
    end
    isempty(rows) || throw(ArgumentError("the rows of a new combined view must be empty"))
    rs = collect(Int, ranks)
    stream = CombinedStream(rs, primary)
    for b in barriers
        add_barrier!(stream, b)
    end
    return CombinedView(Int(primary), Int(primary), rs, collect(RankLog, logs), zeros(Int, length(rs)),
        zeros(Int, length(rs)), stream, pane, rows, remove_rows, push_row, fill(false, length(rs)), 0,
        typemax(Int), 1)
end

"""
    set_live!(view, rank, pane)

Take the live rows from the screen of `rank`, which is shown in `pane`, instead of the screen of the rank that was live
before. `rank` must be a rank of the view. The stream is not changed: each rank's tail is in it, or not, whichever rank
is live.
"""
function set_live!(v::CombinedView, rank::Integer, pane::Pane)
    rank in v.ranks || throw(ArgumentError("rank $rank is not one of the ranks $(v.ranks) of this view"))
    v.live = Int(rank)
    v.pane = pane
    return nothing
end

"""
    backlog(view) -> Int

The number of log entries that `feed_logs!` has not yet read.
"""
backlog(v::CombinedView) = sum(length(log) - n for (log, n) in zip(v.logs, v.fed))

"""
    feed_logs!(view, budget) -> Int

Read new entries of the logs into the stream, at most about `budget` in all, shared fairly between the ranks.
Returns the number read. The tail of a log is read once the log's entries have all been read, and until then the
rank has no tail in the stream. The rows change at the next `publish!`.
"""
function feed_logs!(v::CombinedView, budget::Integer)
    total = 0
    v.offset = drain_fairly!(collect(eachindex(v.logs)), budget, v.offset) do i, limit
        r = read_from(v.logs[i], v.fed[i], limit)
        n = length(r.entries)
        caught_up = v.fed[i] + n == r.length
        had_tail = v.versions[i] != 0
        n > 0 || (caught_up && r.version != v.versions[i]) || (!caught_up && had_tail) || return 0
        before = version(v.stream)
        change = feed!(v.stream, v.ranks[i], r.entries; tail = caught_up ? r.tail : LogEntry[])
        v.fed[i] += n
        v.versions[i] = caught_up ? r.version : 0
        v.tails_in_stream[i] = caught_up
        version(v.stream) == before || (v.dirty = min(v.dirty, change.first_changed))
        total += n
        return n
    end
    return total
end

"""
    barrier!(view, t_ns = time_ns())

Record that input that ends a line, such as the Return key, has just been sent to the ranks, and return the time of
the barrier, `t_ns` or, if the stream has already read a later entry, the time after it. The lines that the ranks print in answer are ordered after the primary rank's line that completes next,
the echo of the command, whatever their arrival times (see `CombinedStreams`).
"""
function barrier!(v::CombinedView, t_ns::Integer = time_ns())
    b = max(UInt64(t_ns), latest(v.stream) + 1)
    add_barrier!(v.stream, b)
    return b
end

"""
    entry_row(entry) -> String

The row of a stream entry: its line, preceded by the label of its ranks unless it is the primary's.
"""
function entry_row(e::StreamEntry)
    body = entry_html(e.line)
    label = source_label(e)
    label === nothing && return body
    return string(span_html("[$label]", LABEL_CSS), "&nbsp;", body)
end

# Position in `shown` of the first row that is not a complete line above the cursor's line. The pending rows of
# the scroll region belong to the line at the top of the region.
function first_live_row(term, shown)
    term === nothing && return 1
    stop = cursor_line_start(term)
    j = findfirst(item -> item.row == 0 ? term.top >= stop : item.row >= stop, shown)
    return j === nothing ? length(shown) + 1 : j
end

"""
    live_rows(view) -> Vector{String}

The rows of the live rank's screen that the stream does not hold, with the cursor drawn: the line that
holds the cursor, such as the prompt, and the rows below it. The complete lines above it are entries of the
stream, but are live rows while the stream does not hold the live rank's tail (see `feed_logs!`). The live rows of
the other ranks are not part of the view.
"""
function live_rows(v::CombinedView)
    shown = shown_rows(v.pane)
    cursor = cursor_position(v.pane, shown)
    in_stream = v.tails_in_stream[findfirst(==(v.live), v.ranks)]
    first_live = in_stream ? first_live_row(v.pane.term, shown) : 1
    return String[cells_html(item.cells; cursor_col = cursor !== nothing && cursor[1] == j ? cursor[2] : nothing)
        for (j, item) in enumerate(shown) if j >= first_live]
end

"""
    publish!(view) -> Bool

Bring `view.rows` up to date with the stream and the live rows. Returns whether any row changed.
"""
function publish!(v::CombinedView)
    es = entries(v.stream)
    live = live_rows(v)
    start = min(v.dirty, v.nentries + 1)
    if v.dirty == typemax(Int) && live == @view v.rows[(v.nentries + 1):end]
        return false
    end
    n = length(v.rows)
    start <= n && v.remove_rows(v.rows, start, n - start + 1)
    for i in start:length(es)
        v.push_row(v.rows, entry_row(es[i]))
    end
    for row in live
        v.push_row(v.rows, row)
    end
    v.nentries = length(es)
    v.dirty = typemax(Int)
    return true
end

end # module CombinedPanes
