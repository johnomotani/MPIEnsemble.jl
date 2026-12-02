# The primary rank's output with the lines that differ from it merged in.
#
# The stream holds every entry of the primary rank's log, and one entry for each line that another
# rank printed and the primary did not (see `OutputCompare`). Entries are ordered by their sort time,
# then the primary's before other ranks', then by rank, then by position in the rank's log. A
# differing line that several ranks printed is one entry carrying all of those ranks.
#
# Barriers: the combined pane sends input to every rank, and a barrier is the time at which input that
# ends a line was sent. The output that the input causes follows the primary's own line that completes
# first at or after the barrier, the echo of the command, whichever rank prints first. A line of another
# rank with time `t` has sort time `max(t, a)` for the last barrier `b <= t`, where `a` is the earliest
# time `>= b` of an entry of the primary, the barrier's anchor, and `typemax(UInt64)` while there is none,
# which puts the line after everything. A line of the primary and every line before the first barrier
# has its own time as sort time.
#
# `combined_stream` builds the stream from complete logs. `CombinedStream` builds the same stream
# from entries as they arrive, and from the tails of the logs: the complete lines that are still on a
# rank's screen (see `LineLog.tail_lines`). A rank's tail follows its log entries as if it were part of
# the log, and is replaced as a whole whenever the rank's entries are fed.
#
# Grouping: ranks that print the same differing line (equal `line_key`) share an entry. The k-th
# occurrence of a key in each rank's differing lines belongs to the k-th entry for that key, so a
# rank that printed a line twice appears in the first two entries for it. An entry takes the line
# and the time of the member with the earliest (sort time, rank, position in log).
#
# Restart entries: a restart of the primary is an entry of the stream with source `PRIMARY`, marking
# the boundary in the primary's output. Restart entries of other ranks have no key, are not compared
# and do not appear in the stream.
module CombinedStreams

using ..LineLog: LogEntry
using ..OutputCompare: line_key

export Primary, PRIMARY, StreamEntry, rank_label, source_label, combined_stream, CombinedStream,
    feed!, add_barrier!, latest, entries, version

"""
    Primary

Type of `PRIMARY`, the source of the entries that come from the primary rank.
"""
struct Primary end

"""
    PRIMARY

The `source` of an entry of the primary rank's own output, which has no label.
"""
const PRIMARY = Primary()

"""
    StreamEntry

One entry of the combined stream.

- `line`: the `LineLog.LogEntry` it shows (text, spans, rank, session, kind). For a group it is the
  entry of the member that printed it first.
- `t_ns`: the timestamp of `line`.
- `key_ns`: the sort time of the entry, which is `t_ns` unless a barrier moves it (see the top of the file).
- `source`: `PRIMARY`, or the sorted `Vector{Int}` of ranks that printed the line.
- `index`: the position of `line` in the log of `line.rank`, counting from 1.
"""
struct StreamEntry
    line::LogEntry
    t_ns::UInt64
    source::Union{Primary, Vector{Int}}
    index::Int
    key_ns::UInt64
end

StreamEntry(line, t_ns, source, index) = StreamEntry(line, t_ns, source, index, t_ns)

same_line(a::LogEntry, b::LogEntry) =
    a === b || (a.rank == b.rank && a.session == b.session && a.t_ns == b.t_ns && a.kind === b.kind &&
        a.text == b.text && a.nrows == b.nrows && a.spans == b.spans)

Base.:(==)(a::StreamEntry, b::StreamEntry) =
    same_line(a.line, b.line) && a.t_ns == b.t_ns && a.key_ns == b.key_ns && a.source == b.source && a.index == b.index
Base.hash(a::StreamEntry, h::UInt) = hash((a.t_ns, a.source, a.index, a.line.rank), h)

# Sort time, the primary before other ranks, rank, position in the rank's log.
sortkey(e::StreamEntry) = (e.key_ns, Int(!(e.source isa Primary)), e.line.rank, e.index)

