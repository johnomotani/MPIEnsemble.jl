# Appearance settings: the window's start-up maximising and its size in characters, in the global settings file and the
# local LocalPreferences.toml. Every file and directory is in a temporary directory, so the real config directory and
# the real projects are never read or written.

const AP = MPIEnsemble.Settings

const AP_PACKAGE_UUID = "842cab18-bf0f-4590-b351-c56cac5de6ce"

# The exception that `f` throws, or `nothing` if it returns.
function ap_thrown(f)
    try
        f()
    catch err
        return err
    end
    return nothing
end

# A new temporary root with no Project.toml above it, so that no project is found by the search from it.
function ap_root()
    root = mktempdir()
    @assert Base.current_project(root) === nothing "the temporary root $root is inside a project"
    return root
end

# A project in `dir`, whose Project.toml is returned as its path.
function ap_project(dir::AbstractString)
    mkpath(dir)
    file = joinpath(dir, "Project.toml")
    write(file, "name = \"Analysis\"\nuuid = \"7b2e4d61-1f3a-4e8c-8b20-9c5d6e7f8a21\"\n")
    return file
end

ap_global(root) = joinpath(root, "config", "mpiensemble.toml")

# Locations with the global file in `root`, and the local project `project` (a Project.toml path, or nothing).
function ap_locations(root; project = nothing)
    chosen = project === nothing ? AP.LocalProject(nothing, "test: no project") :
        AP.LocalProject(project, "test: explicit")
    return AP.Locations(global_file = ap_global(root), project = chosen)
end

# Write `text` to a file, creating its directory.
function ap_write(file::AbstractString, text::AbstractString)
    mkpath(dirname(file))
    write(file, text)
    return file
end

const AP_DEFAULT_SIZE = (width = 123, height = 33)

@testset "appearance: with no settings files the built-in defaults apply, and no file is created" begin
    root = ap_root()
    state = AP.load_appearance(ap_locations(root))
    @test state.maximise.value == true
    @test state.maximise.source === :default
    @test state.maximise.local_value === nothing
    @test state.size.value == AP_DEFAULT_SIZE
    @test state.size.source === :default
    @test state.size.inherited == AP_DEFAULT_SIZE
    @test !ispath(ap_global(root))
end

@testset "appearance: the global table sets both settings, and the local table overrides the size" begin
    root = ap_root()
    project = ap_project(joinpath(root, "project"))
    ap_write(ap_global(root), """
        [appearance]
        maximise_window = false
        window_width = 100
        window_height = 30
        """)
    state = AP.load_appearance(ap_locations(root))
    @test state.maximise.value == false
    @test state.maximise.source === :global
    @test state.size.value == (width = 100, height = 30)
    @test state.size.source === :global
    @test state.size.inherited == (width = 100, height = 30)

    ap_write(joinpath(root, "project", "LocalPreferences.toml"), """
        [MPIEnsemble]
        appearance_window_width = 200
        appearance_window_height = 50
        """)
    state = AP.load_appearance(ap_locations(root; project))
    @test state.size.value == (width = 200, height = 50)
    @test state.size.source === :local
    @test state.size.local_value == (width = 200, height = 50)
    @test state.size.inherited == (width = 100, height = 30)
    @test state.maximise.value == false
    @test state.maximise.source === :global
end

@testset "appearance: a file that holds a wrong or incomplete value is an error that names the key" begin
    root = ap_root()
    file = ap_global(root)
    for (text, expected) in (
        ("[appearance]\nwindow_width = 0\nwindow_height = 30\n", "window_width must be a whole number of characters"),
        ("[appearance]\nwindow_width = \"wide\"\nwindow_height = 30\n", "window_width must be a whole number"),
        ("[appearance]\nwindow_width = 1.5\nwindow_height = 30\n", "window_width must be a whole number"),
        ("[appearance]\nwindow_width = true\nwindow_height = 30\n", "window_width must be a whole number"),
        ("[appearance]\nwindow_width = 100\n", "window_width is set without window_height"),
        ("[appearance]\nwindow_height = 30\n", "window_height is set without window_width"),
        ("[appearance]\nmaximise_window = \"yes\"\n", "maximise_window must be true or false"),
        ("[appearance]\ncolour = \"blue\"\n", "key appearance.colour is not an appearance setting"),
    )
        ap_write(file, text)
        err = ap_thrown(() -> AP.load_appearance(ap_locations(root)))
        @test err isa AP.SettingsError
        @test occursin(expected, err.msg)
        @test occursin(file, err.msg)
    end
end

