# Rows of the combined output pane, built without QML.
#
# A `CombinedView` follows the `RankLog`s of an MPI job and keeps a `CombinedStream` of their completed
# lines up to date. Its rows are what the pane shows, as HTML in the style of `PaneModel`: one row for each
# entry of the stream, then the live rows of the primary rank (see `live_rows`). A row of a line that the
# primary did not print starts with the label of the ranks that did, in colours that the program output
# does not use. Rows are not wrapped: the view wraps them to its width. A selection is a range of rows and columns
# (see `RowSelection`). Its characters are drawn with `SELECTION_CSS`; the rows keep their text without it in `base`,
# so that the selection can change without the rows being built again.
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
using ..PaneModel: Pane, entry_html, span_html, cells_html, shown_rows, cursor_position, word_range
using ..PaneModel: SELECTION_CSS
using ..TabSet: drain_fairly!

export CombinedView, RowSelection, feed_logs!, publish!, barrier!, live_rows, entry_row, backlog, set_live!,
    row_select_start!, row_select_extend!, row_select_word!, row_select_line!, row_select_end!, row_clear_selection!,
    row_selected_text

# The label of a differing line: dark text on amber, so that it cannot be taken for program output.
const LABEL_CSS = "color:#1a1b26;background-color:#e0af68"

"""
    RowSelection(anchor, focus, span)

A selection of the rows of a `CombinedView`. `anchor` and `focus` are `(row, col)` pairs: `row` indexes the view's
rows, and `col` is a 1-based index into the visible characters of that row (see `visible_chars`). Both ends are
inclusive. `span` is true for a word or line selection, which is kept on release even when it is one character wide.
"""
struct RowSelection
    anchor::Tuple{Int, Int}
    focus::Tuple{Int, Int}
    span::Bool
end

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
    # The rows as published, without the selection, and for each the number of characters of its label (see
    # `row_prefix`). `rows` holds the same rows with the selection drawn.
    const base::Vector{String}
    const prefixes::Vector{Int}
    # The live rows of the last `publish!`, without the selection.
    live_html::Vector{String}
    selection::Union{Nothing, RowSelection}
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
        typemax(Int), 1, String[], Int[], String[], nothing)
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
    row_prefix(entry) -> Int

The number of visible characters that `entry_row` puts before the line: the label, its brackets and the space after it.
Zero for a line of the primary rank.
"""
function row_prefix(e::StreamEntry)
    label = source_label(e)
    return label === nothing ? 0 : length(label) + 3
end

"""
    publish!(view) -> Bool

Bring `view.rows` up to date with the stream and the live rows. Returns whether any row changed. A selection is
dropped when a change reaches its last row, since the rows it covers are then not the rows it was made on.
"""
function publish!(v::CombinedView)
    es = entries(v.stream)
    live = live_rows(v)
    if v.dirty == typemax(Int) && live == v.live_html
        return false
    end
    start = min(v.dirty, v.nentries + 1)
    sel = v.selection
    if sel !== nothing && max(sel.anchor[1], sel.focus[1]) >= start
        # Rows from the first selected row on are published again, so that none of them keeps the highlight.
        start = min(start, first_selected_row(sel))
        v.selection = nothing
    end
    n = length(v.rows)
    if start <= n
        v.remove_rows(v.rows, start, n - start + 1)
        deleteat!(v.base, start:n)
        deleteat!(v.prefixes, start:n)
    end
    for i in start:length(es)
        push!(v.base, entry_row(es[i]))
        push!(v.prefixes, row_prefix(es[i]))
    end
    for row in live
        push!(v.base, row)
        push!(v.prefixes, 0)
    end
    v.nentries = length(es)
    v.live_html = live
    v.dirty = typemax(Int)
    for i in start:length(v.base)
        v.push_row(v.rows, displayed_row(v, i))
    end
    return true
end

# Rich text: the tags and visible characters of the HTML made by `html_escape` and `span_html`

# A visible character is a character or one of the entities that `html_escape` writes.
const ENTITY_CHARS = Dict("&nbsp;" => ' ', "&amp;" => '&', "&lt;" => '<', "&gt;" => '>', "&quot;" => '"')

# Splits rich text into `(is_tag, piece)` pairs: each tag, and each visible character as the text that encodes it.
function html_pieces(html::AbstractString)
    pieces = Tuple{Bool, String}[]
    i = firstindex(html)
    while i <= lastindex(html)
        c = html[i]
        j = if c == '<'
            findnext('>', html, i)
        elseif c == '&'
            findnext(';', html, i)
        else
            i
        end
        j === nothing && throw(ArgumentError("the rich text has markup that is not closed: $html"))
        push!(pieces, (c == '<', String(SubString(html, i, j))))
        i = nextind(html, j)
    end
    return pieces
end

function visible_char(piece::String)
    length(piece) == 1 && return only(piece)
    return get(ENTITY_CHARS, piece) do
        throw(ArgumentError("the rich text has the entity $piece, which is not known"))
    end
end

"""
    visible_chars(html) -> Vector{Char}