"""
    rank_label(ranks) -> String

The compact label of a set of ranks, `ranks` being any collection of distinct non-negative integers,
in any order. Runs of three or more consecutive ranks are written as ranges, other ranks singly,
separated by commas: `"3"`, `"1,2"`, `"1-3,5"`, `"0,2-4"`. Two consecutive ranks are not a range
because `"1,2"` is no longer than `"1-2"`. Throws an `ArgumentError` for an empty collection, a
negative rank or a rank that occurs twice.
"""
function rank_label(ranks)
    rs = sort!(collect(Int, ranks))
    isempty(rs) && throw(ArgumentError("a label needs at least one rank"))
    first(rs) < 0 && throw(ArgumentError("ranks must not be negative: $(first(rs))"))
    for i in eachindex(rs)
        i == firstindex(rs) && continue
        rs[i] == rs[i - 1] && throw(ArgumentError("rank $(rs[i]) occurs more than once"))
    end
    parts = String[]
    i = firstindex(rs)
    while i <= lastindex(rs)
        j = i
        while j < lastindex(rs) && rs[j + 1] == rs[j] + 1
            j += 1
        end
        if j - i >= 2
            push!(parts, string(rs[i], "-", rs[j]))
        else
            for m in i:j
                push!(parts, string(rs[m]))
            end
        end
        i = j + 1
    end
    return join(parts, ",")
end

"""
    source_label(entry) -> Union{Nothing, String}

`nothing` for an entry of the primary rank, otherwise `rank_label` of its ranks.
"""
source_label(e::StreamEntry) = e.source isa Primary ? nothing : rank_label(e.source)

function check_entry(rank, e::LogEntry)
    e.rank == rank || throw(ArgumentError("an entry of rank $(e.rank) was supplied for rank $(rank)"))
    e.kind in (:line, :restart) || throw(ArgumentError("unknown entry kind $(repr(e.kind))"))
    return nothing
end

# The sort time of a line of another rank with time `t`, given the barriers, the times of the primary's
# entries, sorted, and a function that gives the anchor of a barrier.
function sort_time(barriers::AbstractVector{UInt64}, anchor, t::UInt64)
    i = searchsortedlast(barriers, t)
    return i == 0 ? t : max(t, anchor(i))
end

# The earliest time `>= b` in the sorted `times`, or `typemax(UInt64)`.
function anchor_time(times::AbstractVector{UInt64}, b::UInt64)
    i = searchsortedfirst(times, b)
    return i <= length(times) ? times[i] : typemax(UInt64)
end

# A group of ranks that printed the same differing line: the (rank, line, index) of each member. `sorted(t)` is the
# sort time of a line with time `t`.
function group_entry(members::Vector{Tuple{Int, LogEntry, Int}}, sorted = identity)
    best = members[1]
    for m in members
        (sorted(m[2].t_ns), m[1], m[3]) < (sorted(best[2].t_ns), best[1], best[3]) && (best = m)
    end
    return StreamEntry(best[2], best[2].t_ns, sort!([m[1] for m in members]), best[3], sorted(best[2].t_ns))
end

"""
    combined_stream(logs, primary; barriers = []) -> Vector{StreamEntry}

The combined stream of `logs`, an `AbstractDict` from rank to an `AbstractVector` of
`LineLog.LogEntry` (each entry's `rank` must be its key), with `primary` the key of the primary
rank, and `barriers` the barrier times (see the top of the file), in any order. Throws an `ArgumentError`
if `primary` is not a key or an entry has the wrong rank.
"""
function combined_stream(logs::AbstractDict, primary; barriers = UInt64[])
    bs = sort!(unique(collect(UInt64, barriers)))
    haskey(logs, primary) || throw(ArgumentError("the primary rank $(primary) is not one of the ranks $(sort!(collect(keys(logs))))"))
    out = StreamEntry[]
    known = Set{String}()
    ptimes = UInt64[]
    for (i, e) in enumerate(logs[primary])
        check_entry(primary, e)
        push!(out, StreamEntry(e, e.t_ns, PRIMARY, i))
        push!(ptimes, e.t_ns)
        e.kind === :line && push!(known, line_key(e))
    end
    sort!(ptimes)
    sorted = t -> sort_time(bs, i -> anchor_time(ptimes, bs[i]), t)
    groups = Dict{Tuple{String, Int}, Vector{Tuple{Int, LogEntry, Int}}}()
    for rank in sort!(collect(keys(logs)))
        rank == primary && continue
        seen = Dict{String, Int}()
        for (i, e) in enumerate(logs[rank])
            check_entry(rank, e)
            e.kind === :line || continue
            key = line_key(e)
            key in known && continue
            k = seen[key] = get(seen, key, 0) + 1
            push!(get!(Vector{Tuple{Int, LogEntry, Int}}, groups, (key, k)), (rank, e, i))
        end
    end
    for members in values(groups)
        push!(out, group_entry(members, sorted))
    end
    return sort!(out; by = sortkey)
