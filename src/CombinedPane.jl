# Rows of the combined output pane, built without QML.
#
# A `CombinedView` follows the `RankLog`s of an MPI job and keeps a `CombinedStream` of their completed
# lines up to date. Its rows are what the pane shows, as HTML in the style of `PaneModel`: one row for each
# entry of the stream, then the live rows of the primary rank (see `live_rows`). A row of a line that the
# primary did not print starts with the label of the ranks that did, in colours that the program output
# does not use. Rows are not wrapped: the view wraps them to its width.
#
# `feed_logs!` reads the new entries of the logs into the stream, at most a given number per call and shared
# fairly between the ranks. `publish!` brings the rows up to date with the stream and the primary's live rows.
# Only the rows from the first change onwards are removed and added, through the callbacks of the view, so
# that a model can announce exactly those. Rows before the first change are not rendered again.
module CombinedPanes

using ..LineLog: RankLog, window
using ..CombinedStreams: CombinedStream, StreamEntry, feed!, entries, version, source_label
using ..PaneModel: Pane, entry_html, span_html, cells_html, shown_rows, cursor_position
using ..TabSet: drain_fairly!

export CombinedView, feed_logs!, publish!, live_rows, entry_row, backlog

# The label of a differing line: dark text on amber, so that it cannot be taken for program output.
const LABEL_CSS = "color:#1a1b26;background-color:#e0af68"

"""
    CombinedView(ranks, logs, primary, pane; rows = String[], remove_rows, push_row)

The combined output of the ranks `ranks`, whose logs are `logs` (the same length, in the same order), with
`primary` the primary rank and `pane` the primary rank's `Pane`, whose screen supplies the live rows. `rows`
is the vector that holds the pane's rows, and it must be empty. The view changes it through
`remove_rows(rows, from, count)`, which removes `count` rows from position `from`, and `push_row(rows, row)`,
which appends one. By default they change `rows` directly; a caller that announces changes to a model passes
functions that do so first.
"""
mutable struct CombinedView
    const primary::Int
    const ranks::Vector{Int}
    const logs::Vector{RankLog}
    const fed::Vector{Int}
    const stream::CombinedStream
    const pane::Pane
    const rows::Vector{String}
    const remove_rows::Function
    const push_row::Function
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
        pane::Pane; rows::Vector{String} = String[], remove_rows = default_remove_rows, push_row = default_push_row)
    length(ranks) == length(logs) ||
        throw(ArgumentError("$(length(ranks)) ranks were given with $(length(logs)) logs"))
    for (rank, log) in zip(ranks, logs)
        log.rank == rank || throw(ArgumentError("the log of rank $(log.rank) was given for rank $rank"))
    end
    isempty(rows) || throw(ArgumentError("the rows of a new combined view must be empty"))
    rs = collect(Int, ranks)
    return CombinedView(Int(primary), rs, collect(RankLog, logs), zeros(Int, length(rs)),
        CombinedStream(rs, primary), pane, rows, remove_rows, push_row, 0, typemax(Int), 1)
end

"""
    backlog(view) -> Int

The number of log entries that `feed_logs!` has not yet read.
"""
backlog(v::CombinedView) = sum(length(log) - n for (log, n) in zip(v.logs, v.fed))

"""
    feed_logs!(view, budget) -> Int

Read new entries of the logs into the stream, at most about `budget` in all, shared fairly between the ranks.
Returns the number read. The rows change at the next `publish!`.
"""
function feed_logs!(v::CombinedView, budget::Integer)
    total = 0
    v.offset = drain_fairly!(collect(eachindex(v.logs)), budget, v.offset) do i, limit
        have = length(v.logs[i])
        n = min(limit, have - v.fed[i])
        n > 0 || return 0
        new = window(v.logs[i], (v.fed[i] + 1):(v.fed[i] + n))
        before = version(v.stream)
        change = feed!(v.stream, v.ranks[i], new)
        v.fed[i] += n
        version(v.stream) == before || (v.dirty = min(v.dirty, change.first_changed))
        total += n
        return n
    end
    return total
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

"""
    live_rows(view) -> Vector{String}

The rows of the primary rank's screen that its log does not hold, such as the prompt, with the cursor drawn.
The live rows of the other ranks are not part of the combined output.
"""
function live_rows(v::CombinedView)
    shown = shown_rows(v.pane)
    cursor = cursor_position(v.pane, shown)
    return String[cells_html(item.cells; cursor_col = cursor !== nothing && cursor[1] == j ? cursor[2] : nothing)
        for (j, item) in enumerate(shown)]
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
