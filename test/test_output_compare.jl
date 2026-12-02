using OffsetArrays

const OC = MPIEnsemble.OutputCompare
const VT = MPIEnsemble.VTParse

const NO_SPANS = Tuple{UnitRange{Int}, VT.Style}[]
ll(text, t = 0) = VT.LogLine(text, NO_SPANS, UInt64(t), 1)
lls(texts...) = [ll(t, i) for (i, t) in enumerate(texts)]
texts(lines) = [l.text for l in lines]

@testset "line_key ignores styling, timing, rows and trailing white space" begin
    styled = VT.LogLine("x  ", [(1:1, VT.Style(Int32(1), Int32(2), UInt8(1)))], UInt64(5), 3)
    @test OC.line_key(styled) == "x"
    @test OC.line_key(ll("x")) == "x"
    @test OC.line_key(ll("")) == ""
    @test OC.line_key(ll("  x")) == "  x"
    restart = MPIEnsemble.LineLog.LogEntry(2, 2, UInt64(1), :restart, "", NO_SPANS, 0)
    @test_throws "is not a line and has no comparison key" OC.line_key(restart)
    entry = MPIEnsemble.LineLog.LogEntry(2, 1, UInt64(1), :line, "a ", NO_SPANS, 1)
    @test OC.line_key(entry) == "a"
end

@testset "differing_lines" begin
    p = lls("a", "b", "c")
    @test OC.differing_lines(p, p) == []
    @test OC.differing_lines(p, lls("c", "a")) == []          # subset, any order
    @test OC.differing_lines(p, lls("a", "a", "a")) == []     # duplicates of a primary line
    @test OC.differing_lines(p, VT.LogLine[]) == []
    @test OC.differing_lines(VT.LogLine[], VT.LogLine[]) == []
    @test OC.differing_lines(VT.LogLine[], lls("a")) == lls("a")
    d = OC.differing_lines(p, [ll("a", 1), ll("x", 7), ll("b", 8), ll("x", 9), ll("y", 10)])
    @test texts(d) == ["x", "x", "y"]
    @test [l.t_ns for l in d] == [7, 9, 10]
    # trailing blanks and blank lines
    @test OC.differing_lines(lls("a "), lls("a")) == []
    @test texts(OC.differing_lines(lls("a"), lls("", "a", ""))) == ["", ""]
    @test OC.differing_lines(lls("a", ""), lls("", "a", "")) == []
end

@testset "differing_lines on offset and view inputs" begin
    p = lls("a", "b", "c")
    o = lls("a", "x", "b", "y")
    expected = OC.differing_lines(p, o)
    @test texts(expected) == ["x", "y"]
    for (pp, oo) in (
            (OffsetArray(p, -3), OffsetArray(o, 5)),
            (view(p, 1:3), view(o, 1:4)),
            (view(OffsetArray(vcat(ll("z"), p), 0:3), 1:3), o),
            (p, view(o, [4, 2, 1])),
        )
        @test OC.differing_lines(pp, oo) == [l for l in oo if l.text in ("x", "y")]
    end
    @test OC.differing_lines(OffsetArray(p, 10), OffsetArray(lls("c", "b"), -2)) == []
    @test texts(OC.differing_lines(view(p, 2:3), view(o, 1:2))) == ["a", "x"]
end

@testset "OutputComparison basics" begin
    c = OC.OutputComparison{VT.LogLine}(0:2, 0)
    @test OC.differing(c, 0) == []
    @test OC.differing(c, 1) == []
    r = OC.update!(c, 1, lls("a", "b"))
    @test [(rk, l.text) for (rk, l) in r.added] == [(1, "a"), (1, "b")]
    @test isempty(r.withdrawn)
    # the primary has not printed "a" yet: it is differing now and withdrawn when the primary prints it
    r = OC.update!(c, 0, lls("a", "q"))
    @test isempty(r.added)
    @test [(rk, l.text) for (rk, l) in r.withdrawn] == [(1, "a")]
    @test texts(OC.differing(c, 1)) == ["b"]
    # a line the primary already printed never differs
    r = OC.update!(c, 2, lls("q", "a"))
    @test isempty(r.added) && isempty(r.withdrawn)
    @test OC.differing(c, 2) == []
    # duplicates of a pending line are withdrawn together
    OC.update!(c, 1, lls("b", "b"))
    r = OC.update!(c, 0, lls("b"))
    @test length(r.withdrawn) == 3
    @test OC.differing(c, 1) == []
    @test OC.differing(c, 0) == []
    # appending nothing changes nothing
    r = OC.update!(c, 1, VT.LogLine[])
    @test isempty(r.added) && isempty(r.withdrawn)
    # arrival order is kept across keys
    OC.update!(c, 1, lls("z1", "z2", "z1"))
    @test texts(OC.differing(c, 1)) == ["z1", "z2", "z1"]
    @test_throws "rank 7 is not one of the compared ranks" OC.update!(c, 7, lls("a"))
    @test_throws "rank 7 is not one of the compared ranks" OC.differing(c, 7)
    @test_throws "is not one of the ranks" OC.OutputComparison{VT.LogLine}(0:2, 5)
    @test_throws "must be distinct" OC.OutputComparison{VT.LogLine}([0, 1, 1], 0)
    # offset and view chunks
    c = OC.OutputComparison{VT.LogLine}([0, 1], 0)
    OC.update!(c, 0, OffsetArray(lls("a"), 4))
    OC.update!(c, 1, view(lls("a", "x", "y"), 1:2))
    @test texts(OC.differing(c, 1)) == ["x"]
end

@testset "incremental result equals the batch result" begin
    seed = Ref(UInt32(12345))
    next(n) = (seed[] = seed[] * UInt32(1664525) + UInt32(1013904223); Int(seed[] >> 16) % n + 1)
    alphabet = ["", "a", "b", "c", "d", "e", "f", "g"]
    for trial in 1:200
        ranks = 0:3
        primary = next(4) - 1
        logs = Dict(r => [ll(alphabet[next(length(alphabet))] * (next(3) == 1 ? " " : ""), i) for i in 1:next(12) - 1] for r in ranks)
        cursor = Dict(r => 0 for r in ranks)
        c = OC.OutputComparison{VT.LogLine}(ranks, primary)
        # reported[r]: lines reported added and not yet withdrawn
        reported = Dict(r => VT.LogLine[] for r in ranks)
        while any(cursor[r] < length(logs[r]) for r in ranks)
            r = next(4) - 1
            cursor[r] < length(logs[r]) || continue
            n = min(next(3), length(logs[r]) - cursor[r])
            chunk = logs[r][cursor[r] + 1:cursor[r] + n]
            cursor[r] += n
            res = OC.update!(c, r, chunk)
            for (rk, l) in res.added
                push!(reported[rk], l)
            end
            for (rk, l) in res.withdrawn
                i = findfirst(==(l), reported[rk])
                @test i !== nothing
                deleteat!(reported[rk], i)
            end
            for q in ranks
                batch = q == primary ? VT.LogLine[] :
                    OC.differing_lines(logs[primary][1:cursor[primary]], logs[q][1:cursor[q]])
                @test OC.differing(c, q) == batch
                @test sort(texts(reported[q])) == sort(texts(batch))
            end
        end
    end
end