end

# A line of one rank, with its rank and its position in the rank's sequence of log entries and tail lines.
const Member = Tuple{Int, LogEntry, Int}

# A line of another rank that a barrier can move: its time, rank and position, and the group it belongs to.
struct Registered
    t::UInt64
    rank::Int
    index::Int
    key::String
    k::Int
end

regkey(r::Registered) = (r.t, r.rank, r.index)
regkey(t::Tuple) = t

# Differing lines of one key: the committed members of its groups by occurrence number, the occurrences
# committed per rank, the tail members per rank, and the stream entry that each group has in the stream.
mutable struct KeyState
    const groups::Vector{Vector{Member}}
    const counts::Dict{Int, Int}
    const tails::Dict{Int, Vector{Member}}
    const shown::Vector{Union{Nothing, StreamEntry}}
end

KeyState() = KeyState(Vector{Member}[], Dict{Int, Int}(), Dict{Int, Vector{Member}}(), Union{Nothing, StreamEntry}[])

"""
    CombinedStream(ranks, primary)

Incremental form of `combined_stream` for the ranks `ranks` (distinct integers) with `primary` one
of them. Feed entries with `feed!`; `entries(stream)` is then equal to `combined_stream` of all
entries fed so far, each followed by the rank's current tail. A line of another rank is in the stream
while the primary has not printed its key; when the primary prints it, every entry for that key leaves
the stream, and a line of the primary's tail has the same effect until the tail changes. A group gains
ranks as they print the line.

Each `feed!` costs time proportional to the number of entries fed and of tail lines, times the
logarithm of the stream length for each stream entry added or removed, plus the cost of moving the later
entries of the stream when an entry is inserted or removed anywhere but at the end.
"""
struct CombinedStream
    primary::Int
    ranks::Vector{Int}
    known::Set{String}                                   # keys of the primary's committed lines
    lengths::Dict{Int, Int}                              # committed entries fed, per rank
    tails::Dict{Int, Vector{LogEntry}}
    ptail::Dict{String, Int}                             # occurrences of each key in the primary's tail
    ptail_entries::Vector{StreamEntry}
    keys::Dict{String, KeyState}
    merged::Vector{StreamEntry}
    version::Base.RefValue{Int}
    barriers::Vector{UInt64}                             # increasing
    anchors::Vector{UInt64}                              # the anchor of each barrier
    ptimes::Vector{UInt64}                               # times of the primary's entries, sorted
    registry::Vector{Registered}                         # lines of other ranks at or after the first barrier, sorted
    latest::Base.RefValue{UInt64}                        # the greatest time of any entry fed
end

function CombinedStream(ranks, primary)
    rs = collect(Int, ranks)
    allunique(rs) || throw(ArgumentError("ranks must be distinct: $(rs)"))
    primary in rs || throw(ArgumentError("the primary rank $(primary) is not one of the ranks $(rs)"))
    return CombinedStream(Int(primary), rs, Set{String}(), Dict(r => 0 for r in rs),
        Dict(r => LogEntry[] for r in rs), Dict{String, Int}(), StreamEntry[], Dict{String, KeyState}(),
        StreamEntry[], Ref(0), UInt64[], UInt64[], UInt64[], Registered[], Ref(UInt64(0)))
end

"""
    entries(stream) -> Vector{StreamEntry}

The current combined stream. The vector belongs to `stream` and changes with `feed!`; do not modify it.
"""
entries(s::CombinedStream) = s.merged

"""
    version(stream) -> Int

Number of `feed!` calls so far that changed the stream.
"""
version(s::CombinedStream) = s.version[]

"""
    latest(stream) -> UInt64

The greatest time of any entry fed so far, 0 before the first. A barrier must be later.
"""
latest(s::CombinedStream) = s.latest[]

# The sort time of a line of another rank with time `t`.
sorted_time(s::CombinedStream, t::UInt64) = sort_time(s.barriers, i -> s.anchors[i], t)

