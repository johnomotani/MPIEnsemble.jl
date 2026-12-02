using OffsetArrays

const CS = MPIEnsemble.CombinedStreams
const LL = MPIEnsemble.LineLog
const VTS = MPIEnsemble.VTParse

const NOSPANS = Tuple{UnitRange{Int}, VTS.Style}[]
le(rank, text, t; session = 1) = LL.LogEntry(rank, session, UInt64(t), :line, text, NOSPANS, 1)
restart(rank, t) = LL.LogEntry(rank, 2, UInt64(t), :restart, "", NOSPANS, 0)
# (text, ranks) of each stream entry; ranks is :primary or a vector
shape(stream) = [(e.line.text, e.source isa CS.Primary ? :primary : e.source) for e in stream]

@testset "rank_label" begin
    @test CS.rank_label([3]) == "3"
    @test CS.rank_label([0]) == "0"
    @test CS.rank_label([1, 2]) == "1,2"
    @test CS.rank_label([1, 2, 3]) == "1-3"
    @test CS.rank_label([5, 1, 3, 2]) == "1-3,5"
    @test CS.rank_label([4, 3, 2, 0]) == "0,2-4"
    @test CS.rank_label([0, 2, 4]) == "0,2,4"
    @test CS.rank_label([0, 1, 3, 4, 5, 7, 8]) == "0,1,3-5,7,8"
    @test CS.rank_label(0:9) == "0-9"
    @test CS.rank_label(Set([9, 7, 8, 1])) == "1,7-9"
    @test CS.rank_label(OffsetArray([1, 2, 3, 9], -2)) == "1-3,9"
    @test CS.rank_label(view([7, 0, 1, 2, 7], 2:4)) == "0-2"
    @test CS.rank_label(UInt8[2, 3, 4]) == "2-4"
    @test_throws "occurs more than once" CS.rank_label([1, 2, 2])
    @test_throws "must not be negative" CS.rank_label([-1, 0])
    @test_throws "at least one rank" CS.rank_label(Int[])
end

@testset "combined_stream batch cases" begin
    # primary only, and empty logs
    logs = Dict(0 => [le(0, "a", 1), le(0, "b", 2)], 1 => LL.LogEntry[])
    @test shape(CS.combined_stream(logs, 0)) == [("a", :primary), ("b", :primary)]
    @test CS.combined_stream(Dict(0 => LL.LogEntry[], 1 => LL.LogEntry[]), 0) == []
    @test CS.combined_stream(Dict(0 => LL.LogEntry[]), 0) == []
    @test_throws "primary rank 5" CS.combined_stream(logs, 5)
    @test_throws "of rank 1 was supplied for rank 0" CS.combined_stream(Dict(0 => [le(1, "a", 1)]), 0)

    # one differing rank; lines the primary printed are not shown; trailing blanks do not differ
    logs = Dict(0 => [le(0, "a", 1), le(0, "c", 5)], 2 => [le(2, "a ", 2), le(2, "x", 3), le(2, "c", 4)])
    s = CS.combined_stream(logs, 0)
    @test shape(s) == [("a", :primary), ("x", [2]), ("c", :primary)]
    @test s[2].t_ns == 3 && s[2].index == 2 && s[2].line === logs[2][2]
    @test CS.source_label(s[1]) === nothing
    @test CS.source_label(s[2]) == "2"

    # identical differing lines form one entry at the earliest timestamp
    logs = Dict(0 => [le(0, "p", 10)],
        1 => [le(1, "x", 12)], 2 => [le(2, "x", 5)], 3 => [le(3, "x", 20)], 4 => [le(4, "y", 11)])
    s = CS.combined_stream(logs, 0)
    @test shape(s) == [("x", [1, 2, 3]), ("p", :primary), ("y", [4])]
    @test s[1].t_ns == 5 && s[1].line.rank == 2
    @test CS.source_label(s[1]) == "1-3"

    # occurrences: the k-th occurrence in each rank joins the k-th entry
    logs = Dict(0 => [le(0, "p", 100)],
        1 => [le(1, "x", 1), le(1, "x", 4), le(1, "x", 6)],
        2 => [le(2, "x", 2), le(2, "x", 3)],
        3 => [le(3, "x", 9)])
    s = CS.combined_stream(logs, 0)
    @test shape(s) == [("x", [1, 2, 3]), ("x", [1, 2]), ("x", [1]), ("p", :primary)]
    @test [e.t_ns for e in s] == [1, 3, 6, 100]

    # ordering by timestamp, and ties: the primary first, then by rank
    logs = Dict(1 => [le(1, "p", 5)],
        0 => [le(0, "d0", 5), le(0, "e0", 5)], 2 => [le(2, "d2", 5)], 3 => [le(3, "d3", 4)])
    s = CS.combined_stream(logs, 1)
    @test [e.line.text for e in s] == ["d3", "p", "d0", "e0", "d2"]
    # a rank's lines with equal timestamps keep their order; a group tie goes to the lower rank
    logs = Dict(0 => LL.LogEntry[], 1 => [le(1, "x", 5)], 2 => [le(2, "x", 5)])
    s = CS.combined_stream(logs, 0)
    @test length(s) == 1 && s[1].line.rank == 1 && s[1].source == [1, 2]

    # restart entries: the primary's is kept as a marker, other ranks' are dropped
    logs = Dict(0 => [le(0, "a", 1), restart(0, 5), le(0, "b", 6)],
        1 => [le(1, "z", 2), restart(1, 3), le(1, "z", 4), le(1, "b", 7)])
    s = CS.combined_stream(logs, 0)
    @test [(e.line.kind, e.line.text, e.source isa CS.Primary ? :p : e.source) for e in s] ==
        [(:line, "a", :p), (:line, "z", [1]), (:line, "z", [1]), (:restart, "", :p), (:line, "b", :p)]
    @test [e.index for e in s] == [1, 1, 3, 2, 3]
