# Layout templates of an MPI tab (Gui.jl), stored in the settings files (Settings.jl): saving the placement of the panes
# under a name, selecting a template to restore it, and deleting one. Uses the helpers of test_mpi_tab.jl,
# test_rearrange.jl and test_group_templates.jl, which must be included first.

const LT_SETTINGS = MPIEnsemble.Settings

# The table of layout templates of the global file, or an empty dictionary if the file holds none.
function lt_global(locations)
    isfile(locations.global_file) || return Dict{String, Any}()
    return get(TOML.parsefile(locations.global_file), "layout_templates", Dict{String, Any}())
end

# The table of layout templates of the local file, or an empty dictionary if the file holds none.
function lt_local(locations)
    file = LT_SETTINGS.local_preferences_file(locations.project.file)
    isfile(file) || return Dict{String, Any}()
    package = get(TOML.parsefile(file), "MPIEnsemble", Dict{String, Any}())
    return get(package, "layout_templates", Dict{String, Any}())
end

# The rectangles of `layout`, as the tuples that the templates hold.
lt_cells(layout) = [(c.row, c.col, c.rows, c.cols) for c in layout]

@testset "layout templates: saving, refused names, and selecting restores the placement" begin
    root = mktempdir()
    mt_with() do
        locations = gt_locations(root; project = false)
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS, locations)
        try
            mpi = ra_start!(win)
            tab_id = ra_mpi_tab(win).id
            @test MT_GUI.default_layout_template_name(win) == "layout1"
            @test win.props["hasLayoutTemplates"] == false

            # The default placement is saved without the rank groups, as the tab has not placed them.
            @test MT_GUI.save_layout_template!(win, tab_id, "layout1", false) == ""
            @test [t.name for t in win.layout_templates] == ["layout1"]
            @test win.layout_templates[1].cells == lt_cells(MT_GUI.PaneLayout.default_layout(5, 3))
            @test win.layout_templates[1].columns == 3
            @test win.layout_templates[1].group_cells === nothing
            @test win.layout_templates[1].source === :global
            @test length(win.layout_template_list) == 1
            @test win.props["hasLayoutTemplates"] == true
            @test lt_global(locations)["layout1"] == Dict{String, Any}("columns" => 3,
                "cells" => [[r, c, 1, 1] for (r, c) in ((1, 1), (1, 2), (1, 3), (2, 1), (2, 2))])
            @test MT_GUI.default_layout_template_name(win) == "layout2"

            # A refused name changes nothing.
            @test MT_GUI.save_layout_template!(win, tab_id, "layout1", false) ==
                "a layout template named \"layout1\" already exists"
            @test MT_GUI.save_layout_template!(win, tab_id, "   ", false) == "enter a name for the layout template"
            @test length(win.layout_templates) == 1

            # Rank 4 moves onto rank 0's place. Save that placement, then select the default one: it is restored.
            MT_GUI.set_rearranging!(win, mpi, true)
            MT_GUI.move_rank!(mpi, 4, 0)
            moved = copy(mpi.layout)
            moved_columns = mpi.grid_columns
            @test MT_GUI.save_layout_template!(win, tab_id, "moved", false) == ""
            @test MT_GUI.select_layout_template!(win, tab_id, "layout1") == ""
            @test mpi.layout == MT_GUI.PaneLayout.default_layout(5, 3)
            @test mpi.grid_columns == 3
            @test ra_cell(mpi.views[5]) == (1, 1, 1, 1)
            @test MT_GUI.select_layout_template!(win, tab_id, "moved") == ""
            @test mpi.layout == moved
            @test mpi.grid_columns == moved_columns
            @test ra_cell(mpi.views[5]) == (0, 0, 1, 1)

            # Selecting a name that is not stored, or deleting it, is refused and changes nothing.
            @test MT_GUI.select_layout_template!(win, tab_id, "missing") == "there is no layout template named \"missing\""
            @test MT_GUI.delete_layout_template!(win, "missing") == "there is no layout template named \"missing\""
            @test mpi.layout == moved

            # Deleting removes the template from the window and the file.
            @test MT_GUI.delete_layout_template!(win, "moved") == ""
            @test [t.name for t in win.layout_templates] == ["layout1"]
            @test !haskey(lt_global(locations), "moved")
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "layout templates: the rank groups are saved and selected with the panes" begin
    root = mktempdir()
    mt_with() do
        locations = gt_locations(root; project = false)
        win = MT_GUI.WindowState("", nothing, 5; launch_options = MT_OPTIONS, locations)
        try
            mpi = ra_start!(win)
            tab_id = ra_mpi_tab(win).id
            MT_GUI.add_rank_group!(win, tab_id, "0,1")
            MT_GUI.add_rank_group!(win, tab_id, "2")
            MT_GUI.add_rank_group!(win, tab_id, "3,4")
            g1 = mpi.groups[1].id
            MT_GUI.set_rearranging!(win, mpi, true)
            MT_GUI.resize_group!(mpi, g1, 1, 2)
            groups_layout = copy(mpi.group_layout)
            groups_columns = mpi.group_columns
            @test MT_GUI.save_layout_template!(win, tab_id, "groups", false) == ""
            @test win.layout_templates[1].group_cells == lt_cells(groups_layout)
            @test win.layout_templates[1].group_columns == groups_columns

            # Selecting the template restores the placed groups after they are moved back to the default grid.
            MT_GUI.resize_group!(mpi, g1, 1, 1)
            @test mpi.group_layout != groups_layout
            @test MT_GUI.select_layout_template!(win, tab_id, "groups") == ""
            @test mpi.group_layout == groups_layout

            # A template that places a different number of groups is refused, and so is one for other ranks.
            open(locations.global_file, "w") do io
                TOML.print(io, Dict("layout_templates" => Dict(
                    "one group" => Dict("columns" => 3, "cells" => [[1, 1, 1, 1], [1, 2, 1, 1], [1, 3, 1, 1], [2, 1, 1, 1], [2, 2, 1, 1]],
                        "group_columns" => 1, "group_cells" => [[1, 1, 1, 1]], "group_specs" => ["0"]),
                    "two ranks" => Dict("columns" => 2, "cells" => [[1, 1, 1, 1], [1, 2, 1, 1]]),
                    "overlap" => Dict("columns" => 3, "cells" => [[1, 1, 1, 2], [1, 2, 1, 1], [2, 1, 1, 1],
                        [2, 2, 1, 1], [2, 3, 1, 1]]))))
            end
            MT_GUI.reload_layout_templates!(win)
            before = copy(mpi.layout)
            @test MT_GUI.select_layout_template!(win, tab_id, "one group") ==
                "layout template \"one group\" places 1 rank groups, but this tab has 3"
            @test MT_GUI.select_layout_template!(win, tab_id, "two ranks") ==
                "layout template \"two ranks\" places 2 panes, but this tab has 5 ranks"
            @test MT_GUI.select_layout_template!(win, tab_id, "overlap") ==
                "layout template \"overlap\" is not a valid layout: panes 1 and 2 share a block"
            @test mpi.layout == before
            @test mpi.group_layout == groups_layout
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "layout templates: settings files store both layers and reject malformed templates" begin
    root = mktempdir()
    locations = gt_locations(root; project = true)
    plain = [(1, 1, 1, 1), (1, 2, 1, 1)]
    grouped = [(1, 1, 2, 1), (1, 2, 1, 1)]

    LT_SETTINGS.save_layout_template(locations, "plain", 2, plain, nothing, nothing; local_layer = false)
    LT_SETTINGS.save_layout_template(locations, "grouped", 2, grouped, 2, [(1, 1, 1, 1), (1, 2, 1, 1)];
        group_specs = ["0", "1"], local_layer = true)
    states = LT_SETTINGS.load_layout_templates(locations)
    @test [(t.name, t.source) for t in states] == [("grouped", :local), ("plain", :global)]
    @test states[1].cells == grouped
    @test states[1].group_columns == 2
    @test states[1].group_cells == [(1, 1, 1, 1), (1, 2, 1, 1)]
    @test states[2].group_cells === nothing
    @test lt_local(locations)["grouped"]["group_cells"] == [[1, 1, 1, 1], [1, 2, 1, 1]]
    @test !haskey(lt_global(locations), "grouped")
    @test !haskey(lt_local(locations), "plain")

    # A name that is already stored, a template with no panes, and a half-given group placement are refused.
    @test_throws ArgumentError LT_SETTINGS.save_layout_template(locations, "plain", 2, plain, nothing, nothing;
        local_layer = false)
    @test_throws ArgumentError LT_SETTINGS.save_layout_template(locations, "empty", 2, [], nothing, nothing;
        local_layer = false)
    @test_throws ArgumentError LT_SETTINGS.save_layout_template(locations, "half", 2, plain, 2, nothing;
        local_layer = false)
    @test length(LT_SETTINGS.load_layout_templates(locations)) == 2

    # A local template overrides a global one of the same name, and deleting removes both copies. Saving cannot make the
    # global copy, as a name stored in either layer is refused, so the file is written directly.
    open(locations.global_file, "w") do io
        TOML.print(io, Dict("layout_templates" => Dict(
            "grouped" => Dict("columns" => 1, "cells" => [[1, 1, 1, 1]]),
            "plain" => Dict("columns" => 2, "cells" => [[1, 1, 1, 1], [1, 2, 1, 1]]))))
    end
    @test [(t.name, t.source, t.columns) for t in LT_SETTINGS.load_layout_templates(locations)] ==
        [("grouped", :local, 2), ("plain", :global, 2)]
    LT_SETTINGS.delete_layout_template(locations, "grouped")
    @test [t.name for t in LT_SETTINGS.load_layout_templates(locations)] == ["plain"]
    @test !haskey(lt_global(locations), "grouped")
    @test !haskey(lt_local(locations), "grouped")
    @test_throws ArgumentError LT_SETTINGS.delete_layout_template(locations, "grouped")

    # A stored template that is malformed fails the load, rather than being skipped.
    open(locations.global_file, "w") do io
        TOML.print(io, Dict("layout_templates" => Dict("bad" => Dict("columns" => 2, "cells" => [[1, 1, 1]]))))
    end
    @test_throws LT_SETTINGS.SettingsError LT_SETTINGS.load_layout_templates(locations)
end