function register!(s::CombinedStream, t::UInt64, rank::Int, index::Int, key::String, k::Int)
    (isempty(s.barriers) || t < s.barriers[1]) && return nothing
    r = Registered(t, rank, index, key, k)
    insert!(s.registry, searchsortedfirst(s.registry, regkey(r); by = regkey), r)
    return nothing
end

function unregister!(s::CombinedStream, t::UInt64, rank::Int, index::Int)
    i = searchsortedfirst(s.registry, (t, rank, index); by = regkey)
    i <= length(s.registry) && regkey(s.registry[i]) == (t, rank, index) && deleteat!(s.registry, i)
    return nothing
end

# Mark the groups of the registered lines with times in `lo:hi-1` to be derived again.
function mark_window!(s::CombinedStream, dirty, lo::UInt64, hi::UInt64)
    i = searchsortedfirst(s.registry, (lo, -1, -1); by = regkey)
    while i <= length(s.registry) && s.registry[i].t < hi
        r = s.registry[i]
        mark!(dirty, r.key, r.k:r.k)
        i += 1
    end
    return nothing
end

# Bring the anchors of the barriers up to date after the time `x` was inserted into or removed from `ptimes`,
# and mark the lines whose sort times change. Anchors do not decrease with the barrier, so the barriers to look at
# are the ones from the last with a time at or before `x` downwards, until one is not affected.
function ptime_changed!(s::CombinedStream, dirty, x::UInt64, inserted::Bool)
    i = searchsortedlast(s.barriers, x)
    while i >= 1
        old = s.anchors[i]
        (inserted ? old <= x : old != x) && break
        new = anchor_time(s.ptimes, s.barriers[i])
        if new != old
            s.anchors[i] = new
            hi = i < length(s.barriers) ? s.barriers[i + 1] : typemax(UInt64)
            mark_window!(s, dirty, s.barriers[i], min(hi, max(old, new)))
        end
        i -= 1
    end
    return nothing
end

function insert_ptime!(s::CombinedStream, dirty, x::UInt64)
    insert!(s.ptimes, searchsortedfirst(s.ptimes, x), x)
    return ptime_changed!(s, dirty, x, true)
end

function remove_ptime!(s::CombinedStream, dirty, x::UInt64)
    i = searchsortedfirst(s.ptimes, x)
    (i <= length(s.ptimes) && s.ptimes[i] == x) || error("time $x of an entry of the primary is missing")
    deleteat!(s.ptimes, i)
    return ptime_changed!(s, dirty, x, false)
end

"""
    add_barrier!(stream, t)

Add a barrier at time `t` (see the top of the file), which must be later than `latest(stream)` and than the
earlier barriers. The lines fed so far all have earlier times, so the stream does not change.
"""
function add_barrier!(s::CombinedStream, t::Integer)
    b = UInt64(t)
    b > s.latest[] || throw(ArgumentError("the barrier at $b is not later than the entry at $(s.latest[])"))
    (isempty(s.barriers) || b > last(s.barriers)) ||
        throw(ArgumentError("the barrier at $b is not later than the barrier at $(last(s.barriers))"))
    push!(s.barriers, b)
    push!(s.anchors, anchor_time(s.ptimes, b))
    return nothing
end

# Net changes of one `feed!`: for each sort key that was touched, the entry there before and after.
const Changes = Dict{Tuple{UInt64, Int, Int, Int}, Tuple{Union{Nothing, StreamEntry}, Union{Nothing, StreamEntry}}}

function put_entry!(s::CombinedStream, changes::Changes, e::StreamEntry)
    pos = searchsortedfirst(s.merged, e; by = sortkey)
    insert!(s.merged, pos, e)
    k = sortkey(e)
    changes[k] = (haskey(changes, k) ? changes[k][1] : nothing, e)
    return nothing
end

function del_entry!(s::CombinedStream, changes::Changes, e::StreamEntry)
    pos = searchsortedfirst(s.merged, e; by = sortkey)
    (pos <= length(s.merged) && s.merged[pos] == e) || error("entry of rank $(e.line.rank) at index $(e.index) is missing from the stream")
    deleteat!(s.merged, pos)
    k = sortkey(e)
    changes[k] = (haskey(changes, k) ? changes[k][1] : e, nothing)
    return nothing
