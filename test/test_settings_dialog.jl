# The Shortcuts dialog's results, as the window handles them (Gui.jl): the properties that the dialog reads, and the
# results of its open and OK calls. The dialog itself is QML and is not run here. Every settings file and project is in
# a temporary directory.

# Loading QML creates a QGuiApplication, which needs a Qt platform plugin; the offscreen one needs no display.
withenv("QT_QPA_PLATFORM" => "offscreen") do
    MPIEnsemble.gui_function(:run_single_repl)
end
const SD_GUI = Base.invokelatest(getfield, MPIEnsemble, :Gui)

# Locations with the global file in a new temporary root, and a local project in the root's `project` directory when
# `with_project`. Returns the locations and the root.
function sd_locations(; with_project::Bool = true)
    root = mktempdir()
    @assert Base.current_project(root) === nothing
    project_dir = joinpath(root, "project")
    mkpath(project_dir)
    file = joinpath(project_dir, "Project.toml")
    write(file, "name = \"Analysis\"\nuuid = \"7b2e4d61-1f3a-4e8c-8b20-9c5d6e7f8a21\"\n")
    chosen = with_project ? MPIEnsemble.Settings.LocalProject(file, "found upwards from the current directory") :
        MPIEnsemble.Settings.LocalProject(nothing, "no project was found in the current directory or above it")
    global_file = joinpath(root, "config", "mpiensemble.toml")
    return MPIEnsemble.Settings.Locations(global_file = global_file, project = chosen), root
end

# The rows that the Shortcuts dialog sends: one line for each action, as its name, text and box, separated by tabs.
# The four pane actions are given, and each window action is at its default and not stored for this project.
function sd_drafts(select, zoom, reset; reset_layout = "F4", local_flags = (false, false, false, false))
    drafts = Dict{Symbol, Tuple{String, Bool}}(:select => (select, local_flags[1]), :zoom => (zoom, local_flags[2]),
        :reset => (reset, local_flags[3]), :reset_layout => (reset_layout, get(local_flags, 4, false)))
    for a in MPIEnsemble.Settings.WINDOW_ACTIONS
        drafts[a] = (MPIEnsemble.Settings.DEFAULTS[a], false)
    end
    return join(["$a\t$text\t$(stored ? "true" : "false")" for (a, (text, stored)) in drafts], "\n")
end

# The exception that `f` throws, or `nothing` if it returns.
function sd_thrown(f)
    try
        f()
    catch err
        return err
    end
    return nothing
end

@testset "shortcuts dialog: with no settings files the window shows the built-in defaults" begin
    locations, root = sd_locations()
    win = SD_GUI.WindowState("", nothing, nothing; locations)
    @test win.props["shortcutSelect"] == "F1"
    @test win.props["shortcutZoom"] == "F2"
    @test win.props["shortcutResetView"] == "F3"
    @test win.props["shortcutResetLayout"] == "F4"
    @test win.props["shortcutResetLayoutSource"] == "built-in default"
    @test win.props["shortcutSelectSource"] == "built-in default"
    @test win.props["shortcutSelectLocal"] == false
    @test win.props["localAvailable"] == true
    @test win.props["localFile"] == joinpath(root, "project", "LocalPreferences.toml")
    @test win.props["localRule"] == "found upwards from the current directory"
    @test SD_GUI.shortcut_dialog_open!(win) == ""
    @test win.props["shortcutZoomSource"] == "built-in default"
    @test !ispath(joinpath(root, "config"))
end

@testset "shortcuts dialog: OK stores the global value, which the dialog then shows from the global file" begin
    locations, root = sd_locations()
    win = SD_GUI.WindowState("", nothing, nothing; locations)
    @test SD_GUI.shortcut_dialog_apply!(win, sd_drafts("F5", "F2", "F3")) == ""
    @test win.props["shortcutSelect"] == "F5"
    @test win.props["shortcutSelectSource"] == "global file"
    @test win.props["shortcutSelectInherited"] == "F5"
    @test SD_GUI.shortcut_dialog_open!(win) == ""
    @test win.props["shortcutSelect"] == "F5"
end

@testset "shortcuts dialog: a ticked box stores this project's value, which overrides the global one" begin
    locations, root = sd_locations()
    win = SD_GUI.WindowState("", nothing, nothing; locations)
    @test SD_GUI.shortcut_dialog_apply!(win, sd_drafts("F5", "F6", "F3"; local_flags = (false, true, false))) == ""
    @test win.props["shortcutZoom"] == "F6"
    @test win.props["shortcutZoomSource"] == "this project"
    @test win.props["shortcutZoomLocal"] == true
    @test win.props["shortcutZoomInherited"] == "F2"
    @test win.props["shortcutSelect"] == "F5"
    @test win.props["shortcutSelectSource"] == "global file"
    @test SD_GUI.shortcut_dialog_open!(win) == ""
    @test win.props["shortcutZoomLocal"] == true
