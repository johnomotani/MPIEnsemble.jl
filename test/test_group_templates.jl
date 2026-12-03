# Group templates of an MPI tab in a window (Gui.jl), stored in the settings files (Settings.jl): saving the rank groups
# under a name in the global file or the local project, selecting a template to replace the groups, and deleting a
# template. Uses the helpers of test_combined_pane.jl and test_rank_groups.jl, which must be included first.

const GT_SETTINGS = MPIEnsemble.Settings

# Settings locations in the temporary directory `root`. With `project`, the local layer is a temporary project with a
# Project.toml; without it, there is no local project.
function gt_locations(root::AbstractString; project::Bool)
    global_file = joinpath(root, "config", "mpiensemble.toml")
    mkpath(dirname(global_file))
    if project
        dir = joinpath(root, "project")
        mkpath(dir)
        write(joinpath(dir, "Project.toml"), "name = \"Test\"\n")
        chosen = GT_SETTINGS.LocalProject(joinpath(dir, "Project.toml"), "test: temporary project")
    else
        chosen = GT_SETTINGS.LocalProject(nothing, "test: no project")
    end
    return GT_SETTINGS.Locations(global_file = global_file, project = chosen)
end

# The table of group templates of the global file, or an empty dictionary if the file holds none.
function gt_global(locations)
    isfile(locations.global_file) || return Dict{String, Any}()
    return get(TOML.parsefile(locations.global_file), "group_templates", Dict{String, Any}())
end

# The table of group templates of the local file, or an empty dictionary if the file holds none.
function gt_local(locations)
    file = GT_SETTINGS.local_preferences_file(locations.project.file)
    isfile(file) || return Dict{String, Any}()
    package = get(TOML.parsefile(file), "MPIEnsemble", Dict{String, Any}())
    return get(package, "group_templates", Dict{String, Any}())
end