@testset "appearance: an invalid local key or value is an error that names the local file" begin
    root = ap_root()
    project = ap_project(joinpath(root, "project"))
    local_file = joinpath(root, "project", "LocalPreferences.toml")
    for (text, expected) in (
        ("[MPIEnsemble]\nappearance_window_width = 0\nappearance_window_height = 30\n",
            "appearance_window_width must be a whole number"),
        ("[MPIEnsemble]\nappearance_window_width = 100\n", "appearance_window_width is set without appearance_window_height"),
        ("[MPIEnsemble]\nappearance_colour = \"blue\"\n", "key MPIEnsemble.appearance_colour is not an appearance setting"),
    )
        ap_write(local_file, text)
        err = ap_thrown(() -> AP.load_appearance(ap_locations(root; project)))
        @test err isa AP.SettingsError
        @test occursin(expected, err.msg)
        @test occursin(local_file, err.msg)
    end
end

@testset "appearance: OK writes only the changed settings to the global file, and keeps its other tables" begin
    root = ap_root()
    file = ap_global(root)
    ap_write(file, "[shortcuts]\nselect = \"F5\"\n")
    state = AP.apply_appearance(ap_locations(root); maximise = false, maximise_local = false, width = "90",
        height = "25", size_local = false, default_tab = "separate", default_tab_local = false)
    @test state.maximise.value == false
    @test state.maximise.source === :global
    @test state.size.value == (width = 90, height = 25)
    data = TOML.parsefile(file)
    @test data["shortcuts"] == Dict("select" => "F5")
    @test data["appearance"] == Dict("maximise_window" => false, "window_width" => 90, "window_height" => 25)

    # Setting the same values again writes nothing, so the file is unchanged.
    before = read(file, String)
    AP.apply_appearance(ap_locations(root); maximise = false, maximise_local = false, width = " 90 ",
        height = "25", size_local = false, default_tab = "separate", default_tab_local = false)
    @test read(file, String) == before
end

@testset "appearance: a ticked box stores this project's values, and an unticked box removes them" begin
    root = ap_root()
    project = ap_project(joinpath(root, "project"))
    locations = ap_locations(root; project)
    state = AP.apply_appearance(locations; maximise = true, maximise_local = false, width = "123", height = "33",
        size_local = true, default_tab = "separate", default_tab_local = false)
    # The size equals the built-in default, so the global file keeps no size, and the local size is the one stored.
    @test state.size.source === :local
    @test state.size.local_value == (width = 123, height = 33)
    local_file = joinpath(root, "project", "LocalPreferences.toml")
    @test TOML.parsefile(local_file)["MPIEnsemble"] == Dict("appearance_window_width" => 123,
        "appearance_window_height" => 33)
    @test !ispath(ap_global(root))

    state = AP.apply_appearance(locations; maximise = true, maximise_local = false, width = "123", height = "33",
        size_local = false, default_tab = "separate", default_tab_local = false)
    @test state.size.source === :default
    @test state.size.local_value === nothing
    @test !ispath(local_file)
end

@testset "appearance: a value stored for the project is kept when the global value changes" begin
    root = ap_root()
    project = ap_project(joinpath(root, "project"))
    locations = ap_locations(root; project)
    AP.apply_appearance(locations; maximise = false, maximise_local = true, width = "80", height = "20",
        size_local = false, default_tab = "separate", default_tab_local = false)
    state = AP.apply_appearance(locations; maximise = false, maximise_local = true, width = "60", height = "15",
        size_local = false, default_tab = "separate", default_tab_local = false)
    @test state.maximise.value == false
    @test state.maximise.source === :local
    @test state.maximise.inherited == true
    @test state.size.value == (width = 60, height = 15)
    @test state.size.source === :global
    local_file = joinpath(root, "project", "LocalPreferences.toml")
    @test TOML.parsefile(local_file)["MPIEnsemble"] == Dict("appearance_maximise_window" => false)
end

@testset "appearance: an invalid size text stores nothing, and the message names the field" begin
    root = ap_root()
    file = ap_global(root)
    for (width, height, label) in (("0", "40", "Default window width"), ("120", "abc", "Default window height"),
            ("", "40", "Default window width"), ("12.5", "40", "Default window width"))
        err = ap_thrown(() -> AP.apply_appearance(ap_locations(root); maximise = false, maximise_local = false,
            width, height, size_local = false, default_tab = "separate", default_tab_local = false))
        @test err isa ArgumentError
        @test startswith(err.msg, label * " must be a whole number of characters, at least 1")
        @test !ispath(file)
    end
end

@testset "appearance: a local value is refused with no local project, and nothing is written" begin
    root = ap_root()
    err = ap_thrown(() -> AP.apply_appearance(ap_locations(root); maximise = true, maximise_local = true,
        width = "120", height = "40", size_local = false, default_tab = "separate", default_tab_local = false))
    @test err isa ArgumentError
    @test occursin("the setting cannot be stored for this project", err.msg)
    @test !ispath(ap_global(root))