end

@testset "shortcuts dialog: the hyphen form and the canonical form are shown in canonical form" begin
    locations, root = sd_locations()
    win = SD_GUI.WindowState("", nothing, nothing; locations)
    @test SD_GUI.shortcut_dialog_apply!(win, sd_drafts("ctrl-meta-b", "F2", "F3")) == ""
    @test win.props["shortcutSelect"] == "Ctrl+Meta+B"
    @test TOML.parsefile(locations.global_file)["shortcuts"] == Dict("select" => "Ctrl+Meta+B")
end

@testset "shortcuts dialog: an invalid text or a duplicate shows an error, writes nothing, and the dialog stays open" begin
    locations, root = sd_locations()
    win = SD_GUI.WindowState("", nothing, nothing; locations)
    err = SD_GUI.shortcut_dialog_apply!(win, sd_drafts("Ctrl-Ctrl-a", "F2", "F3"))
    @test err == "Select: Ctrl is given twice in \"Ctrl-Ctrl-a\""
    err = SD_GUI.shortcut_dialog_apply!(win, sd_drafts("F13", "F2", "F3"))
    @test occursin("Select: ", err)
    @test occursin("\"F13\" is not a key", err)
    err = SD_GUI.shortcut_dialog_apply!(win, sd_drafts("F2", "F2", "F3"))
    @test err == "Select and Zoom both use F2; each action needs its own shortcut"
    @test err == SD_GUI.shortcut_dialog_apply!(win, sd_drafts("F2", "f2", "F3"))
    @test win.props["shortcutSelect"] == "F1"
    @test !ispath(locations.global_file)
end

@testset "shortcuts dialog: a local value is refused when there is no local project" begin
    locations, root = sd_locations(with_project = false)
    win = SD_GUI.WindowState("", nothing, nothing; locations)
    @test win.props["localAvailable"] == false
    @test occursin("there is no project for local settings", win.props["localReason"])
    @test win.props["localFile"] == ""
    err = SD_GUI.shortcut_dialog_apply!(win, sd_drafts("F9", "F2", "F3"; local_flags = (true, false, false)))
    @test occursin("cannot be stored for this project", err)
    @test !ispath(joinpath(root, "LocalPreferences.toml"))
end

@testset "shortcuts dialog: a malformed global file is an error shown when the dialog opens, and nothing is replaced" begin
    locations, root = sd_locations()
    mkpath(dirname(locations.global_file))
    write(locations.global_file, "[shortcuts\n")
    win = SD_GUI.WindowState("", nothing, nothing; locations)
    err = SD_GUI.shortcut_dialog_open!(win)
    @test occursin(locations.global_file, err)
    @test occursin("not valid TOML", err)
    @test win.props["shortcutSelect"] == "F1"
    @test read(locations.global_file, String) == "[shortcuts\n"
    err = sd_thrown(() -> SD_GUI.reload_shortcuts!(win))
    @test err isa MPIEnsemble.Settings.SettingsError
end

@testset "shortcuts dialog: Reset drops the local value, which the global file or the default then gives" begin
    locations, root = sd_locations()
    mkpath(dirname(locations.global_file))
    write(locations.global_file, "[shortcuts]\nselect = \"F5\"\n")
    win = SD_GUI.WindowState("", nothing, nothing; locations)
    SD_GUI.shortcut_dialog_apply!(win, sd_drafts("F7", "F6", "F3"; local_flags = (true, true, false)))
    @test win.props["shortcutSelect"] == "F7"
    @test win.props["shortcutSelectInherited"] == "F5"
    # The dialog's Reset: the box is unticked and the field shows the inherited value, then OK stores it.
    @test SD_GUI.shortcut_dialog_apply!(win, sd_drafts("F5", "F6", "F3"; local_flags = (false, true, false))) == ""
    @test win.props["shortcutSelect"] == "F5"
    @test win.props["shortcutSelectSource"] == "global file"
    @test win.props["shortcutSelectLocal"] == false
    @test win.props["shortcutZoomLocal"] == true
    @test TOML.parsefile(locations.global_file)["shortcuts"] == Dict("select" => "F5")
    @test TOML.parsefile(joinpath(root, "project", "LocalPreferences.toml"))["MPIEnsemble"] ==
        Dict("shortcut_zoom" => "F6")
end

@testset "shortcuts dialog: a captured key press gives the shortcut, an ignored press, a cancel, or an error" begin
    @test SD_GUI.capture_key_result(0x01000030 + 8, 0) == "shortcut:F9"
    @test SD_GUI.capture_key_result(0x42, 0x04000000 | 0x10000000) == "shortcut:Ctrl+Meta+B"
    @test SD_GUI.capture_key_result(0x01000020, 0) == "ignore"
    @test SD_GUI.capture_key_result(0x01000000, 0) == "cancel"
    @test SD_GUI.capture_key_result(0x01000001, 0) == "error:\"Tab\" is not a key in \"Tab\"; use F1 to F12, a letter or a digit"
