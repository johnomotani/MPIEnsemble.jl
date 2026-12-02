"""
    RankSpec

Parsing of the MPI launch specification: the number of ranks and the command that each rank runs. This module
has no GUI dependency so that it can be tested headless.
"""
module RankSpec

export parse_launch_arguments, split_command, shell_join, parse_rank_spec

"""
    parse_launch_arguments(args) -> (count, command)

Parse the command-line arguments of MPIEnsemble. The first argument, if any, is the rank count: a non-negative
integer, where `0` means a serial Julia REPL and a positive integer is the number of MPI ranks. Every argument
after it is the command that each rank runs, with the executable first. Without arguments, `count` is `nothing`.
Without a command, `command` is an empty vector, which means the default command.

The command is taken as it is given: its arguments are not split, so an argument containing spaces stays one
argument. Throws `ArgumentError` if the first argument is not a non-negative integer, or if a command is given
with a count of `0` (a serial Julia REPL takes no command) or without a count.
"""
function parse_launch_arguments(args)
    isempty(args) && return (nothing, String[])
    arg = String(first(args))
    n = tryparse(Int, arg)
    (n !== nothing && n >= 0) ||
        throw(ArgumentError("rank count must be a non-negative integer (0 for a serial Julia REPL), got \"$arg\""))
    command = String[String(a) for a in args[2:end]]
    n == 0 && !isempty(command) &&
        throw(ArgumentError("a serial Julia REPL (rank count 0) takes no command, but got the command " *
            "\"$(shell_join(command))\"; give a rank count of 1 or more to run a command under MPI"))
    return (n, command)
end

"""
    split_command(text) -> Vector{String}

Split the text of the command field of the launch dialog into arguments, with `Base.shell_split`: arguments are
separated by whitespace, and an argument that contains whitespace is enclosed in single or double quotes. Blank
text gives an empty vector, which means the default command. Throws `ArgumentError` if a quote is not closed or
the text ends with a backslash.
"""
function split_command(text::AbstractString)
    try
        return String.(Base.shell_split(text))
    catch e
        e isa ErrorException || rethrow()
        throw(ArgumentError("cannot split the command \"$text\": $(e.msg)"))
    end
end

"""
    shell_join(command) -> String

The command as text that `split_command` reads back as the same arguments. Arguments that need quoting are quoted.
An empty `command` gives an empty string.
"""
shell_join(command::AbstractVector{<:AbstractString}) = join(Base.shell_escape.(command), " ")

"""
    parse_rank_spec(text, nranks) -> Vector{Int}

Parse a rank group specification for an MPI tab with `nranks` ranks, and return its ranks in increasing order. The
specification is a comma-separated list of items, and spaces around the items are ignored. An item is a rank, such
as `2`; a range `a-b`, which includes both ends, such as `3-7`; or `>k`, which is every rank above `k`, such as `>0`.
A rank may be given more than once. Throws `ArgumentError`, with a message for the user, if an item is not one of
these forms, a rank is not one of the tab's ranks `0` to `nranks - 1`, a range runs backwards, or no rank is matched.
"""
function parse_rank_spec(text::AbstractString, nranks::Integer)
    s = strip(text)
    isempty(s) && throw(ArgumentError("enter ranks, for example 0,2, 3-5 or >0"))
    ranks = Set{Int}()
    for token in split(s, ',')
        item = strip(token)
        isempty(item) && throw(ArgumentError("\"$s\" has an empty item; separate the items with commas"))
        if startswith(item, '>')
            above = rank_spec_number(item[2:end], s, nranks)
            union!(ranks, (above + 1):(nranks - 1))
        elseif (m = match(r"^(\S+?)\s*-\s*(\S+)$", item)) !== nothing
            first_rank = rank_spec_number(m[1], s, nranks)
            last_rank = rank_spec_number(m[2], s, nranks)
            first_rank <= last_rank || throw(ArgumentError("the range $item in \"$s\" runs backwards"))
            union!(ranks, first_rank:last_rank)
        else
            push!(ranks, rank_spec_number(item, s, nranks))
        end
    end
    isempty(ranks) && throw(ArgumentError("no rank matches \"$s\""))
    return sort!(collect(ranks))
end

# A rank number of the specification `spec`: a whole number that is one of the ranks `0` to `nranks - 1`.
function rank_spec_number(text::AbstractString, spec::AbstractString, nranks::Integer)
    rank = tryparse(Int, strip(text))
    rank === nothing && throw(ArgumentError("\"$(strip(text))\" in \"$spec\" is not a whole number"))
    0 <= rank < nranks || throw(ArgumentError("$rank in \"$spec\" is not a rank of this MPI tab: ranks are 0 to " *
        "$(nranks - 1)"))
    return rank
end

end # module RankSpec