end

@testset "appearance: the shortcut settings and the appearance settings keep each other's tables" begin
    root = ap_root()
    locations = ap_locations(root)
    AP.apply_appearance(locations; maximise = false, maximise_local = false, width = "100", height = "30",
        size_local = false, default_tab = "separate", default_tab_local = false)
    AP.apply_shortcuts(locations, merge(Dict(:select => ("F5", false), :zoom => ("F2", false), :reset => ("F3", false),
        :reset_layout => ("F4", false)), Dict(a => (AP.DEFAULTS[a], false) for a in AP.WINDOW_ACTIONS)))
    data = TOML.parsefile(ap_global(root))
    @test data["appearance"] == Dict("maximise_window" => false, "window_width" => 100, "window_height" => 30)
    @test data["shortcuts"] == Dict("select" => "F5")
    @test AP.load_appearance(locations).size.value == (width = 100, height = 30)
    @test AP.load_shortcuts(locations)[:select].value == "F5"
end

@testset "appearance: the font size is stored for the default, and the scale follows it" begin
    @test AP.font_scale(AP.FONT_SIZE_NOMINAL) == 1.0
    @test AP.font_scale(26) == 2.0
    @test AP.load_appearance(ap_locations(ap_root())).font_size.value == AP.FONT_SIZE_NOMINAL

    root = ap_root()
    file = ap_global(root)
    state = AP.apply_appearance(ap_locations(root); maximise = false, maximise_local = false, width = "90",
        height = "25", size_local = false, default_tab = "separate", default_tab_local = false, font_size = " 16 ")
    @test state.font_size.value == 16
    @test state.font_size.source === :global
    @test TOML.parsefile(file)["appearance"]["font_size"] == 16

    # The global file holds 16, so 13 is a change there and is written, as for the other settings.
    state = AP.apply_appearance(ap_locations(root); maximise = false, maximise_local = false, width = "90",
        height = "25", size_local = false, default_tab = "separate", default_tab_local = false, font_size = "13")
    @test state.font_size.value == AP.FONT_SIZE_NOMINAL
    @test state.font_size.source === :global
    @test TOML.parsefile(file)["appearance"]["font_size"] == 13

    # A file without the setting gives the built-in default, and a default equal to it writes nothing.
    rm(file)
    state = AP.apply_appearance(ap_locations(root); maximise = false, maximise_local = false, width = "90",
        height = "25", size_local = false, default_tab = "separate", default_tab_local = false, font_size = "13")
    @test state.font_size.source === :default
    @test !haskey(TOML.parsefile(file)["appearance"], "font_size")
end

@testset "appearance: a font size left unset, or stored for the project, is kept by the other settings" begin
    root = ap_root()
    project = ap_project(joinpath(root, "project"))
    locations = ap_locations(root; project)
    AP.apply_appearance(locations; maximise = true, maximise_local = false, width = "123", height = "33",
        size_local = false, default_tab = "separate", default_tab_local = false, font_size = "16")
    before = read(ap_global(root), String)
    state = AP.apply_appearance(locations; maximise = true, maximise_local = false, width = "123", height = "33",
        size_local = false, default_tab = "separate", default_tab_local = false)
    @test state.font_size.value == 16
    @test read(ap_global(root), String) == before

    state = AP.apply_appearance(locations; maximise = true, maximise_local = false, width = "123", height = "33",
        size_local = false, default_tab = "separate", default_tab_local = false, font_size = "20",
        font_size_local = true)
    @test state.font_size.value == 20
    @test state.font_size.source === :local
    @test state.font_size.inherited == 16
    local_file = joinpath(root, "project", "LocalPreferences.toml")
    @test TOML.parsefile(local_file)["MPIEnsemble"]["appearance_font_size"] == 20
end

@testset "appearance: an out-of-range font size is refused with nothing stored" begin
    root = ap_root()
    file = ap_global(root)
    for text in ("7", "33", "abc", "", "13.5")
        err = ap_thrown(() -> AP.apply_appearance(ap_locations(root); maximise = false, maximise_local = false,
            width = "90", height = "25", size_local = false, default_tab = "separate", default_tab_local = false,
            font_size = text))
        @test err isa ArgumentError
        @test startswith(err.msg, "Default font size must be a whole number of pixels from 8 to 32")
        @test !ispath(file)
    end
end

@testset "appearance: a stored font size outside the range is an error that names the key" begin
    root = ap_root()
    file = ap_global(root)
    ap_write(file, "[appearance]\nfont_size = 40\n")
    err = ap_thrown(() -> AP.load_appearance(ap_locations(root)))
    @test err isa AP.SettingsError
    @test occursin("key appearance.font_size must be a whole number of pixels from 8 to 32; got 40", err.msg)
end
