# The default tab mode: the mode that a new MPI tab starts in, stored as an appearance setting (Settings.jl) and applied
# when an MPI tab is opened (Gui.jl). Uses the helpers of test_group_templates.jl, test_layout_templates.jl and
# test_mpi_tab.jl, which must be included first.

const DT_SETTINGS = MPIEnsemble.Settings

@testset "default tab mode: parsing and the stored values" begin
    @test DT_SETTINGS.parse_default_tab("separate") == (:separate, "")
    @test DT_SETTINGS.parse_default_tab("combined") == (:combined, "")
    @test DT_SETTINGS.parse_default_tab("group:pair") == (:group, "pair")
    @test DT_SETTINGS.parse_default_tab("layout:a:b") == (:layout, "a:b")
    @test_throws ArgumentError DT_SETTINGS.parse_default_tab("group:")
    @test_throws ArgumentError DT_SETTINGS.parse_default_tab("grid:pair")

    # A value in a settings file that is not a valid mode is an error, and nothing is read in its place.
    root = mktempdir()
    locations = gt_locations(root; project = false)
    write(locations.global_file, "[appearance]\ndefault_tab = \"grid:pair\"\n")
    @test_throws DT_SETTINGS.SettingsError DT_SETTINGS.load_appearance(locations)
    rm(locations.global_file)
    @test DT_SETTINGS.load_appearance(locations).default_tab.value == "separate"
end

@testset "default tab mode: named templates must exist and be stored where they are" begin
    root = mktempdir()
    locations = gt_locations(root; project = true)
    DT_SETTINGS.save_group_template(locations, "pair", ["0,2", "3"]; local_layer = false)
    DT_SETTINGS.save_group_template(locations, "mine", ["0"]; local_layer = true)

    apply(mode; local_layer = false) = DT_SETTINGS.apply_appearance(locations; maximise = true, maximise_local = false,
        width = "123", height = "33", size_local = false, default_tab = mode, default_tab_local = local_layer)

    # A template that does not exist, and a template saved only locally with the box unticked, store nothing.
    err = nothing
    try
        apply("group:nope")
    catch e
        err = e
    end
    @test err isa ArgumentError && err.msg == "there is no group template named \"nope\""
    @test_throws ArgumentError apply("group:mine")
    @test DT_SETTINGS.load_appearance(locations).default_tab.value == "separate"

    # A global template may be named from the global file or from the project.
    state = apply("group:pair")
    @test state.default_tab.value == "group:pair"
    @test state.default_tab.source === :global
    @test TOML.parsefile(locations.global_file)["appearance"]["default_tab"] == "group:pair"

    # The local template can be named only from the project, and then it is stored there.
    state = apply("group:mine"; local_layer = true)
    @test state.default_tab.value == "group:mine"
    @test state.default_tab.source === :local
    @test state.default_tab.local_value == "group:mine"

    # Deleting a template clears the setting that names it, in the layer that holds the setting.
    DT_SETTINGS.delete_group_template(locations, "mine")
    state = DT_SETTINGS.load_appearance(locations)
    @test state.default_tab.value == "group:pair"
    @test state.default_tab.local_value === nothing
    DT_SETTINGS.delete_group_template(locations, "pair")
    @test DT_SETTINGS.load_appearance(locations).default_tab.value == "separate"
    @test !haskey(TOML.parsefile(locations.global_file)["appearance"], "default_tab")
end