end

# Whether the lines with `key` of other ranks are withdrawn, because the primary printed it.
withdrawn(s::CombinedStream, key::String) = key in s.known || get(s.ptail, key, 0) > 0

# Groups of `key` that have to be derived again: the occurrence numbers `lo:hi`, merged over calls.
function mark!(dirty::Dict{String, UnitRange{Int}}, key::String, r::UnitRange{Int})
    isempty(r) && return nothing
    old = get(dirty, key, r)
    dirty[key] = min(first(old), first(r)):max(last(old), last(r))
    return nothing
end

# Make the stream entry of the k-th group of `key` what its members and the primary's lines make it. The
# entry that leaves is removed here and the one that arrives is returned, for the caller to insert once every
# group has been derived: a line of one key can take the sort key of a line that another key gives up.
function derive_group!(s::CombinedStream, changes::Changes, key::String, ks::KeyState, k::Int)
    want = nothing
    if !withdrawn(s, key)
        members = Member[]
        k <= length(ks.groups) && append!(members, ks.groups[k])
        for (r, tail) in ks.tails
            j = k - get(ks.counts, r, 0)
            1 <= j <= length(tail) && push!(members, tail[j])
        end
        isempty(members) || (want = group_entry(members, t -> sorted_time(s, t)))
    end
    while length(ks.shown) < k
        push!(ks.shown, nothing)
    end
    old = ks.shown[k]
    old == want && return nothing
    old === nothing || del_entry!(s, changes, old)
    ks.shown[k] = want
    return want
end

"""
    feed!(stream, rank, new_entries; tail = []) -> (; first_changed)

Append `new_entries`, new `LineLog.LogEntry`s of `rank` in arrival order, and replace the tail of `rank`
with `tail`, lines that follow its entries, and update the stream. A tail replaces the previous one, so
a call that gives none removes it. Throws an `ArgumentError` for a rank that is not in `stream`, an entry of
another rank, or a `:restart` entry in the tail.
`first_changed` is the lowest position in `entries(stream)` where an entry was inserted, removed or
replaced; entries before it are as before the call. It is `length(entries(stream)) + 1` when
nothing changed.
"""
function feed!(s::CombinedStream, rank::Integer, new_entries::AbstractVector{LogEntry};
        tail::AbstractVector{LogEntry} = LogEntry[])
    haskey(s.lengths, rank) || throw(ArgumentError("rank $(rank) is not one of the ranks $(s.ranks)"))
    for e in new_entries
        check_entry(rank, e)
    end
    for e in tail
        check_entry(rank, e)
        e.kind === :line || throw(ArgumentError("a $(repr(e.kind)) entry of rank $(rank) cannot be in a tail"))
    end
    old_tail = s.tails[rank]
    if isempty(new_entries) && length(old_tail) == length(tail) && all(same_line(a, b) for (a, b) in zip(old_tail, tail))
        return (; first_changed = length(s.merged) + 1)
    end
    for e in new_entries
        s.latest[] = max(s.latest[], e.t_ns)
    end
    for e in tail
        s.latest[] = max(s.latest[], e.t_ns)
    end
    changes = Changes()
    dirty = Dict{String, UnitRange{Int}}()
    if rank == s.primary
        feed_primary!(s, changes, dirty, new_entries, tail)
    else
        feed_other!(s, changes, dirty, Int(rank), new_entries, tail)
    end
    arrivals = StreamEntry[]
    for (key, r) in dirty
        ks = get(s.keys, key, nothing)
        ks === nothing && continue
        for k in first(r):min(last(r), max(length(ks.shown), length(ks.groups), maximum(
                (get(ks.counts, q, 0) + length(t) for (q, t) in ks.tails); init = 0)))
            e = derive_group!(s, changes, key, ks, k)
            e === nothing || push!(arrivals, e)
        end
        while !isempty(ks.shown) && last(ks.shown) === nothing
            pop!(ks.shown)
        end
        if key in s.known || (isempty(ks.groups) && isempty(ks.tails))
            delete!(s.keys, key)
        end
    end
    for e in arrivals
        put_entry!(s, changes, e)
    end
    first_changed = typemax(Int)
    for (k, (before, after)) in changes
        before == after && continue
        first_changed = min(first_changed, searchsortedfirst(s.merged, k; lt = (e, key) -> sortkey(e) < key))
    end
    first_changed == typemax(Int) || (s.version[] += 1)
    return (; first_changed = min(first_changed, length(s.merged) + 1))
