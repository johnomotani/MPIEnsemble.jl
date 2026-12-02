# The primary rank's output with the lines that differ from it merged in.
#
# The stream holds every entry of the primary rank's log, and one entry for each line that another
# rank printed and the primary did not (see `OutputCompare`). Entries are ordered by timestamp, then
# by rank, then by position in the rank's log. A differing line that several ranks printed is one
# entry carrying all of those ranks.
#
# `combined_stream` builds the stream from complete logs. `CombinedStream` builds the same stream
# from entries as they arrive.
#
# Grouping: ranks that print the same differing line (equal `line_key`) share an entry. The k-th
# occurrence of a key in each rank's differing lines belongs to the k-th entry for that key, so a
# rank that printed a line twice appears in the first two entries for it. An entry takes the line
# and the timestamp of the member with the earliest (timestamp, rank, position in log).
#
# Restart entries: a restart of the primary is an entry of the stream with source `PRIMARY`, marking
# the boundary in the primary's output. Restart entries of other ranks have no key, are not compared
# and do not appear in the stream.
module CombinedStreams

using ..LineLog: LogEntry
using ..OutputCompare: line_key

export Primary, PRIMARY, StreamEntry, rank_label, source_label, combined_stream, CombinedStream,
    feed!, entries, version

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
- `source`: `PRIMARY`, or the sorted `Vector{Int}` of ranks that printed the line.
- `index`: the position of `line` in the log of `line.rank`, counting from 1.
"""
struct StreamEntry
    line::LogEntry
    t_ns::UInt64
    source::Union{Primary, Vector{Int}}
    index::Int
end

Base.:(==)(a::StreamEntry, b::StreamEntry) =
    a.line === b.line && a.t_ns == b.t_ns && a.source == b.source && a.index == b.index
Base.hash(a::StreamEntry, h::UInt) = hash((a.t_ns, a.source, a.index, a.line.rank), h)

sortkey(e::StreamEntry) = (e.t_ns, e.line.rank, e.index)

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

# A group of ranks that printed the same differing line: the (rank, line, index) of each member.
function group_entry(members::Vector{Tuple{Int, LogEntry, Int}})
    best = members[1]
    for m in members
        (m[2].t_ns, m[1], m[3]) < (best[2].t_ns, best[1], best[3]) && (best = m)
    end
    return StreamEntry(best[2], best[2].t_ns, sort!([m[1] for m in members]), best[3])
end

"""
    combined_stream(logs, primary) -> Vector{StreamEntry}

The combined stream of `logs`, an `AbstractDict` from rank to an `AbstractVector` of
`LineLog.LogEntry` (each entry's `rank` must be its key), with `primary` the key of the primary
rank. Throws an `ArgumentError` if `primary` is not a key or an entry has the wrong rank.
"""
function combined_stream(logs::AbstractDict, primary)
    haskey(logs, primary) || throw(ArgumentError("the primary rank $(primary) is not one of the ranks $(sort!(collect(keys(logs))))"))
    out = StreamEntry[]
    known = Set{String}()
    for (i, e) in enumerate(logs[primary])
        check_entry(primary, e)
        push!(out, StreamEntry(e, e.t_ns, PRIMARY, i))
        e.kind === :line && push!(known, line_key(e))
    end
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
        push!(out, group_entry(members))
    end
    return sort!(out; by = sortkey)
end

mutable struct Group
    members::Vector{Tuple{Int, LogEntry, Int}}
    entry::StreamEntry
end

# Differing lines of one key: its groups by occurrence number and the occurrences seen per rank.
struct KeyState
    groups::Vector{Group}
    counts::Dict{Int, Int}
end

"""
    CombinedStream(ranks, primary)

Incremental form of `combined_stream` for the ranks `ranks` (distinct integers) with `primary` one
of them. Feed entries with `feed!`; `entries(stream)` is then equal to `combined_stream` of all
entries fed so far. A line of another rank is in the stream while the primary has not printed its
key; when the primary prints it, every entry for that key leaves the stream. A group gains ranks as
they print the line.

Each `feed!` costs time proportional to the number of entries fed, times the logarithm of the
stream length for each stream entry added or removed, plus the cost of moving the later entries of
the stream when an entry is inserted or removed anywhere but at the end.
"""
struct CombinedStream
    primary::Int
    ranks::Vector{Int}
    known::Set{String}
    lengths::Dict{Int, Int}
    keys::Dict{String, KeyState}
    merged::Vector{StreamEntry}
    version::Base.RefValue{Int}
end

function CombinedStream(ranks, primary)
    rs = collect(Int, ranks)
    allunique(rs) || throw(ArgumentError("ranks must be distinct: $(rs)"))
    primary in rs || throw(ArgumentError("the primary rank $(primary) is not one of the ranks $(rs)"))
    return CombinedStream(Int(primary), rs, Set{String}(), Dict(r => 0 for r in rs),
        Dict{String, KeyState}(), StreamEntry[], Ref(0))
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

function insert_entry!(s::CombinedStream, e::StreamEntry)
    pos = searchsortedfirst(s.merged, e; by = sortkey)
    insert!(s.merged, pos, e)
    return pos
end

function remove_entry!(s::CombinedStream, e::StreamEntry)
    pos = searchsortedfirst(s.merged, e; by = sortkey)
    (pos <= length(s.merged) && s.merged[pos] == e) || error("entry of rank $(e.line.rank) at index $(e.index) is missing from the stream")
    deleteat!(s.merged, pos)
    return pos
end

"""
    feed!(stream, rank, new_entries) -> (; first_changed)

Append `new_entries`, new `LineLog.LogEntry`s of `rank` in arrival order, and update the stream.
Throws an `ArgumentError` for a rank that is not in `stream` or an entry of another rank.
`first_changed` is the lowest position in `entries(stream)` where an entry was inserted, removed or
replaced; entries before it are as before the call. It is `length(entries(stream)) + 1` when
nothing changed.
"""
function feed!(s::CombinedStream, rank::Integer, new_entries::AbstractVector{LogEntry})
    haskey(s.lengths, rank) || throw(ArgumentError("rank $(rank) is not one of the ranks $(s.ranks)"))
    first_changed = typemax(Int)
    for e in new_entries
        check_entry(rank, e)
        i = s.lengths[rank] += 1
        if rank == s.primary
            first_changed = min(first_changed, insert_entry!(s, StreamEntry(e, e.t_ns, PRIMARY, i)))
            e.kind === :line || continue
            key = line_key(e)
            key in s.known && continue
            push!(s.known, key)
            ks = pop!(s.keys, key, nothing)
            ks === nothing && continue
            for g in ks.groups
                first_changed = min(first_changed, remove_entry!(s, g.entry))
            end
        else
            e.kind === :line || continue
            key = line_key(e)
            key in s.known && continue
            ks = get!(() -> KeyState(Group[], Dict{Int, Int}()), s.keys, key)
            k = ks.counts[rank] = get(ks.counts, rank, 0) + 1
            member = (Int(rank), e, i)
            if k > length(ks.groups)
                entry = group_entry([member])
                push!(ks.groups, Group([member], entry))
            else
                g = ks.groups[k]
                first_changed = min(first_changed, remove_entry!(s, g.entry))
                push!(g.members, member)
                entry = g.entry = group_entry(g.members)
            end
            first_changed = min(first_changed, insert_entry!(s, entry))
        end
    end
    first_changed == typemax(Int) || (s.version[] += 1)
    return (; first_changed = min(first_changed, length(s.merged) + 1))
end

end # module CombinedStreams