@testset "group templates: default names, saving, and refused names" begin
    root = mktempdir()
    mt_with() do
        locations = gt_locations(root; project = false)
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS, locations)
        try
            cpw_start!(win)
            tab_id = only(t.id for t in win.tabs.tabs if t.kind === :mpi)
            @test MT_GUI.default_group_template_name(win) == "template1"
            @test win.props["hasGroupTemplates"] == false

            # A tab without rank groups has nothing to save.
            @test MT_GUI.save_group_template!(win, tab_id, "template1", false) == "the tab has no rank groups to save"
            @test isempty(win.group_templates)

            @test MT_GUI.add_rank_group!(win, tab_id, "0,2") == ""
            @test MT_GUI.add_rank_group!(win, tab_id, "3") == ""
            @test MT_GUI.save_group_template!(win, tab_id, "  template1 ", false) == ""
            @test [t.name for t in win.group_templates] == ["template1"]
            @test win.group_templates[1].specs == ["0,2", "3"]
            @test win.group_templates[1].source === :global
            @test length(win.template_list) == 1
            @test win.props["hasGroupTemplates"] == true
            @test win.props["hasGroups"] == true
            @test gt_global(locations)["template1"] == ["0,2", "3"]

            # The next default name is the first number that no template uses, and a refused name changes nothing.
            @test MT_GUI.default_group_template_name(win) == "template2"
            @test MT_GUI.save_group_template!(win, tab_id, "template1", false) ==
                "a group template named \"template1\" already exists"
            @test MT_GUI.save_group_template!(win, tab_id, "   ", false) == "enter a name for the group template"
            @test [t.name for t in win.group_templates] == ["template1"]
            @test length(win.template_list) == 1
            @test collect(keys(gt_global(locations))) == ["template1"]

            # Names are compared exactly, so a different capitalisation is a different name.
            @test MT_GUI.save_group_template!(win, tab_id, "Template1", false) == ""
            @test [t.name for t in win.group_templates] == ["Template1", "template1"]
            @test MT_GUI.default_group_template_name(win) == "template2"

            # Without a local project, a local template is refused and nothing is written.
            @test startswith(MT_GUI.save_group_template!(win, tab_id, "local", true),
                "the template cannot be stored for this project: ")
            @test length(win.group_templates) == 2
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "group templates: local templates are stored in the project and override global ones" begin
    root = mktempdir()
    mt_with() do
        locations = gt_locations(root; project = true)
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS, locations)
        try
            cpw_start!(win)
            tab_id = only(t.id for t in win.tabs.tabs if t.kind === :mpi)
            @test MT_GUI.add_rank_group!(win, tab_id, "0,2") == ""
            @test MT_GUI.save_group_template!(win, tab_id, "shared", false) == ""
            @test MT_GUI.add_rank_group!(win, tab_id, "3") == ""
            @test MT_GUI.save_group_template!(win, tab_id, "local only", true) == ""
            @test [(t.name, t.source) for t in win.group_templates] == [("local only", :local), ("shared", :global)]
            @test gt_local(locations)["local only"] == ["0,2", "3"]
            @test !haskey(gt_global(locations), "local only")
            @test !haskey(gt_local(locations), "shared")

            # A name that both layers store shows the local specifications, and deleting it removes both copies.
            global_templates = gt_global(locations)
            global_templates["both"] = ["1"]
            open(locations.global_file, "w") do io
                TOML.print(io, Dict("group_templates" => global_templates))
            end
            local_templates = gt_local(locations)
            local_templates["both"] = ["0,2"]
            open(GT_SETTINGS.local_preferences_file(locations.project.file), "w") do io
                TOML.print(io, Dict("MPIEnsemble" => Dict("group_templates" => local_templates)))
            end
            MT_GUI.reload_group_templates!(win)
            both = only(t for t in win.group_templates if t.name == "both")
            @test both.specs == ["0,2"]
            @test both.source === :local

            @test MT_GUI.delete_group_template!(win, "both") == ""
            @test !haskey(gt_global(locations), "both")
            @test !haskey(gt_local(locations), "both")
            @test MT_GUI.delete_group_template!(win, "local only") == ""
            @test isempty(gt_local(locations))
            @test [t.name for t in win.group_templates] == ["shared"]
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "group templates: selecting replaces the groups and shows the groups" begin
    root = mktempdir()
    mt_with() do
        locations = gt_locations(root; project = false)
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS, locations)
        try
            mpi = cpw_start!(win)
            tab_id = only(t.id for t in win.tabs.tabs if t.kind === :mpi)
            @test MT_GUI.add_rank_group!(win, tab_id, "0,2") == ""
            @test MT_GUI.add_rank_group!(win, tab_id, "3") == ""
            @test MT_GUI.save_group_template!(win, tab_id, "pair", false) == ""

            # Other groups, in the separate mode, are replaced by the template's groups, and the tab shows the groups.
            @test MT_GUI.add_rank_group!(win, tab_id, ">1") == ""
            MT_GUI.set_mode_tab!(win, tab_id, "separate")
            @test length(mpi.groups) == 3
            @test MT_GUI.select_group_template!(win, tab_id, "pair") == ""
            @test mpi.mode === :groups
            @test mpi.props["groupMode"] == true
            @test win.props["mode"] == "groups"
            @test [g.spec for g in mpi.groups] == ["0,2", "3"]
            @test [g.ranks for g in mpi.groups] == [[0, 2], [3]]
            @test [g.title for g in mpi.groups] == ["Ranks 0, 2", "Ranks 3"]
            @test length(mpi.group_list) == 2
            @test [g.props["label"] for g in mpi.groups] == ["0: Ranks 0, 2", "1: Ranks 3"]

            # The template itself is unchanged, and selecting it again gives the same groups.
            @test [t.name for t in win.group_templates] == ["pair"]
            @test win.group_templates[1].specs == ["0,2", "3"]
            @test MT_GUI.select_group_template!(win, tab_id, "pair") == ""
            @test [g.spec for g in mpi.groups] == ["0,2", "3"]

            # Removing every group leaves the tab with none, which the Mode menu reads.
            for group_id in [g.id for g in mpi.groups]
                MT_GUI.remove_rank_group!(win, tab_id, group_id)
            end
            @test win.props["hasGroups"] == false
            @test MT_GUI.select_group_template!(win, tab_id, "nope") ==
                "there is no group template named \"nope\""
            @test isempty(mpi.groups)
            @test MT_GUI.select_group_template!(win, tab_id, "pair") == ""
            @test win.props["hasGroups"] == true
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "group templates: a template that does not fit the tab's ranks is refused" begin
    root = mktempdir()
    mt_with() do
        locations = gt_locations(root; project = false)
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS, locations)
        try
            mpi = cpw_start!(win)
            tab_id = only(t.id for t in win.tabs.tabs if t.kind === :mpi)
            @test MT_GUI.add_rank_group!(win, tab_id, "0,2") == ""
            # A template saved from a tab with more ranks: rank 7 does not exist in this tab of 4 ranks.
            GT_SETTINGS.save_group_template(locations, "wide", ["1", "7"]; local_layer = false)
            MT_GUI.reload_group_templates!(win)
            msg = MT_GUI.select_group_template!(win, tab_id, "wide")
            @test !isempty(msg)
            @test [g.spec for g in mpi.groups] == ["0,2"]
            @test mpi.mode === :groups
            @test win.failure === nothing
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "group templates: deleting a template" begin
    root = mktempdir()
    mt_with() do
        locations = gt_locations(root; project = false)
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS, locations)
        try
            mpi = cpw_start!(win)
            tab_id = only(t.id for t in win.tabs.tabs if t.kind === :mpi)
            @test MT_GUI.add_rank_group!(win, tab_id, "0,2") == ""
            @test MT_GUI.save_group_template!(win, tab_id, "template1", false) == ""
            @test MT_GUI.save_group_template!(win, tab_id, "template2", false) == ""
            @test MT_GUI.save_group_template!(win, tab_id, "template3", false) == ""

            @test MT_GUI.delete_group_template!(win, "template2") == ""
            @test [t.name for t in win.group_templates] == ["template1", "template3"]
            @test length(win.template_list) == 2
            @test sort(collect(keys(gt_global(locations)))) == ["template1", "template3"]
            @test MT_GUI.default_group_template_name(win) == "template2"
            @test MT_GUI.delete_group_template!(win, "template2") ==
                "there is no group template named \"template2\""
            @test [t.name for t in win.group_templates] == ["template1", "template3"]

            @test MT_GUI.delete_group_template!(win, "template1") == ""
            @test MT_GUI.delete_group_template!(win, "template3") == ""
            @test isempty(win.group_templates)
            @test length(win.template_list) == 0
            @test win.props["hasGroupTemplates"] == false
            @test !isfile(locations.global_file)
            @test MT_GUI.default_group_template_name(win) == "template1"
            # The groups of the tab are not affected by deleting its templates.
            @test [g.spec for g in mpi.groups] == ["0,2"]
        finally
            MT_GUI.shutdown!(win)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "group templates: a new window reads the templates from the settings files" begin
    root = mktempdir()
    mt_with() do
        locations = gt_locations(root; project = false)
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS, locations)
        try
            cpw_start!(win)
            tab_id = only(t.id for t in win.tabs.tabs if t.kind === :mpi)
            @test MT_GUI.add_rank_group!(win, tab_id, "0,2") == ""
            @test MT_GUI.save_group_template!(win, tab_id, "kept", false) == ""
        finally
            MT_GUI.shutdown!(win)
        end
        # A second window with the same files, as the application's start-up does.
        win2 = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS, locations)
        try
            @test isempty(win2.group_templates)
            MT_GUI.reload_group_templates!(win2)
            @test [t.name for t in win2.group_templates] == ["kept"]
            @test win2.group_templates[1].specs == ["0,2"]
            @test length(win2.template_list) == 1
            @test win2.props["hasGroupTemplates"] == true
        finally
            MT_GUI.shutdown!(win2)
        end
    end
    @test mt_fake_processes_gone()
