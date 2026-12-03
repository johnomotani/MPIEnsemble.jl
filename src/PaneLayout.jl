"""
    PaneLayout

The placement of the panes of an MPI tab in its grid of blocks. Each pane occupies a rectangle of whole blocks: it is
placed at a row and a column, and spans some rows and columns. A resize or a move places one pane and pushes the panes
that it covers along the grid (see `place_cell`). The grid grows in rows and columns as the panes need, and stays near
square. This module does not depend on the window.
"""
module PaneLayout

export Cell, default_layout, resize_cell, move_cell, push_cell, square_columns, compact, pane_at, check_layout

"""
    Cell(row, col, rows, cols)

The rectangle of one pane: its top row and left column (both from 1), and the number of rows and columns that it spans
(both at least 1).
"""
struct Cell
    row::Int
    col::Int
    rows::Int
    cols::Int

    function Cell(row::Integer, col::Integer, rows::Integer, cols::Integer)
        row >= 1 && col >= 1 && rows >= 1 && cols >= 1 ||
            throw(ArgumentError("a pane's row, column and spans must be at least 1, not $((row, col, rows, cols))"))
        return new(Int(row), Int(col), Int(rows), Int(cols))
    end
end

"""
    default_layout(nranks, columns)

The layout of `nranks` panes in a grid of `columns` columns, one block each, in rank order from the top left.
Pane `i` is at row `(i - 1) ÷ columns + 1` and column `(i - 1) % columns + 1`.
"""
function default_layout(nranks::Integer, columns::Integer)
    columns >= 1 || throw(ArgumentError("a grid needs at least one column, not $columns"))
    return [Cell((i - 1) ÷ columns + 1, (i - 1) % columns + 1, 1, 1) for i in 1:nranks]
end

# Whether the rectangle of `a` shares a block with that of `b`.
overlaps(a::Cell, b::Cell) =
    a.row < b.row + b.rows && b.row < a.row + a.rows && a.col < b.col + b.cols && b.col < a.col + a.cols

"""
    square_columns(layout, columns)

The number of columns of the grid that holds `layout`, when it has `columns` columns. It is the largest of `columns`, the
number of columns that the panes reach, and the number of columns of a square grid with as many blocks as the panes
cover. A grid never loses columns.
"""
function square_columns(layout::AbstractVector{Cell}, columns::Integer)
    isempty(layout) && return Int(columns)
    reach = maximum(c.col + c.cols - 1 for c in layout)
    blocks = sum(c.rows * c.cols for c in layout)
    return max(Int(columns), reach, isqrt(blocks - 1) + 1)
end

"""
    resize_cell(layout, columns, i, rows, cols)

Pane `i` spans `rows` rows and `cols` columns from its current top left block. Returns the new layout and the number of
columns of its grid, as `(layout, columns)`. See `place_cell`.
"""
function resize_cell(layout::AbstractVector{Cell}, columns::Integer, i::Integer, rows::Integer, cols::Integer)
    checkbounds(layout, i)
    old = layout[i]
    return place_cell(layout, columns, i, Cell(old.row, old.col, rows, cols))
end

"""
    move_cell(layout, columns, i, row, col)

Pane `i` moves to the top left block (`row`, `col`), keeping its size. Returns the new layout and the number of columns of
its grid, as `(layout, columns)`. See `place_cell`.
"""
function move_cell(layout::AbstractVector{Cell}, columns::Integer, i::Integer, row::Integer, col::Integer)
    checkbounds(layout, i)
    old = layout[i]
    return place_cell(layout, columns, i, Cell(row, col, old.rows, old.cols))
end

"""
    place_cell(layout, columns, i, cell)

Put pane `i` at `cell`, and push the panes that it covers. The covered panes are pushed in reading order of their
positions. Each one moves to the first block, from its own top left, where it does not overlap the placed pane or a pane
that has already moved. If that block is covered by a pane that has not moved, that pane is pushed in turn, so a chain of
panes shifts along the grid. Each pane moves at most once. Returns the new layout and the number of columns of its grid,
as `(layout, columns)`.
"""
function place_cell(layout::AbstractVector{Cell}, columns::Integer, i::Integer, cell::Cell)
    moved = Vector{Union{Nothing, Cell}}(nothing, length(layout))
    moved[i] = cell
    queue = Int[]
    push_covered!(queue, moved, layout, cell)
    while !isempty(queue)
        j = popfirst!(queue)
        c = layout[j]
        spot = empty_spot(moved, layout, j, columns, c.rows, c.cols)
        moved[j] = spot === nothing ? first_free(moved, columns, c.rows, c.cols, c.row, c.col) : spot
        push_covered!(queue, moved, layout, moved[j])
    end
    result = [something(moved[k], layout[k]) for k in eachindex(layout)]
    return compact(result, square_columns(result, columns))
end

# Add to `queue` the panes that have not moved, are not queued yet, and overlap `cell`. The queue stays in reading order.
function push_covered!(queue::Vector{Int}, moved::AbstractVector, layout::AbstractVector{Cell}, cell::Cell)
    added = false
    for k in eachindex(layout)
        if moved[k] === nothing && !(k in queue) && overlaps(layout[k], cell)
            push!(queue, k)
            added = true
        end
    end
    added && sort!(queue; by = k -> (layout[k].row, layout[k].col))
    return queue