end

function feed_primary!(s::CombinedStream, changes::Changes, dirty, new_entries, tail)
    # Whether each key that this call may affect was withdrawn before it.
    before = Dict{String, Bool}()
    for e in s.ptail_entries
        before[line_key(e.line)] = withdrawn(s, line_key(e.line))
    end
    for e in Iterators.flatten((new_entries, tail))
        e.kind === :line && !haskey(before, line_key(e)) && (before[line_key(e)] = withdrawn(s, line_key(e)))
    end
    for e in s.ptail_entries
        key = line_key(e.line)
        s.ptail[key] -= 1
        s.ptail[key] == 0 && delete!(s.ptail, key)
    end
    old = Dict(e.index => e for e in s.ptail_entries)
    wanted = StreamEntry[]
    for e in new_entries
        i = s.lengths[s.primary] += 1
        push!(wanted, StreamEntry(e, e.t_ns, PRIMARY, i))
        if e.kind === :line && !(line_key(e) in s.known)
            push!(s.known, line_key(e))
            mark!(dirty, line_key(e), 1:typemax(Int))
        end
    end
    n = s.lengths[s.primary]
    tail_entries = StreamEntry[StreamEntry(e, e.t_ns, PRIMARY, n + j) for (j, e) in enumerate(tail)]
    for e in tail
        s.ptail[line_key(e)] = get(s.ptail, line_key(e), 0) + 1
    end
    append!(wanted, tail_entries)
    for e in wanted
        o = pop!(old, e.index, nothing)
        o == e && continue
        if o !== nothing
            del_entry!(s, changes, o)
            remove_ptime!(s, dirty, o.t_ns)
        end
        put_entry!(s, changes, e)
        insert_ptime!(s, dirty, e.t_ns)
    end
    for o in values(old)
        del_entry!(s, changes, o)
        remove_ptime!(s, dirty, o.t_ns)
    end
    empty!(s.ptail_entries)
    append!(s.ptail_entries, tail_entries)
    s.tails[s.primary] = collect(LogEntry, tail)
    for (key, was) in before
        withdrawn(s, key) == was || mark!(dirty, key, 1:typemax(Int))
    end
    return nothing
end

function countmap_keys(lines)
    counts = Dict{String, Int}()
    for e in lines
        counts[line_key(e)] = get(counts, line_key(e), 0) + 1
    end
    return counts
end

function feed_other!(s::CombinedStream, changes::Changes, dirty, rank::Int, new_entries, tail)
    # The old tail leaves the groups of the keys it has lines of.
    old = s.tails[rank]
    for (j, e) in enumerate(old)
        unregister!(s, e.t_ns, rank, s.lengths[rank] + j)
    end
    for (key, n) in countmap_keys(old)
        ks = get(s.keys, key, nothing)
        ks === nothing && continue
        delete!(ks.tails, rank)
        mark!(dirty, key, (get(ks.counts, rank, 0) + 1):(get(ks.counts, rank, 0) + n))
    end
    for e in new_entries
        i = s.lengths[rank] += 1
        e.kind === :line || continue
        key = line_key(e)
        key in s.known && continue
        ks = get!(KeyState, s.keys, key)
        k = ks.counts[rank] = get(ks.counts, rank, 0) + 1
        k > length(ks.groups) && push!(ks.groups, Member[])
        push!(ks.groups[k], (rank, e, i))
        register!(s, e.t_ns, rank, i, key, k)
        mark!(dirty, key, k:k)
    end
    n = s.lengths[rank]
    for (j, e) in enumerate(tail)
        key = line_key(e)
        key in s.known && continue
        ks = get!(KeyState, s.keys, key)
        members = get!(Vector{Member}, ks.tails, rank)
        push!(members, (rank, e, n + j))
        k = get(ks.counts, rank, 0) + length(members)
        register!(s, e.t_ns, rank, n + j, key, k)
        mark!(dirty, key, k:k)
    end
    s.tails[rank] = collect(LogEntry, tail)
    return nothing
end

end # module CombinedStreams