end

@testset "group templates: an invalid template in a settings file is an error" begin
    root = mktempdir()
    locations = gt_locations(root; project = false)
    write(locations.global_file, "[group_templates]\nbad = \"0,2\"\n")
    win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS, locations)
    try
        err = try
            MT_GUI.reload_group_templates!(win)
            nothing
        catch e
            e
        end
        @test err isa GT_SETTINGS.SettingsError
        @test occursin("group template \"bad\" must be an array of rank specifications", sprint(showerror, err))
        @test isempty(win.group_templates)
    finally
        MT_GUI.shutdown!(win)
    end
end

@testset "group templates: patterns are stored as written and resolved for the tab's ranks" begin
    root = mktempdir()
    mt_with() do
        locations = gt_locations(root; project = false)
        win = MT_GUI.WindowState("", nothing, 4; launch_options = MT_OPTIONS, locations)
        try
            cpw_start!(win)
            tab_id = only(t.id for t in win.tabs.tabs if t.kind === :mpi)
            @test MT_GUI.add_rank_group!(win, tab_id, ">1") == ""
            @test MT_GUI.add_rank_group!(win, tab_id, "0") == ""
            @test MT_GUI.save_group_template!(win, tab_id, "pattern", false) == ""
            # The file holds the pattern as it was written, not the ranks it matched in this tab.
            @test gt_global(locations)["pattern"] == [">1", "0"]
        finally
            MT_GUI.shutdown!(win)
        end

        # A tab with two ranks has no rank above 1, so the template is refused and the groups are unchanged.
        win2 = MT_GUI.WindowState("", nothing, 2; launch_options = MT_OPTIONS, locations)
        try
            mpi2 = cpw_start!(win2)
            tab2 = only(t.id for t in win2.tabs.tabs if t.kind === :mpi)
            MT_GUI.reload_group_templates!(win2)
            @test MT_GUI.select_group_template!(win2, tab2, "pattern") == "no rank matches \">1\""
            @test isempty(mpi2.groups)
        finally
            MT_GUI.shutdown!(win2)
        end

        # A tab with three ranks resolves ">1" to rank 2, and "0" stays rank 0.
        win4 = MT_GUI.WindowState("", nothing, 3; launch_options = MT_OPTIONS, locations)
        try
            mpi4 = cpw_start!(win4)
            tab4 = only(t.id for t in win4.tabs.tabs if t.kind === :mpi)
            MT_GUI.reload_group_templates!(win4)
            @test MT_GUI.select_group_template!(win4, tab4, "pattern") == ""
            @test [g.ranks for g in mpi4.groups] == [[2], [0]]
            @test [g.spec for g in mpi4.groups] == [">1", "0"]
        finally
            MT_GUI.shutdown!(win4)
        end

        # A tab with more ranks resolves ">1" to every rank above 1.
        win3 = MT_GUI.WindowState("", nothing, 6; launch_options = MT_OPTIONS, locations)
        try
            mpi3 = cpw_start!(win3)
            tab3 = only(t.id for t in win3.tabs.tabs if t.kind === :mpi)
            MT_GUI.reload_group_templates!(win3)
            @test MT_GUI.select_group_template!(win3, tab3, "pattern") == ""
            @test [g.ranks for g in mpi3.groups] == [[2, 3, 4, 5], [0]]
        finally
            MT_GUI.shutdown!(win3)
        end
    end
    @test mt_fake_processes_gone()
end