The characters that the rich text `html` shows, with its entities decoded and its tags left out.
"""
visible_chars(html::AbstractString) = Char[visible_char(p) for (is_tag, p) in html_pieces(html) if !is_tag]

# Writes the run `run` (its text as HTML), drawn as selected when `selected`.
function flush_run!(io::IO, run::IOBuffer, selected::Bool)
    text = String(take!(run))
    selected || return print(io, text)
    return print(io, "<span style=\"", SELECTION_CSS, "\">", text, "</span>")
end

# `html` with its visible characters `from` to `to` drawn as selected. Each run of selected characters is wrapped in
# its own span, inside the tags around it, so that no span crosses a tag.
function highlight_html(html::AbstractString, from::Integer, to::Integer)
    io = IOBuffer()
    run = IOBuffer()
    in_run = false
    col = 0
    for (is_tag, piece) in html_pieces(html)
        if is_tag
            flush_run!(io, run, in_run)
            in_run = false
            print(io, piece)
        else
            col += 1
            selected = from <= col <= to
            if selected != in_run
                flush_run!(io, run, in_run)
                in_run = selected
            end
            print(run, piece)
        end
    end
    flush_run!(io, run, in_run)
    return String(take!(io))
end

# Row `i` as the pane shows it: its base row, with the part that the selection covers drawn as selected.
function displayed_row(v::CombinedView, i::Integer)
    sel = v.selection
    sel === nothing && return v.base[i]
    a, b = ordered_ends(sel)
    a[1] <= i <= b[1] || return v.base[i]
    from = i == a[1] ? a[2] : 1
    to = i == b[1] ? b[2] : typemax(Int)
    return highlight_html(v.base[i], from, to)
end

ordered_ends(sel::RowSelection) = sel.anchor <= sel.focus ? (sel.anchor, sel.focus) : (sel.focus, sel.anchor)

first_selected_row(::Nothing) = typemax(Int)
first_selected_row(sel::RowSelection) = min(sel.anchor[1], sel.focus[1])

# Replace the selection, and publish again the rows from the first row of the old or the new selection on.
function set_selection!(v::CombinedView, sel::Union{Nothing, RowSelection})
    from = min(first_selected_row(v.selection), first_selected_row(sel))
    v.selection = sel
    from > length(v.base) && return nothing
    n = length(v.rows)
    v.remove_rows(v.rows, from, n - from + 1)
    for i in from:length(v.base)
        v.push_row(v.rows, displayed_row(v, i))
    end
    return nothing
end

function check_row(v::CombinedView, row::Integer)
    1 <= row <= length(v.base) || throw(ArgumentError("row $row is not one of the $(length(v.base)) rows of the view"))
    return Int(row)
end

# Columns are clamped to the visible characters of the row, so that a press past the end of a line selects its end.
clamp_col(v::CombinedView, row::Int, col::Integer) = clamp(Int(col), 1, max(1, length(visible_chars(v.base[row]))))

"""
    row_select_start!(view, row, col)

Start a selection at column `col` of row `row`, replacing any selection.
"""
function row_select_start!(v::CombinedView, row::Integer, col::Integer)
    r = check_row(v, row)
    point = (r, clamp_col(v, r, col))
    set_selection!(v, RowSelection(point, point, false))
    return nothing
end

"""
    row_select_extend!(view, row, col)

Move the focus of the selection to column `col` of row `row`. Without a selection, this starts one there.
"""
function row_select_extend!(v::CombinedView, row::Integer, col::Integer)
    r = check_row(v, row)
    point = (r, clamp_col(v, r, col))
    anchor = v.selection === nothing ? point : v.selection.anchor
    set_selection!(v, RowSelection(anchor, point, false))
    return nothing
end

"""
    row_select_word!(view, row, col)

Select the word under column `col` of row `row`, as `PaneModel.word_range` defines it. Clears the selection when that
column is not part of a word, or is in the label of a line of another rank.
"""
function row_select_word!(v::CombinedView, row::Integer, col::Integer)
    r = check_row(v, row)
    c = clamp_col(v, r, col)
    chars = visible_chars(v.base[r])
    w = word_range(chars, c)
    if isempty(w) || c <= v.prefixes[r]
        set_selection!(v, nothing)
    else
        set_selection!(v, RowSelection((r, first(w)), (r, last(w)), true))
    end
    return nothing
end

"""
    row_select_line!(view, row)

Select all the visible characters of row `row`.
"""
function row_select_line!(v::CombinedView, row::Integer)
    r = check_row(v, row)
    n = length(visible_chars(v.base[r]))
    set_selection!(v, n == 0 ? nothing : RowSelection((r, 1), (r, n), true))
    return nothing
end

"""
    row_select_end!(view)

Finish a drag or click. A plain press that did not move leaves no selection, as in a terminal.
"""
function row_select_end!(v::CombinedView)
    sel = v.selection
    if sel !== nothing && !sel.span && sel.anchor == sel.focus
        set_selection!(v, nothing)
    end
    return nothing
end

"""
    row_clear_selection!(view)

Remove the selection, if there is one.
"""
row_clear_selection!(v::CombinedView) = set_selection!(v, nothing)

"""
    row_selected_text(view) -> Union{Nothing, String}

The text of the selection, or `nothing` without one. Rows are joined by newlines, and trailing blanks are removed from
each row. The label of a line of another rank is copied with the line.
"""
function row_selected_text(v::CombinedView)
    sel = v.selection
    sel === nothing && return nothing
    a, b = ordered_ends(sel)
    io = IOBuffer()
    for i in a[1]:b[1]
        chars = visible_chars(v.base[i])
        from = i == a[1] ? a[2] : 1
        to = min(i == b[1] ? b[2] : length(chars), length(chars))
        seg = from <= to ? chars[from:to] : Char[]
        k = findlast(!=(' '), seg)
        seg = k === nothing ? Char[] : seg[1:k]
        i > a[1] && print(io, '\n')
        print(io, join(seg))
    end
    return String(take!(io))
end

end # module CombinedPanes