end

"""
    push_cell(layout, columns)

Add one pane, a single block, at the first free block in reading order from the top left. Returns the new layout and the
number of columns of its grid, as `(layout, columns)`. The grid is made wide enough for the extra block before the pane
is placed.
"""
function push_cell(layout::AbstractVector{Cell}, columns::Integer)
    blocks = sum((c.rows * c.cols for c in layout); init = 0) + 1
    columns = max(Int(columns), isqrt(blocks - 1) + 1)
    cell = first_free(layout, columns, 1, 1, 1, 1)
    result = push!(Cell[c for c in layout], cell)
    return compact(result, square_columns(result, columns))
end

# The first rectangle of `rows` by `cols` blocks, in reading order from the top left, that overlaps no other pane. A pane
# that has moved is taken at its new place, and a pane that has not moved at its place in `layout`. Pane `j` is leaving its
# place, so its own block counts as free. Returns `nothing` when there is none.
function empty_spot(moved::AbstractVector, layout::AbstractVector{Cell}, j::Integer, columns::Integer,
        rows::Integer, cols::Integer)
    last_row = maximum(c.row + c.rows - 1 for c in layout)
    for m in moved
        m === nothing || (last_row = max(last_row, m.row + m.rows - 1))
    end
    for row in 1:last_row, col in 1:(columns - cols + 1)
        candidate = Cell(row, col, rows, cols)
        free = all(eachindex(layout)) do k
            k == j && return true
            other = moved[k] === nothing ? layout[k] : moved[k]
            !overlaps(other, candidate)
        end
        free && return candidate
    end
    return nothing
end

"""
    compact(layout, columns)

Remove the empty columns and rows of the grid, while the grid is not square. A column is removed while the grid has more
columns than the square grid for the blocks of the panes (see `square_columns`), and a row while it has more rows than
columns. Panes to the right of a removed column move left, and panes below a removed row move up. Returns the new layout
and its columns, as `(layout, columns)`.
"""
function compact(layout::AbstractVector{Cell}, columns::Integer)
    result = Cell[c for c in layout]
    isempty(result) && return (result, Int(columns))
    while true
        blocks = sum(c.rows * c.cols for c in result)
        if columns > isqrt(blocks - 1) + 1
            c = empty_column(result, columns)
            if c !== nothing
                result = Cell[p.col > c ? Cell(p.row, p.col - 1, p.rows, p.cols) : p for p in result]
                columns -= 1
                continue
            end
        end
        rows = maximum(p.row + p.rows - 1 for p in result)
        if rows > columns
            r = empty_row(result, rows)
            if r !== nothing
                result = Cell[p.row > r ? Cell(p.row - 1, p.col, p.rows, p.cols) : p for p in result]
                continue
            end
        end
        return (result, Int(columns))
    end
end

# The first column, from 1 to `columns`, that no pane covers, or `nothing`.
function empty_column(layout::AbstractVector{Cell}, columns::Integer)
    for col in 1:columns
        any(p -> p.col <= col < p.col + p.cols, layout) || return col
    end
    return nothing
end

# The first row, from 1 to `rows`, that no pane covers, or `nothing`.
function empty_row(layout::AbstractVector{Cell}, rows::Integer)
    for row in 1:rows
        any(p -> p.row <= row < p.row + p.rows, layout) || return row
    end
    return nothing
end

# The first rectangle of `rows` by `cols` blocks, in reading order from block (`from_row`, `from_col`), that overlaps no
# non-`nothing` entry of `placed` and lies within `columns` columns. Rows below the last one are always free, so this
# returns.
function first_free(placed::AbstractVector, columns::Integer, rows::Integer, cols::Integer,
        from_row::Integer, from_col::Integer)
    row = from_row
    first_col = from_col
    while true
        for col in first_col:(columns - cols + 1)
            candidate = Cell(row, col, rows, cols)
            any(p -> p !== nothing && overlaps(p, candidate), placed) || return candidate
        end
        row += 1
        first_col = 1
    end
end

"""
    pane_at(layout, row, col)

The index of the pane that covers block (`row`, `col`), or `nothing` when no pane does.
"""
function pane_at(layout::AbstractVector{Cell}, row::Integer, col::Integer)
    for (i, c) in pairs(layout)
        c.row <= row < c.row + c.rows && c.col <= col < c.col + c.cols && return i
    end
    return nothing
end

"""
    check_layout(layout, columns)

Throw `ArgumentError` unless `layout` is a placement of panes in a grid of `columns` columns: every pane lies within the
columns, and no two panes share a block. The rows of the grid are not limited. Used to check a layout that comes from
outside the window, such as a saved template, before it is applied.
"""
function check_layout(layout::AbstractVector{Cell}, columns::Integer)
    columns >= 1 || throw(ArgumentError("a grid needs at least one column, not $columns"))
    for (i, c) in pairs(layout)
        c.col + c.cols - 1 <= columns ||
            throw(ArgumentError("pane $i reaches column $(c.col + c.cols - 1), past the $columns columns of the grid"))
        for j in 1:(i - 1)
            overlaps(c, layout[j]) && throw(ArgumentError("panes $j and $i share a block"))
        end
    end
    return nothing
end

end # module