end

@testset "appearance dialog: with no settings files the window has the built-in size and maximises" begin
    locations, root = sd_locations()
    win = SD_GUI.WindowState("", nothing, nothing; locations)
    @test win.props["maximiseWindow"] == true
    @test win.props["maximiseSource"] == "built-in default"
    @test win.props["maximiseLocal"] == false
    @test win.props["windowWidth"] == 123
    @test win.props["windowHeight"] == 33
    @test win.props["sizeSource"] == "built-in default"
    @test SD_GUI.appearance_dialog_open!(win) == ""
    @test !ispath(joinpath(root, "config"))
end

@testset "appearance dialog: OK stores the global size, and an invalid size is refused with nothing stored" begin
    locations, root = sd_locations()
    win = SD_GUI.WindowState("", nothing, nothing; locations)
    @test SD_GUI.appearance_dialog_apply!(win, false, false, "100", "30", false, "separate", false, "13", false,
        "13") == ""
    @test win.props["maximiseWindow"] == false
    @test win.props["windowWidth"] == 100
    @test win.props["windowHeight"] == 30
    @test win.props["sizeSource"] == "global file"
    @test SD_GUI.appearance_dialog_apply!(win, false, false, "0", "30", false, "separate", false, "13", false,
        "13") ==
          "Default window width must be a whole number of characters, at least 1; got \"0\""
    @test win.props["windowWidth"] == 100
    @test SD_GUI.appearance_dialog_open!(win) == ""
    @test win.props["windowWidth"] == 100
end

@testset "appearance dialog: a ticked box stores this project's size, which the window then shows" begin
    locations, root = sd_locations()
    win = SD_GUI.WindowState("", nothing, nothing; locations)
    @test SD_GUI.appearance_dialog_apply!(win, true, false, "90", "20", true, "separate", false, "13", false,
        "13") == ""
    @test win.props["sizeLocal"] == true
    @test win.props["sizeSource"] == "this project"
    @test win.props["windowWidth"] == 90
    @test win.props["windowHeight"] == 20
end

@testset "appearance dialog: the window font size applies at once and is not stored" begin
    locations, root = sd_locations()
    win = SD_GUI.WindowState("", nothing, nothing; locations)
    SD_GUI.set_font_size!(win, win.appearance.font_size.value)
    @test win.props["fontSize"] == 13
    @test win.props["fontScale"] == 1.0
    @test SD_GUI.appearance_dialog_apply!(win, false, false, "123", "33", false, "separate", false, "16", false,
        "20") == ""
    @test win.props["fontSize"] == 20
    @test win.props["fontScale"] == 20 / 13
    @test win.props["defaultFontSize"] == 16
    @test win.props["defaultFontSizeSource"] == "global file"
    # The default is stored, and the window's font size is not: opening the dialog again keeps the window's size.
    @test SD_GUI.appearance_dialog_open!(win) == ""
    @test win.props["fontSize"] == 20
    @test win.props["defaultFontSize"] == 16
    @test SD_GUI.appearance_dialog_apply!(win, false, false, "123", "33", false, "separate", false, "16", false,
        "40") == "Font size of this window must be a whole number of pixels from 8 to 32; got \"40\""
    @test win.props["fontSize"] == 20
    @test SD_GUI.appearance_dialog_apply!(win, false, false, "123", "33", false, "separate", false, "50", false,
        "20") == "Default font size must be a whole number of pixels from 8 to 32; got \"50\""
    @test win.props["defaultFontSize"] == 16
end

@testset "appearance dialog: the built-in defaults that its Reset buttons fill in" begin
    locations, root = sd_locations()
    win = SD_GUI.WindowState("", nothing, nothing; locations)
    @test win.props["builtinWidth"] == 123
    @test win.props["builtinHeight"] == 33
    @test win.props["builtinFontSize"] == 13
    SD_GUI.appearance_dialog_apply!(win, false, false, "90", "20", false, "separate", false, "16", false, "20")
    @test win.props["builtinWidth"] == 123
    @test win.props["builtinFontSize"] == 13
end

@testset "shortcuts dialog: the rows it sends must name every action once" begin
    rows = sd_drafts("F5", "F2", "F3")
    @test SD_GUI.shortcut_drafts(rows)[:select] == ("F5", false)
    @test length(SD_GUI.shortcut_drafts(rows)) == length(MPIEnsemble.Settings.ACTIONS)
    @test_throws ArgumentError SD_GUI.shortcut_drafts(join(split(rows, '\n')[2:end], '\n'))
    @test_throws ArgumentError SD_GUI.shortcut_drafts(rows * "\nselect\tF9\ttrue")
    @test_throws ArgumentError SD_GUI.shortcut_drafts(replace(rows, "select\t" => "bogus\t"))
end