end

@testset "combined_stream on offset and view inputs" begin
    p = [le(0, "a", 1), le(0, "b", 4)]
    o = [le(1, "x", 2), le(1, "a", 3), le(1, "y", 5)]
    expected = CS.combined_stream(Dict(0 => p, 1 => o), 0)
    @test shape(expected) == [("a", :primary), ("x", [1]), ("b", :primary), ("y", [1])]
    @test CS.combined_stream(Dict(0 => OffsetArray(p, 7), 1 => OffsetArray(o, -3)), 0) == expected
    @test CS.combined_stream(Dict(0 => view(p, 1:2), 1 => view(o, 1:3)), 0) == expected
    @test CS.combined_stream(Dict(0 => p, 1 => view(vcat(o, o[1]), 1:3)), 0) == expected
    s = CS.CombinedStream(0:1, 0)
    CS.feed!(s, 0, OffsetArray(p, 4))
    CS.feed!(s, 1, view(o, 1:3))
    @test CS.entries(s) == expected
end

@testset "CombinedStream incremental behaviour" begin
    s = CS.CombinedStream(0:2, 0)
    @test CS.entries(s) == [] && CS.version(s) == 0
    r = CS.feed!(s, 1, [le(1, "x", 10)])
    @test r.first_changed == 1 && CS.version(s) == 1
    # a second rank joins the group; the group moves to the earlier timestamp
    r = CS.feed!(s, 0, [le(0, "p", 8), le(0, "q", 12)])
    @test shape(CS.entries(s)) == [("p", :primary), ("x", [1]), ("q", :primary)]
    @test r.first_changed == 1
    r = CS.feed!(s, 2, [le(2, "x", 9)])
    @test shape(CS.entries(s)) == [("p", :primary), ("x", [1, 2]), ("q", :primary)]
    @test CS.entries(s)[2].t_ns == 9 && r.first_changed == 2
    # the primary prints the line: the group leaves
    r = CS.feed!(s, 0, [le(0, "x ", 13)])
    @test shape(CS.entries(s)) == [("p", :primary), ("q", :primary), ("x ", :primary)]
    @test r.first_changed == 2
    # a line the primary already printed never enters; appending at the end changes only the end
    r = CS.feed!(s, 1, [le(1, "x", 14)])
    v = CS.version(s)
    r = CS.feed!(s, 1, LL.LogEntry[])
    @test r.first_changed == 4 && CS.version(s) == v
    r = CS.feed!(s, 1, [le(1, "n", 20)])
    @test r.first_changed == 4 && CS.version(s) == v + 1
    # input checks
    @test_throws "rank 9 is not one of the ranks" CS.feed!(s, 9, [le(9, "a", 1)])
    @test_throws "of rank 2 was supplied for rank 1" CS.feed!(s, 1, [le(2, "a", 1)])
    @test_throws "is not one of the ranks" CS.CombinedStream(0:2, 5)
    @test_throws "must be distinct" CS.CombinedStream([0, 1, 1], 0)
