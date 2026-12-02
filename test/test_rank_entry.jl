# The pane-number entry of an MPI tab as a state machine (RankEntry.key_step). No window and no ranks are needed.

const RE = MPIEnsemble.RankEntry
const RE_KM = MPIEnsemble.KeyMap

re_digit(d::Integer) = 0x30 + d

@testset "rank entry: outside the entry, only a shortcut is handled" begin
    @test RE.key_step(nothing, RE_KM.KEY_F1, 0, nothing) == (nothing, :pass)
    @test RE.key_step(nothing, re_digit(3), 0, nothing) == (nothing, :pass)
    @test RE.key_step(nothing, RE_KM.KEY_RETURN, 0, nothing) == (nothing, :pass)
    @test RE.key_step(nothing, RE_KM.KEY_F1, 0, :select) == (RE.Entry(:select, ""), :start)
    @test RE.key_step(nothing, RE_KM.KEY_F1 + 1, 0, :zoom) == (RE.Entry(:zoom, ""), :start)
end

@testset "rank entry: digits append, and a 2-digit number is read in full" begin
    entry, outcome = RE.key_step(nothing, RE_KM.KEY_F1, 0, :select)
    entry, outcome = RE.key_step(entry, re_digit(1), 0, nothing)
    @test (entry, outcome) == (RE.Entry(:select, "1"), :digit)
    entry, outcome = RE.key_step(entry, re_digit(2), 0, nothing)
    @test (entry, outcome) == (RE.Entry(:select, "12"), :digit)
    # Keypad digits carry the keypad modifier, which is not one of the modifiers that stop a digit.
    entry, outcome = RE.key_step(entry, re_digit(0), 0x20000000, nothing)
    @test (entry, outcome) == (RE.Entry(:select, "120"), :digit)
end

@testset "rank entry: Backspace deletes a digit, and does nothing to an empty entry" begin
    entry = RE.Entry(:zoom, "12")
    entry, outcome = RE.key_step(entry, RE_KM.KEY_BACKSPACE, 0, nothing)
    @test (entry, outcome) == (RE.Entry(:zoom, "1"), :backspace)
    entry, outcome = RE.key_step(entry, RE_KM.KEY_BACKSPACE, 0, nothing)
    @test (entry, outcome) == (RE.Entry(:zoom, ""), :backspace)
    entry, outcome = RE.key_step(entry, RE_KM.KEY_BACKSPACE, 0, nothing)
    @test (entry, outcome) == (RE.Entry(:zoom, ""), :backspace)
end

@testset "rank entry: Enter asks for the entry to be applied, and leaves it as it is" begin
    entry = RE.Entry(:select, "3")
    @test RE.key_step(entry, RE_KM.KEY_RETURN, 0, nothing) == (entry, :apply)
    @test RE.key_step(entry, RE_KM.KEY_ENTER, 0, nothing) == (entry, :apply)
    @test RE.key_step(RE.Entry(:select, ""), RE_KM.KEY_ENTER, 0, nothing) == (RE.Entry(:select, ""), :apply)
end

@testset "rank entry: Escape, or the same shortcut, cancels; the other shortcut switches" begin
    entry = RE.Entry(:select, "1")
    @test RE.key_step(entry, RE_KM.KEY_ESCAPE, 0, nothing) == (nothing, :cancel)
    @test RE.key_step(entry, RE_KM.KEY_F1, 0, :select) == (nothing, :cancel)
    @test RE.key_step(entry, RE_KM.KEY_F1 + 1, 0, :zoom) == (RE.Entry(:zoom, ""), :switch)
end

@testset "rank entry: other keys are not handled, but are consumed, while the entry is open" begin
    entry = RE.Entry(:zoom, "4")
    @test RE.key_step(entry, 0x41, 0, nothing) == (entry, :invalid)
    @test RE.key_step(entry, RE_KM.KEY_TAB, 0, nothing) == (entry, :invalid)
    @test RE.key_step(entry, re_digit(1), RE_KM.MOD_CTRL, nothing) == (entry, :invalid)
    @test RE.key_step(entry, re_digit(1), RE_KM.MOD_ALT, nothing) == (entry, :invalid)
    @test RE.key_step(entry, RE_KM.KEY_SHIFT, RE_KM.MOD_SHIFT, nothing) == (entry, :ignored)
    # Every key press has an outcome other than :pass, so no key reaches the pane while the entry is open.
    for key in (0x41, 0x31, RE_KM.KEY_RETURN, RE_KM.KEY_TAB, RE_KM.KEY_SHIFT)
        @test RE.key_step(entry, key, 0, nothing)[2] !== :pass
    end
end

@testset "rank entry: a number of more than 9 digits is refused" begin
    entry = RE.Entry(:select, "123456789")
    @test RE.key_step(entry, re_digit(0), 0, nothing) == (entry, :too_long)
    entry = RE.Entry(:select, "12345678")
    @test RE.key_step(entry, re_digit(9), 0, nothing) == (RE.Entry(:select, "123456789"), :digit)
end
