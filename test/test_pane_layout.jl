# The placement of the panes of an MPI tab as pure functions (PaneLayout). No window and no ranks are needed.

const PL = MPIEnsemble.PaneLayout

@testset "pane layout: the default layout is the grid in rank order" begin
    layout = PL.default_layout(5, 3)
    @test layout == [PL.Cell(1, 1, 1, 1), PL.Cell(1, 2, 1, 1), PL.Cell(1, 3, 1, 1),
        PL.Cell(2, 1, 1, 1), PL.Cell(2, 2, 1, 1)]
    @test PL.default_layout(0, 2) == PL.Cell[]
    @test_throws ArgumentError PL.default_layout(4, 0)
end

@testset "pane layout: cells need positive rows, columns and spans" begin
    @test_throws "a pane's row, column and spans must be at least 1" PL.Cell(0, 1, 1, 1)
    @test_throws "a pane's row, column and spans must be at least 1" PL.Cell(1, 1, 1, 0)
end

@testset "pane layout: a resize that covers nothing changes only the resized pane" begin
    layout = PL.default_layout(2, 2)
    resized, columns = PL.resize_cell(layout, 2, 1, 2, 1)
    @test resized == [PL.Cell(1, 1, 2, 1), PL.Cell(1, 2, 1, 1)]
    @test columns == 2
    # The input is not changed.
    @test layout[1] == PL.Cell(1, 1, 1, 1)
end

@testset "pane layout: a resize past the last column adds columns" begin
    layout = PL.default_layout(2, 2)
    resized, columns = PL.resize_cell(layout, 2, 1, 1, 3)
    # Pane 2 is covered, and moves to the next free block below pane 1.
    @test resized == [PL.Cell(1, 1, 1, 3), PL.Cell(2, 1, 1, 1)]
    @test columns == 3
end

@testset "pane layout: a pane that covers another pushes it, and the chain shifts along" begin
    layout = PL.default_layout(3, 3)
    # Growing pane 1 over pane 2 pushes pane 2 to (1, 3), which pushes pane 3 to the next row.
    resized, columns = PL.resize_cell(layout, 3, 1, 1, 2)
    @test resized == [PL.Cell(1, 1, 1, 2), PL.Cell(1, 3, 1, 1), PL.Cell(2, 1, 1, 1)]
    @test columns == 3
end

@testset "pane layout: a move takes the place of another pane, which fills the block left behind" begin
    layout = PL.default_layout(3, 3)
    moved, columns = PL.move_cell(layout, 3, 1, 1, 2)
    # Pane 1 takes block (1, 2). Pane 2 fills the block that pane 1 has left, at (1, 1), so pane 3 is not moved.
    @test moved == [PL.Cell(1, 2, 1, 1), PL.Cell(1, 1, 1, 1), PL.Cell(1, 3, 1, 1)]
    @test columns == 3
end

@testset "pane layout: a move into an empty block needs no pushes" begin
    layout = PL.default_layout(2, 2)
    moved, columns = PL.move_cell(layout, 2, 1, 2, 2)
    @test moved == [PL.Cell(2, 2, 1, 1), PL.Cell(1, 2, 1, 1)]
    @test columns == 2
end

@testset "pane layout: the grid is kept near square" begin
    @test PL.square_columns([PL.Cell(1, 1, 1, 1)], 1) == 1
    @test PL.square_columns(PL.default_layout(5, 3), 3) == 3
    # A pane spanning four columns needs four columns, whatever the blocks cover.
    @test PL.square_columns([PL.Cell(1, 1, 1, 4)], 2) == 4
    # The grid never loses columns.
    @test PL.square_columns(PL.default_layout(2, 2), 4) == 4
end

@testset "pane layout: push_cell adds a block at the first free place, and widens the grid as needed" begin
    layout, columns = PL.push_cell(PL.default_layout(2, 2), 2)
    @test layout == [PL.Cell(1, 1, 1, 1), PL.Cell(1, 2, 1, 1), PL.Cell(2, 1, 1, 1)]
    @test columns == 2
    layout, columns = PL.push_cell(PL.default_layout(4, 2), 2)
    @test layout[5] == PL.Cell(1, 3, 1, 1)
    @test columns == 3
    # With a two-column pane in the way, the new block goes below it.
    layout, columns = PL.push_cell([PL.Cell(1, 1, 1, 2)], 2)
    @test layout == [PL.Cell(1, 1, 1, 2), PL.Cell(2, 1, 1, 1)]
    @test columns == 2
end

@testset "pane layout: pane_at finds the pane covering a block" begin
    layout = [PL.Cell(1, 1, 2, 1), PL.Cell(1, 2, 1, 2)]
    @test PL.pane_at(layout, 1, 1) == 1
    @test PL.pane_at(layout, 2, 1) == 1
    @test PL.pane_at(layout, 1, 2) == 2
    @test PL.pane_at(layout, 1, 3) == 2
    @test PL.pane_at(layout, 2, 2) === nothing
    @test PL.pane_at(layout, 3, 1) === nothing
end

@testset "pane layout: an empty column is removed while the grid is wider than square" begin
    # Two blocks in a grid of three columns: the square grid for them has two columns, so the empty middle column goes.
    @test PL.compact([PL.Cell(1, 1, 1, 1), PL.Cell(1, 3, 1, 1)], 3) == ([PL.Cell(1, 1, 1, 1), PL.Cell(1, 2, 1, 1)], 2)
end

@testset "pane layout: an empty row is removed while the grid is taller than wide" begin
    @test PL.compact([PL.Cell(1, 1, 1, 1), PL.Cell(3, 1, 1, 1)], 1) == ([PL.Cell(1, 1, 1, 1), PL.Cell(2, 1, 1, 1)], 1)
end

@testset "pane layout: a square grid keeps its empty columns" begin
    # Two blocks side by side in two columns: removing the empty column would leave one column of two blocks.
    layout = [PL.Cell(2, 2, 1, 1), PL.Cell(1, 2, 1, 1)]
    @test PL.compact(layout, 2) == (layout, 2)
end

@testset "pane layout: shrinking a pane removes the column that it leaves empty" begin
    layout = [PL.Cell(1, 1, 1, 3), PL.Cell(2, 1, 1, 1)]
    @test PL.resize_cell(layout, 3, 1, 1, 1) == ([PL.Cell(1, 1, 1, 1), PL.Cell(2, 1, 1, 1)], 2)
end

@testset "pane layout: check_layout accepts a placement in the grid and refuses others" begin
    @test PL.check_layout(PL.default_layout(5, 3), 3) === nothing
    @test PL.check_layout([PL.Cell(1, 1, 2, 2), PL.Cell(3, 1, 1, 1)], 2) === nothing
    @test_throws ArgumentError PL.check_layout(PL.default_layout(2, 1), 0)
    @test_throws "pane 2 reaches column 3, past the 2 columns of the grid" PL.check_layout([PL.Cell(1, 1, 1, 1), PL.Cell(1, 2, 1, 2)], 2)
    @test_throws "panes 1 and 2 share a block" PL.check_layout([PL.Cell(1, 1, 2, 1), PL.Cell(2, 1, 1, 1)], 2)
end