@testset "default tab mode: new MPI tabs start in the chosen mode" begin
    root = mktempdir()
    mt_with() do
        locations = gt_locations(root; project = false)
        DT_SETTINGS.save_group_template(locations, "pair", ["0,2", "3"]; local_layer = false)
        DT_SETTINGS.save_layout_template(locations, "two", 2, [(1, 1, 1, 1), (1, 2, 1, 1)], nothing, nothing;
            local_layer = false)
        DT_SETTINGS.apply_appearance(locations; maximise = true, maximise_local = false, width = "123",
            height = "33", size_local = false, default_tab = "group:pair", default_tab_local = false)
        win = MT_GUI.WindowState("", nothing, nothing; launch_options = MT_OPTIONS, locations)
        try
            MT_GUI.reload_appearance!(win)
            MT_GUI.reload_group_templates!(win)
            MT_GUI.reload_layout_templates!(win)
            # The choices are "Separate panes", "Combined output", then each group template and each layout template.
            @test length(win.default_tab_list) == 4
            @test win.props["defaultTab"] == "group:pair"

            # A group template gives the tab its groups, and the tab shows them in the groups mode.
            MT_GUI.open_mpi_tab!(win, 4)
            mpi = mt_mpi(win)
            @test mpi.mode === :groups
            @test [g.spec for g in mpi.groups] == ["0,2", "3"]
            # The group rows fill without any rank pane being shown, as the groups mode hides them.
            mt_run_until(() -> all(g -> any(!isempty, rg_rows(g)), mpi.groups), win)
            mt_run_until(() -> mpi.status !== :starting, win)

            # A layout template that does not fit the rank count is reported, and the tab starts in separate panes.
            DT_SETTINGS.apply_appearance(locations; maximise = true, maximise_local = false, width = "123",
                height = "33", size_local = false, default_tab = "layout:two", default_tab_local = false)
            MT_GUI.reload_appearance!(win)
            MT_GUI.open_mpi_tab!(win, 3)
            mpi3 = last(win.tabs.tabs).state
            @test mpi3.mode === :separate
            @test occursin("places 2 panes, but this tab has 3 ranks", mpi3.props["message"])
            mt_run_until(() -> mpi3.status !== :starting, win)

            # A layout template that fits gives the tab its placement, in the separate mode.
            MT_GUI.open_mpi_tab!(win, 2)
            mpi2 = last(win.tabs.tabs).state
            @test mpi2.mode === :separate
            @test [(c.row, c.col, c.rows, c.cols) for c in mpi2.layout] == [(1, 1, 1, 1), (1, 2, 1, 1)]
            mt_run_until(() -> mpi2.status !== :starting, win)

            # A layout that places rank groups creates them from its specifications, and places them.
            grid4 = [(1, 1, 1, 1), (1, 2, 1, 1), (2, 1, 1, 1), (2, 2, 1, 1)]
            DT_SETTINGS.save_layout_template(locations, "grouped4", 2, grid4, 2,
                [(1, 1, 1, 1), (1, 2, 1, 1), (2, 1, 1, 2)]; group_specs = ["0,2", "1", "3"], local_layer = false)
            DT_SETTINGS.apply_appearance(locations; maximise = true, maximise_local = false, width = "123",
                height = "33", size_local = false, default_tab = "layout:grouped4", default_tab_local = false)
            MT_GUI.reload_appearance!(win)
            MT_GUI.reload_layout_templates!(win)
            MT_GUI.open_mpi_tab!(win, 4)
            mpi5 = last(win.tabs.tabs).state
            @test [g.spec for g in mpi5.groups] == ["0,2", "1", "3"]
            @test mpi5.mode === :groups
            @test [(c.row, c.col, c.rows, c.cols) for c in mpi5.group_layout] == [(1, 1, 1, 1), (1, 2, 1, 1), (2, 1, 1, 2)]
            mt_run_until(() -> mpi5.status !== :starting, win)

            # The combined output mode starts the tab combined.
            DT_SETTINGS.apply_appearance(locations; maximise = true, maximise_local = false, width = "123",
                height = "33", size_local = false, default_tab = "combined", default_tab_local = false)
            MT_GUI.reload_appearance!(win)
            MT_GUI.open_mpi_tab!(win, 2)
            mpi4 = last(win.tabs.tabs).state
            @test mpi4.mode === :combined
            mt_run_until(() -> mpi4.status !== :starting, win)
        finally
            MT_GUI.reload_appearance!(win)
        end
    end
end