end

@testset "incremental result equals the batch result" begin
    seed = Ref(UInt32(2024))
    next(n) = (seed[] = seed[] * UInt32(1664525) + UInt32(1013904223); Int(seed[] >> 16) % n + 1)
    alphabet = ["", "a", "b", "c", "d", "e"]
    for trial in 1:150
        ranks = 0:3
        primary = next(4) - 1
        logs = Dict{Int, Vector{LL.LogEntry}}()
        for r in ranks
            t = 0
            log = LL.LogEntry[]
            for i in 1:next(10) - 1
                t += next(3) - 1                  # non-decreasing, with ties
                if next(8) == 1
                    push!(log, restart(r, t))
                else
                    push!(log, le(r, alphabet[next(length(alphabet))] * (next(3) == 1 ? " " : ""), t))
                end
            end
            logs[r] = log
        end
        cursor = Dict(r => 0 for r in ranks)
        s = CS.CombinedStream(ranks, primary)
        ok = true
        while any(cursor[r] < length(logs[r]) for r in ranks)
            r = next(4) - 1
            cursor[r] < length(logs[r]) || continue
            n = min(next(3), length(logs[r]) - cursor[r])
            before = copy(CS.entries(s))
            res = CS.feed!(s, r, logs[r][cursor[r] + 1:cursor[r] + n])
            cursor[r] += n
            batch = CS.combined_stream(Dict(q => logs[q][1:cursor[q]] for q in ranks), primary)
            ok &= CS.entries(s) == batch
            # entries before first_changed are untouched
            k = res.first_changed - 1
            ok &= k <= length(before) && k <= length(batch) && before[1:k] == batch[1:k]
        end
        @test ok
    end
end

@testset "tails: the stream is that of the logs followed by their tails" begin
    # The stream with tails is `combined_stream` of each log with its tail appended, and the entries
    # before `first_changed` are those of the stream before the call, which has the first entry that differs there.
    seed = Ref(UInt32(77))
    next(n) = (seed[] = seed[] * UInt32(1664525) + UInt32(1013904223); Int(seed[] >> 16) % n + 1)
    alphabet = ["", "a", "b", "c", "d", "e", "f"]
    for trial in 1:200
        ranks = 0:3
        primary = next(4) - 1
        seqs = Dict(r => [le(r, alphabet[next(length(alphabet))] * (next(4) == 1 ? " " : ""), 3i + next(3)) for i in 1:(next(9) + 2)] for r in ranks)
        cursor = Dict(r => 0 for r in ranks)
        s = CS.CombinedStream(ranks, primary)
        tails = Dict(r => LL.LogEntry[] for r in ranks)
        ok = true
        for step in 1:30
            r = next(4) - 1
            n = min(next(3) - 1, length(seqs[r]) - cursor[r])
            new = seqs[r][cursor[r] + 1:cursor[r] + n]
            before = copy(CS.entries(s))
            cursor[r] += n
            # The tail: the next lines of the sequence, some of them changed, or none.
            m = min(next(4) - 1, length(seqs[r]) - cursor[r])
            tails[r] = LL.LogEntry[next(4) == 1 ? le(r, alphabet[next(length(alphabet))], seqs[r][cursor[r] + j].t_ns) : seqs[r][cursor[r] + j] for j in 1:m]
            res = CS.feed!(s, r, new; tail = tails[r])
            batch = CS.combined_stream(Dict(q => vcat(seqs[q][1:cursor[q]], tails[q]) for q in ranks), primary)
            ok &= CS.entries(s) == batch
            k = res.first_changed - 1
            ok &= k <= min(length(before), length(batch)) && before[1:k] == batch[1:k]
            # the first position is the first one that differs
            ok &= (k == length(before) && k == length(batch)) || (k < min(length(before), length(batch)) ? before[k + 1] != batch[k + 1] : true)
        end
        @test ok
    end
