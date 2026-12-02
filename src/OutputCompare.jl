# Comparison of a rank's output lines with the primary rank's.
#
# Lines are compared by `line_key`, their text without trailing white space. A rank's output counts as
# the same as the primary's when every one of its lines also occurs in the primary's output, in any
# order and any number of times. Otherwise the lines that do not occur there are the differing lines.
# Ranks of one run interleave their output differently from one another, so order is not compared.
#
# `differing_lines` works on complete logs. `OutputComparison` gives the same result for logs that
# grow, without comparing again what it has already compared.
module OutputCompare

using ..LineLog: LogEntry

export line_key, differing_lines, OutputComparison, update!, differing

"""
    line_key(line) -> String

The comparison key of a log line: its `text` without trailing white space, so styling, timing and
row count do not matter. A blank line has the key `""` and is compared like any other line.

`line` is anything with a `text` field, such as a `VTParse.LogLine` or a `LineLog.LogEntry`. A
`LogEntry` that is not a line (the `:restart` entry between two sessions) has no key and throws an
`ArgumentError`; remove such entries before comparing.
"""
line_key(line) = String(rstrip(line.text))

function line_key(entry::LogEntry)
    entry.kind === :line || throw(ArgumentError("a $(repr(entry.kind)) entry of rank $(entry.rank) is not a line and has no comparison key"))
    return String(rstrip(entry.text))
end

"""
    differing_lines(primary, other) -> Vector

The elements of `other` whose `line_key` does not occur among the keys of `primary`, in the order
of `other`; an element that occurs several times is returned each time, with its own timestamp. The
result is empty when `other` is identical to `primary` or a subset of it, which includes the case
that `other` is empty. `primary` and `other` are any `AbstractVector`s of lines (see `line_key`).
"""
function differing_lines(primary::AbstractVector, other::AbstractVector)
    known = Set{String}()
    for line in primary
        push!(known, line_key(line))
    end
    return [line for line in other if line_key(line) ∉ known]
end

"""
    OutputComparison{L}(ranks, primary)

Incremental form of `differing_lines` for the ranks `ranks` (any collection of distinct, hashable
rank identifiers) with the lines of type `L`. `primary` is the rank the others are compared with and
must be one of `ranks`.

Feed lines with `update!` as they arrive. A line of another rank is differing while the primary has
not printed a line with the same key. The primary may print a line after another rank has, so a
line that was differing is withdrawn when the primary prints its key; the lines of a rank are
therefore judged against all the primary's lines received so far. After any sequence of `update!`
calls, `differing(comparison, rank)` equals `differing_lines` of the lines of `primary` and of
`rank` received so far.
"""
struct OutputComparison{L, R}
    primary::R
    known::Set{String}                                       # keys of the primary's lines
    pending::Dict{R, Dict{String, Vector{Tuple{Int, L}}}}    # per other rank: key => (sequence, line)
    counts::Dict{R, Int}                                     # per other rank: lines received so far

    function OutputComparison{L, R}(ranks, primary) where {L, R}
        rs = collect(R, ranks)
        allunique(rs) || throw(ArgumentError("ranks must be distinct: $(rs)"))
        primary in rs || throw(ArgumentError("the primary rank $(primary) is not one of the ranks $(rs)"))
        others = filter(!=(primary), rs)
        return new{L, R}(primary, Set{String}(),
            Dict(r => Dict{String, Vector{Tuple{Int, L}}}() for r in others),
            Dict(r => 0 for r in others))
    end
end

OutputComparison{L}(ranks, primary) where {L} = OutputComparison{L, promote_type(eltype(ranks), typeof(primary))}(ranks, primary)

"""
    update!(comparison, rank, lines) -> (; added, withdrawn)

Record `lines`, new lines of `rank` in arrival order. Throws an `ArgumentError` for a rank that is
not in `comparison`. Returns two vectors of `(rank, line)` pairs:

- `added`: lines of `rank` that differ from the primary's lines received so far. Always empty for
  the primary.
- `withdrawn`: earlier differing lines of other ranks that the primary's new `lines` now match.
  Always empty for a rank other than the primary.

Each differing line is returned in `added` once, and in `withdrawn` at most once afterwards.
"""
function update!(c::OutputComparison{L, R}, rank, lines::AbstractVector) where {L, R}
    added = Tuple{R, L}[]
    withdrawn = Tuple{R, L}[]
    if rank == c.primary
        for line in lines
            key = line_key(line)
            key in c.known && continue
            push!(c.known, key)
            for (r, pending) in c.pending
                for (_, l) in pop!(pending, key, Tuple{Int, L}[])
                    push!(withdrawn, (r, l))
                end
            end
        end
    else
        haskey(c.pending, rank) || throw(ArgumentError("rank $(rank) is not one of the compared ranks"))
        pending = c.pending[rank]
        for line in lines
            key = line_key(line)
            c.counts[rank] += 1
            key in c.known && continue
            push!(get!(Vector{Tuple{Int, L}}, pending, key), (c.counts[rank], line))
            push!(added, (rank, line))
        end
    end
    return (; added, withdrawn)
end

"""
    differing(comparison, rank) -> Vector

The lines of `rank` that currently differ from the primary's, in arrival order. Empty for the
primary. Throws an `ArgumentError` for a rank that is not in `comparison`.
"""
function differing(c::OutputComparison{L}, rank) where {L}
    rank == c.primary && return L[]
    haskey(c.pending, rank) || throw(ArgumentError("rank $(rank) is not one of the compared ranks"))
    found = Tuple{Int, L}[]
    for entries in values(c.pending[rank])
        append!(found, entries)
    end
    sort!(found; by = first)
    return L[l for (_, l) in found]
end

end # module OutputCompare