end

@testset "tails: a line that scrolls into the log does not change the stream" begin
    s = CS.CombinedStream(0:2, 0)
    CS.feed!(s, 0, LL.LogEntry[]; tail = [le(0, "0", 5)])
    CS.feed!(s, 1, LL.LogEntry[]; tail = [le(1, "1", 6)])
    CS.feed!(s, 2, LL.LogEntry[]; tail = [le(2, "2", 7)])
    @test shape(CS.entries(s)) == [("0", :primary), ("1", [1]), ("2", [2])]
    v = CS.version(s)
    # Rank 1 prints more, and its first line becomes an entry of the log with the same time.
    r = CS.feed!(s, 1, [le(1, "1", 6)]; tail = [le(1, "more", 9)])
    @test shape(CS.entries(s)) == [("0", :primary), ("1", [1]), ("2", [2]), ("more", [1])]
    @test r.first_changed == 4
    # An unchanged tail does not change the stream, wherever its lines are.
    v = CS.version(s)
    r = CS.feed!(s, 2, LL.LogEntry[]; tail = [le(2, "2", 7)])
    @test r.first_changed == 5 && CS.version(s) == v
    # The primary's tail line withdraws another rank's line, and gives it back when the tail changes.
    r = CS.feed!(s, 0, LL.LogEntry[]; tail = [le(0, "0", 5), le(0, "2", 10)])
    @test shape(CS.entries(s)) == [("0", :primary), ("1", [1]), ("more", [1]), ("2", :primary)]
    r = CS.feed!(s, 0, LL.LogEntry[]; tail = [le(0, "0", 5)])
    @test shape(CS.entries(s)) == [("0", :primary), ("1", [1]), ("2", [2]), ("more", [1])]
    # A line of a tail moves into a group of the other ranks, and out of it.
    CS.feed!(s, 2, LL.LogEntry[]; tail = [le(2, "more", 11)])
    @test shape(CS.entries(s)) == [("0", :primary), ("1", [1]), ("more", [1, 2])]
    CS.feed!(s, 2, LL.LogEntry[]; tail = LL.LogEntry[])
    @test shape(CS.entries(s)) == [("0", :primary), ("1", [1]), ("more", [1])]
    @test_throws "cannot be in a tail" CS.feed!(s, 1, LL.LogEntry[]; tail = [restart(1, 3)])
end

@testset "barriers: the output of a command follows the primary's line of the command" begin
    # The primary's echo of the command is read after rank 1's answer: the answer has the earlier time.
    logs = Dict(0 => [le(0, "cmd", 12)], 1 => [le(1, "1", 9)], 2 => [le(2, "2", 11)], 3 => [le(3, "3", 14)])
    @test [e.line.text for e in CS.combined_stream(logs, 0)] == ["1", "2", "cmd", "3"]
    s = CS.combined_stream(logs, 0; barriers = [5])
    @test [e.line.text for e in s] == ["cmd", "1", "2", "3"]
    @test [e.t_ns for e in s] == [12, 9, 11, 14] && [e.key_ns for e in s] == [12, 12, 12, 14]
    # Input before the output of an earlier command does not move the lines before the barrier.
    s = CS.combined_stream(logs, 0; barriers = [10])
    @test [e.line.text for e in s] == ["1", "cmd", "2", "3"]
    # A tie with the primary goes to the primary, whatever its rank.
    for primary in (0, 2, 3)
        logs = Dict(r => [le(r, r == primary ? "p" : "o$r", 20)] for r in 0:3)
        s = CS.combined_stream(logs, primary; barriers = [10])
        @test first(s).source isa CS.Primary
    end

    # The same as the stream grows. Rank 1's answer comes first, with no anchor, so it is after everything.
    s = CS.CombinedStream(0:2, 0)
    CS.feed!(s, 0, [le(0, "old", 1)])
    CS.add_barrier!(s, 5)
    @test_throws "not later than the entry" CS.add_barrier!(s, 1)
    CS.feed!(s, 1, [le(1, "1", 9)])
    @test shape(CS.entries(s)) == [("old", :primary), ("1", [1])]
    CS.feed!(s, 2, LL.LogEntry[]; tail = [le(2, "2", 11)])
    @test [e.key_ns for e in CS.entries(s)] == [1, typemax(UInt64), typemax(UInt64)]
    r = CS.feed!(s, 0, LL.LogEntry[]; tail = [le(0, "cmd", 12)])
    @test shape(CS.entries(s)) == [("old", :primary), ("cmd", :primary), ("1", [1]), ("2", [2])]
    @test [e.key_ns for e in CS.entries(s)] == [1, 12, 12, 12]
    @test r.first_changed == 2
    # A later barrier does not change the lines before it, and the next command is ordered the same way.
    CS.add_barrier!(s, 20)
    CS.feed!(s, 2, LL.LogEntry[]; tail = [le(2, "2", 11), le(2, "b2", 22)])
    CS.feed!(s, 0, LL.LogEntry[]; tail = [le(0, "cmd", 12), le(0, "cmd2", 25)])
    @test [e.line.text for e in CS.entries(s)] == ["old", "cmd", "1", "2", "cmd2", "b2"]
    @test_throws "not later than" CS.add_barrier!(s, 20)
end

@testset "barriers: the incremental stream equals the batch stream" begin
    seed = Ref(UInt32(31337))
    next(n) = (seed[] = seed[] * UInt32(1664525) + UInt32(1013904223); Int(seed[] >> 16) % n + 1)
    alphabet = ["", "a", "b", "c", "d", "e", "f"]
    for trial in 1:300
        ranks = 0:3
        primary = next(4) - 1
        # Each rank's lines, with times that do not decrease along the rank's sequence, and restarts.
        seqs = Dict(r => LL.LogEntry[] for r in ranks)
        for r in ranks
            t = 0
            for i in 1:(next(9) + 1)
                t += next(3) - 1
                push!(seqs[r], next(9) == 1 ? restart(r, t) : le(r, alphabet[next(length(alphabet))] * (next(4) == 1 ? " " : ""), t))
            end
        end
        cursor = Dict(r => 0 for r in ranks)
        tails = Dict(r => LL.LogEntry[] for r in ranks)
        barriers = UInt64[]
        s = CS.CombinedStream(ranks, primary)
        ok = true
        for step in 1:40
            if next(5) == 1
                # Input is sent: the barrier is later than every entry fed so far, and earlier barriers.
                b = max(CS.latest(s), isempty(barriers) ? UInt64(0) : last(barriers)) + next(3)
                CS.add_barrier!(s, b)
                push!(barriers, b)
                continue
            end
            r = next(4) - 1
            n = min(next(3) - 1, length(seqs[r]) - cursor[r])
            new = seqs[r][cursor[r] + 1:cursor[r] + n]
            before = copy(CS.entries(s))
            cursor[r] += n
            m = min(next(4) - 1, length(seqs[r]) - cursor[r])
            tails[r] = LL.LogEntry[seqs[r][cursor[r] + j].kind === :restart ? le(r, "x", seqs[r][cursor[r] + j].t_ns) :
                (next(4) == 1 ? le(r, alphabet[next(length(alphabet))], seqs[r][cursor[r] + j].t_ns) : seqs[r][cursor[r] + j]) for j in 1:m]
            res = CS.feed!(s, r, new; tail = tails[r])
            batch = CS.combined_stream(Dict(q => vcat(seqs[q][1:cursor[q]], tails[q]) for q in ranks), primary; barriers)
            ok &= CS.entries(s) == batch
            k = res.first_changed - 1
            ok &= k <= min(length(before), length(batch)) && before[1:k] == batch[1:k]
            ok &= (k == length(before) && k == length(batch)) || (k < min(length(before), length(batch)) ? before[k + 1] != batch[k + 1] : true)
        end
        @test ok
    end
end

@testset "CombinedStream with 10^5 lines" begin
    n = 100_000
    s = CS.CombinedStream(0:3, 0)
    t0 = time()
    for chunk in 1:1000
        base = (chunk - 1) * 100
        for r in 0:3
            CS.feed!(s, r, [le(r, r == 0 || i % 7 != 0 ? "line $(base + i)" : "odd $r $(base + i)", base + i) for i in 1:100])
        end
    end
    elapsed = time() - t0
    @test length(CS.entries(s)) >= n
    @test elapsed < 60
end
