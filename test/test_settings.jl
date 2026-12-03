# Shortcut settings: the shortcut syntax, the global settings file, the local file LocalPreferences.toml, and the
# choice of the local project. Every file and directory is in a temporary directory, so the real config directory and
# the real projects are never read or written.

const ST = MPIEnsemble.Settings

const ST_PACKAGE_UUID = "842cab18-bf0f-4590-b351-c56cac5de6ce"

# The exception that `f` throws, or `nothing` if it returns.
function st_thrown(f)
    try
        f()
    catch err
        return err
    end
    return nothing
end

# A new temporary root, which must have no Project.toml above it, so that nothing is found by the search for a
# project. Returns the root.
function st_root()
    root = mktempdir()
    @assert Base.current_project(root) === nothing "the temporary root $root is inside a project"
    return root
end

# A directory with a Project.toml, which is returned as its path.
function st_project(dir::AbstractString)
    mkpath(dir)
    file = joinpath(dir, "Project.toml")
    open(file, "w") do io
        println(io, "name = \"Analysis\"")
        println(io, "uuid = \"7b2e4d61-1f3a-4e8c-8b20-9c5d6e7f8a21\"")
    end
    return file
end

st_global(root) = joinpath(root, "config", "mpiensemble.toml")

st_none() = ST.LocalProject(nothing, "test: no project")

# Locations with the global file in `root`, and the local project `project` (a Project.toml path, or nothing).
function st_locations(root; project = nothing)
    chosen = project === nothing ? st_none() : ST.LocalProject(project, "test: explicit")
    return ST.Locations(global_file = st_global(root), project = chosen)
end

# The values of the pane actions, which the tests below give in full.
st_values(states) = Dict(a => st.value for (a, st) in states if a in ST.PANE_ACTIONS)

# The drafts that the dialog sends for every action: the four pane actions as given, and each window action at its default
# and not stored for this project.
st_drafts(select, zoom, reset; reset_layout = "F4", local_flags = (false, false, false, false)) = merge(Dict(
    :select => (select, local_flags[1]), :zoom => (zoom, local_flags[2]), :reset => (reset, local_flags[3]),
    :reset_layout => (reset_layout, get(local_flags, 4, false))),
    Dict(a => (ST.DEFAULTS[a], false) for a in ST.WINDOW_ACTIONS))

@testset "settings: the built-in defaults are F1 to F4, and no file is created" begin
    root = st_root()
    states = ST.load_shortcuts(st_locations(root))
    @test st_values(states) == Dict(:select => "F1", :zoom => "F2", :reset => "F3", :reset_layout => "F4")
    @test all(st.source === :default for st in values(states))
    @test all(st.inherited == st.value for st in values(states))
    @test ST.source_label(:default) == "built-in default"
    @test ST.source_label(:global) == "global file"
    @test ST.source_label(:local) == "this project"
    @test !ispath(joinpath(root, "config"))
    @test ST.default_shortcuts()[:zoom].value == "F2"
end

@testset "settings: the default global file is in the first depot" begin
    @test ST.default_global_file() == joinpath(first(DEPOT_PATH), "config", "mpiensemble.toml")
end

@testset "settings: the package UUID is the one in Project.toml" begin
    project = TOML.parsefile(joinpath(pkgdir(MPIEnsemble), "Project.toml"))
    @test project["uuid"] == ST_PACKAGE_UUID
end

@testset "settings: a shortcut is canonical, and each rule of a shortcut is checked" begin
    @test ST.parse_shortcut("F1") == "F1"
    @test ST.parse_shortcut("f5") == "F5"
    @test ST.parse_shortcut(" F12 ") == "F12"
    @test ST.parse_shortcut("ctrl+shift+s") == "Ctrl+Shift+S"
    @test ST.parse_shortcut("Shift+Ctrl+S") == "Ctrl+Shift+S"
    @test ST.parse_shortcut("Meta+Alt+Z") == "Alt+Meta+Z"
    @test ST.parse_shortcut("Alt+9") == "Alt+9"
    @test_throws "the shortcut is empty" ST.parse_shortcut("")
    @test_throws "contains a space" ST.parse_shortcut("Ctrl + S")
    @test_throws "is not a modifier" ST.parse_shortcut("Super+S")
    @test_throws "has an empty part before its key" ST.parse_shortcut("+S")
    @test_throws "ends with a modifier" ST.parse_shortcut("Ctrl")
    @test_throws "\"Escape\" is not a key" ST.parse_shortcut("Ctrl+Escape")
    @test_throws "\"F13\" is not a key" ST.parse_shortcut("F13")
    @test_throws "\"F0\" is not a key" ST.parse_shortcut("F0")
    @test_throws "\"Ö\" is not a key" ST.parse_shortcut("Ctrl+Ö")
end

@testset "settings: a shortcut with a hyphen separator, and the Control alias" begin
    @test ST.parse_shortcut("ctrl-a") == "Ctrl+A"
    @test ST.parse_shortcut("Ctrl-Meta-b") == "Ctrl+Meta+B"
    @test ST.parse_shortcut("Ctrl-Alt+Shift-Meta+F5") == "Ctrl+Alt+Shift+Meta+F5"
    @test ST.parse_shortcut("Control-a") == "Ctrl+A"
    @test ST.parse_shortcut("F2") == "F2"
end

# A shortcut with alternating separators, `-` then `+`, and so on.
function st_mixed(parts)
    text = parts[1]
    for (i, part) in enumerate(parts[2:end])
        text *= (isodd(i) ? "-" : "+") * part
    end
    return text
end

@testset "settings: every subset of the four modifiers gives the canonical form, with any separator and case" begin
    keys = ("F5", "b", "7", "F12")
    for mask in 0:15
        subset = [ST.MODIFIERS[i] for i in 1:4 if (mask >> (i - 1)) & 1 == 1]
        key = keys[mask % 4 + 1]
        canonical = join(vcat(subset, [uppercase(key)]), "+")
        # The modifiers in reverse order, in lower case, with each separator, and with the two mixed.
        reversed = vcat(reverse([lowercase(m) for m in subset]), [lowercase(key)])
        original = vcat(subset, [key])
        for text in (join(reversed, "+"), join(reversed, "-"), join(original, "-"),
                join(original, "+"), st_mixed(reversed), st_mixed(original))
            @test ST.parse_shortcut(text) == canonical
        end
        @test ST.parse_shortcut(canonical) == canonical
    end
end

@testset "settings: a repeated modifier and a missing key are errors that say so" begin
    @test_throws "Ctrl is given twice" ST.parse_shortcut("Ctrl-Ctrl-a")
    @test_throws "Ctrl is given twice" ST.parse_shortcut("Ctrl-Control-a")
    @test_throws "Shift is given twice" ST.parse_shortcut("Shift+Meta+shift+a")
    @test_throws "has no key after its modifiers" ST.parse_shortcut("Ctrl-")
    @test_throws "has no key after its modifiers" ST.parse_shortcut("Ctrl+Alt+")
    @test_throws "has an empty part before its key" ST.parse_shortcut("Ctrl--a")
end

@testset "settings: the same shortcut written two ways is a duplicate" begin
    dir = st_root()
    err = st_thrown(() -> ST.apply_shortcuts(st_locations(dir), st_drafts("ctrl-a", "Ctrl+A", "F3")))
    @test err isa ArgumentError
    @test err.msg == "Select and Zoom both use Ctrl+A; each action needs its own shortcut"
    @test !ispath(st_global(dir))
end

@testset "settings: the global file gives the shortcuts that it sets" begin
    root = st_root()
    mkpath(dirname(st_global(root)))
    write(st_global(root), "[shortcuts]\nselect = \"F5\"\n")
    states = ST.load_shortcuts(st_locations(root))
    @test states[:select].value == "F5"
    @test states[:select].source === :global
    @test states[:select].local_value === nothing
    @test states[:select].inherited == "F5"
    @test states[:zoom].value == "F2"
    @test states[:zoom].source === :default
end

@testset "settings: a local value overrides the global value, and the global value is still inherited" begin
    root = st_root()
    project = st_project(joinpath(root, "project"))
    mkpath(dirname(st_global(root)))
    write(st_global(root), "[shortcuts]\nselect = \"F5\"\nzoom = \"F6\"\n")
    write(joinpath(root, "project", "LocalPreferences.toml"), "[MPIEnsemble]\nshortcut_select = \"F7\"\n")
    states = ST.load_shortcuts(st_locations(root; project))
    @test states[:select].value == "F7"
    @test states[:select].source === :local
    @test states[:select].local_value == "F7"
    @test states[:select].inherited == "F5"
    @test states[:zoom].value == "F6"
    @test states[:zoom].source === :global
    @test states[:reset].source === :default
end

@testset "settings: each setting takes the first layer that has it" begin
    root = st_root()
    project = st_project(joinpath(root, "project"))
    mkpath(dirname(st_global(root)))
    write(st_global(root), "[shortcuts]\nzoom = \"Alt-Z\"\nreset = \"Ctrl-T\"\n")
    write(joinpath(root, "project", "LocalPreferences.toml"), "[MPIEnsemble]\nshortcut_zoom = \"Shift-F6\"\n")
    states = ST.load_shortcuts(st_locations(root; project))
    @test st_values(states) == Dict(:select => "F1", :zoom => "Shift+F6", :reset => "Ctrl+T", :reset_layout => "F4")
    @test [states[a].source for a in (:select, :zoom, :reset)] == [:default, :local, :global]
end

@testset "settings: an unknown key in the global shortcuts table is an error that names the key" begin
    root = st_root()
    mkpath(dirname(st_global(root)))
    write(st_global(root), "[shortcuts]\nselct = \"F5\"\n")
    err = st_thrown(() -> ST.load_shortcuts(st_locations(root)))
    @test err isa ST.SettingsError
    @test err.msg == "$(st_global(root)): key shortcuts.selct is not a shortcut; valid keys: select, zoom, reset, reset_layout, separate, combined, add_group, save_group_template, shortcuts_dialog, appearance_dialog, rearrange_mode, save_layout, primary_rank"
    @test err == st_thrown(() -> ST.apply_shortcuts(st_locations(root), st_drafts("F5", "F2", "F3")))
    @test read(st_global(root), String) == "[shortcuts]\nselct = \"F5\"\n"
end

@testset "settings: an unknown shortcut key in LocalPreferences.toml is an error that names the key" begin
    root = st_root()
    project = st_project(joinpath(root, "project"))
    file = joinpath(root, "project", "LocalPreferences.toml")
    write(file, "[MPIEnsemble]\nshortcut_bogus = \"F7\"\n")
    err = st_thrown(() -> ST.load_shortcuts(st_locations(root; project)))
    @test err isa ST.SettingsError
    @test err.msg == "$file: key MPIEnsemble.shortcut_bogus is not a shortcut setting; " *
        "valid keys: shortcut_select, shortcut_zoom, shortcut_reset, shortcut_reset_layout, shortcut_separate, " *
        "shortcut_combined, shortcut_add_group, shortcut_save_group_template, shortcut_shortcuts_dialog, " *
        "shortcut_appearance_dialog, shortcut_rearrange_mode, shortcut_save_layout, shortcut_primary_rank"
    # Other keys of the package's table are not shortcuts, so they are not an error.
    write(file, "[MPIEnsemble]\nother_pref = 1\nshortcut_zoom = \"F7\"\n")
    @test ST.load_shortcuts(st_locations(root; project))[:zoom].value == "F7"
end

@testset "settings: a malformed global file is an error that names the file" begin
    root = st_root()
    mkpath(dirname(st_global(root)))
    write(st_global(root), "[shortcuts\nselect = ")
    err = st_thrown(() -> ST.load_shortcuts(st_locations(root)))
    @test err isa ST.SettingsError
    @test occursin(st_global(root), err.msg)
    @test occursin("not valid TOML", err.msg)
end

@testset "settings: an invalid stored value is an error that names the file and key" begin
    root = st_root()
    mkpath(dirname(st_global(root)))
    write(st_global(root), "[shortcuts]\nselect = \"Ctrl+Escape\"\n")
    err = st_thrown(() -> ST.load_shortcuts(st_locations(root)))
    @test err isa ST.SettingsError
    @test occursin("$(st_global(root)): key shortcuts.select", err.msg)
    @test occursin("\"Escape\" is not a key", err.msg)

    write(st_global(root), "[shortcuts]\nzoom = 3\n")
    err = st_thrown(() -> ST.load_shortcuts(st_locations(root)))
    @test err isa ST.SettingsError
    @test occursin("shortcuts.zoom must be a string", err.msg)
end

@testset "settings: an invalid local value is an error that names the local file and key" begin
    root = st_root()
    project = st_project(joinpath(root, "project"))
    write(joinpath(root, "project", "LocalPreferences.toml"), "[MPIEnsemble]\nshortcut_reset = \"F13\"\n")
    err = st_thrown(() -> ST.load_shortcuts(st_locations(root; project)))
    @test err isa ST.SettingsError
    @test occursin("$(joinpath(root, "project", "LocalPreferences.toml")): key MPIEnsemble.shortcut_reset", err.msg)
end

@testset "settings: duplicate shortcuts are rejected, both when applied and when stored" begin
    dir = st_root()
    err = st_thrown(() -> ST.apply_shortcuts(st_locations(dir), st_drafts("F2", "f2", "F3")))
    @test err isa ArgumentError
    @test occursin("Select and Zoom both use F2", err.msg)
    @test !ispath(st_global(dir))

    mkpath(dirname(st_global(dir)))
    write(st_global(dir), "[shortcuts]\nselect = \"F3\"\n")
    err = st_thrown(() -> ST.load_shortcuts(st_locations(dir)))
    @test err isa ST.SettingsError
    @test occursin("Select and Reset view both use F3", err.msg)
end

@testset "settings: applying drafts writes only the changed global values and keeps other keys" begin
    root = st_root()
    mkpath(dirname(st_global(root)))
    write(st_global(root), "other = 1\n\n[colours]\naccent = \"blue\"\n\n[shortcuts]\n")
    states = ST.apply_shortcuts(st_locations(root), st_drafts("F5", "F2", "F3"))
    @test st_values(states) == Dict(:select => "F5", :zoom => "F2", :reset => "F3", :reset_layout => "F4")
    @test states[:select].source === :global
    @test states[:zoom].source === :default
    data = TOML.parsefile(st_global(root))
    @test data["other"] == 1
    @test data["colours"] == Dict("accent" => "blue")
    @test data["shortcuts"] == Dict("select" => "F5")
    @test !ispath(joinpath(root, "LocalPreferences.toml"))
end

@testset "settings: the global file is created with its directory, and no temporary file is left" begin
    root = st_root()
    locations = st_locations(root)
    @test !ispath(dirname(locations.global_file))
    ST.apply_shortcuts(locations, st_drafts("F5", "F2", "F3"))
    @test isfile(locations.global_file)
    @test TOML.parsefile(locations.global_file)["shortcuts"] == Dict("select" => "F5")
    @test readdir(dirname(locations.global_file)) == ["mpiensemble.toml"]
    @test filemode(locations.global_file) & 0o777 == 0o644
    chmod(locations.global_file, 0o640)
    ST.apply_shortcuts(locations, st_drafts("F5", "F2", "F3"))
    @test filemode(locations.global_file) & 0o777 == 0o640
end

@testset "settings: a malformed global file is not replaced by a write" begin
    root = st_root()
    mkpath(dirname(st_global(root)))
    write(st_global(root), "[shortcuts\n")
    err = st_thrown(() -> ST.apply_shortcuts(st_locations(root), st_drafts("F5", "F2", "F3")))
    @test err isa ST.SettingsError
    @test read(st_global(root), String) == "[shortcuts\n"
    @test readdir(dirname(st_global(root))) == ["mpiensemble.toml"]
end

@testset "settings: a local value is stored in LocalPreferences.toml, and other content is kept" begin
    root = st_root()
    project = st_project(joinpath(root, "project"))
    project_text = read(project, String)
    file = joinpath(root, "project", "LocalPreferences.toml")
    write(file, "[other]\nkey = \"kept\"\n\n[MPIEnsemble]\nother_pref = 2\n")
    states = ST.apply_shortcuts(st_locations(root; project), st_drafts("F9", "F2", "F3";
        local_flags = (true, true, false)))
    @test st_values(states) == Dict(:select => "F9", :zoom => "F2", :reset => "F3", :reset_layout => "F4")
    @test states[:select].source === :local
    # A local value equal to the inherited value is still stored: the box is a pin.
    @test states[:zoom].source === :local
    @test states[:zoom].local_value == "F2"
    @test states[:reset].source === :default
    @test read(project, String) == project_text
    prefs = TOML.parsefile(file)
    @test prefs["other"] == Dict("key" => "kept")
    @test prefs["MPIEnsemble"] == Dict("other_pref" => 2, "shortcut_select" => "F9", "shortcut_zoom" => "F2")
    @test !ispath(st_global(root))
    @test sort(readdir(joinpath(root, "project"))) == ["LocalPreferences.toml", "Project.toml"]
end

@testset "settings: a local file is created in the project's directory when there is none" begin
    root = st_root()
    project = st_project(joinpath(root, "project"))
    ST.apply_shortcuts(st_locations(root; project), st_drafts("F9", "F2", "F3"; local_flags = (true, false, false)))
    @test TOML.parsefile(joinpath(root, "project", "LocalPreferences.toml")) == Dict("MPIEnsemble" =>
        Dict("shortcut_select" => "F9"))
    @test filemode(joinpath(root, "project", "LocalPreferences.toml")) & 0o777 == 0o644
end

@testset "settings: unticking the box removes the local value, and the global value is kept" begin
    root = st_root()
    project = st_project(joinpath(root, "project"))
    ST.apply_shortcuts(st_locations(root; project), st_drafts("F9", "F2", "F3"; local_flags = (true, true, false)))
    mkpath(dirname(st_global(root)))
    write(st_global(root), "[shortcuts]\nzoom = \"F6\"\n")
    states = ST.apply_shortcuts(st_locations(root; project), st_drafts("F1", "F6", "F3"))
    @test st_values(states) == Dict(:select => "F1", :zoom => "F6", :reset => "F3", :reset_layout => "F4")
    @test states[:select].source === :default
    @test states[:zoom].source === :global
    @test !ispath(joinpath(root, "project", "LocalPreferences.toml"))
    @test TOML.parsefile(st_global(root))["shortcuts"] == Dict("zoom" => "F6")
end

@testset "settings: nothing is written when a text is invalid" begin
    root = st_root()
    project = st_project(joinpath(root, "project"))
    err = st_thrown(() -> ST.apply_shortcuts(st_locations(root; project), st_drafts("F9", "Ctrl+Q", "Escape";
        local_flags = (true, false, false))))
    @test err isa ArgumentError
    @test occursin("Reset view: ", err.msg)
    @test !ispath(joinpath(root, "project", "LocalPreferences.toml"))
    @test !ispath(st_global(root))
end

@testset "settings: a local value is refused when there is no local project" begin
    root = st_root()
    err = st_thrown(() -> ST.apply_shortcuts(st_locations(root), st_drafts("F9", "F2", "F3";
        local_flags = (true, false, false))))
    @test err isa ArgumentError
    @test err.msg == "the setting cannot be stored for this project: there is no project for local settings: " *
        "test: no project"
    @test !ispath(st_global(root))
end

# The rule for the local project. The arguments are the --project value, JULIA_PROJECT and the current directory, so
# no process state is read.
@testset "settings: the local project comes from --project, then JULIA_PROJECT, then the directory above" begin
    root = st_root()
    proj = st_project(joinpath(root, "proj"))
    other = st_project(joinpath(root, "other"))
    nested = joinpath(root, "proj", "sub", "deeper")
    mkpath(nested)
    outside = joinpath(root, "outside")
    mkpath(outside)

    # Rule 2: the project in a parent of the current directory.
    chosen = ST.select_local_project(cwd = nested)
    @test chosen.file == proj
    @test chosen.rule == "found upwards from the current directory"

    # Rule 1: --project names a directory, or a file, and it overrides the current directory.
    chosen = ST.select_local_project(flag = other, cwd = nested)
    @test chosen.file == other
    @test chosen.rule == "from --project / JULIA_PROJECT"
    chosen = ST.select_local_project(flag = proj, cwd = outside)
    @test chosen.file == proj
    @test ST.select_local_project(flag = other, cwd = outside).file == other
    @test ST.select_local_project(flag = other).file == other

    # A relative path is taken from the current directory.
    @test ST.select_local_project(flag = "../../../other", cwd = nested).file == other

    # JULIA_PROJECT is used when --project is not given, and --project takes precedence over it.
    chosen = ST.select_local_project(env_project = other, cwd = nested)
    @test chosen.file == other
    @test chosen.rule == "from --project / JULIA_PROJECT"
    @test ST.select_local_project(flag = proj, env_project = other, cwd = outside).file == proj

    # `--project` alone, or `@.`, is the project found from the current directory.
    @test ST.select_local_project(flag = "@.", cwd = nested).file == proj
    @test ST.select_local_project(flag = "@.", cwd = nested).rule == "from --project / JULIA_PROJECT"
    @test ST.select_local_project(env_project = "@.", cwd = nested).file == proj
    chosen = ST.select_local_project(flag = "@.", cwd = outside)
    @test chosen.file === nothing
    @test occursin("no project was found from $outside", chosen.rule)

    # Empty values are not set.
    @test ST.select_local_project(flag = "", env_project = "", cwd = nested).file == proj
end

@testset "settings: explicit values that name no project are reported, and do not fall back" begin
    root = st_root()
    nested = joinpath(root, "nested")
    mkpath(nested)
    mkpath(joinpath(root, "empty"))
    chosen = ST.select_local_project(flag = joinpath(root, "empty"), cwd = nested)
    @test chosen.file === nothing
    @test occursin("has no Project.toml", chosen.rule)
    chosen = ST.select_local_project(flag = joinpath(root, "missing"), cwd = nested)
    @test chosen.file === nothing
    @test occursin("does not exist", chosen.rule)
    chosen = ST.select_local_project(flag = "@v1.13", cwd = nested)
    @test chosen.file === nothing
    @test occursin("names the environment @v1.13", chosen.rule)
end

@testset "settings: with no project anywhere above the directory, local settings are unavailable" begin
    root = st_root()
    nested = joinpath(root, "a", "b")
    mkpath(nested)
    chosen = ST.select_local_project(cwd = nested)
    @test chosen.file === nothing
    @test chosen.rule == "no project was found in the current directory or above it"
    reason = ST.local_unavailable_reason(chosen)
    @test occursin("there is no project for local settings", reason)
    locations = ST.Locations(global_file = st_global(root), project = chosen)
    @test ST.load_shortcuts(locations)[:select].value == "F1"
end

@testset "settings: the shim's environment is not a local project unless the directory is inside the checkout" begin
    # The application's own environment and the MPIEnsemble checkout are the same kind of directory, with a
    # Project.toml. The shim gives no --project and no JULIA_PROJECT, so only the current directory decides.
    root = st_root()
    checkout = joinpath(root, "MPIEnsemble.jl")
    mkpath(joinpath(checkout, "src"))
    write(joinpath(checkout, "Project.toml"), "name = \"MPIEnsemble\"\nuuid = \"$ST_PACKAGE_UUID\"\n")
    work = joinpath(root, "analysis", "run")
    mkpath(work)
    @test ST.select_local_project(flag = nothing, env_project = nothing, cwd = work).file === nothing
    chosen = ST.select_local_project(flag = nothing, env_project = nothing, cwd = joinpath(checkout, "src"))
    @test chosen.file == joinpath(checkout, "Project.toml")
    @test chosen.rule == "found upwards from the current directory"
end

@testset "settings: the default locations read the process's options and environment" begin
    locations = ST.Locations()
    @test locations.project.file === nothing || isfile(locations.project.file)
    @test locations.project.rule isa String
    @test ST.project_flag() === nothing || ST.project_flag() isa String
end

# The Qt key codes and modifier bits that the capture tests use, as the Qt key events give them.
const ST_KEY_SHIFT = 0x01000020
const ST_KEY_CONTROL = 0x01000021
const ST_KEY_META = 0x01000022
const ST_KEY_ALT = 0x01000023
const ST_KEY_ALTGR = 0x01001103
const ST_KEY_ESCAPE = 0x01000000
const ST_KEY_TAB = 0x01000001
const ST_KEY_F1 = 0x01000030
const ST_MOD_SHIFT = 0x02000000
const ST_MOD_CTRL = 0x04000000
const ST_MOD_ALT = 0x08000000
const ST_MOD_META = 0x10000000
const ST_MOD_KEYPAD = 0x20000000

# The 16 subsets of the four modifiers: each as the Qt modifier bits, with the names in canonical order.
const ST_SUBSETS = let
    bits_of = (("Ctrl", ST_MOD_CTRL), ("Alt", ST_MOD_ALT), ("Shift", ST_MOD_SHIFT), ("Meta", ST_MOD_META))
    subsets = Tuple{Int, Vector{String}}[]
    for mask in 0:15
        chosen = [bits_of[i] for i in 1:4 if (mask >> (i - 1)) & 1 == 1]
        push!(subsets, (sum(bit for (_, bit) in chosen; init = 0), [name for (name, _) in chosen]))
    end
    subsets
end

@testset "settings: every letter, digit and function key with every modifier subset is captured in canonical form" begin
    for (bits, names) in ST_SUBSETS
        for c in 'A':'Z'
            # Letters: Qt gives the upper-case key for the letter, whichever modifiers are held.
            expected = join(vcat(names, [string(c)]), "+")
            @test ST.capture_shortcut(Int(c), bits) == (:shortcut, expected)
        end
        for c in '0':'9'
            @test ST.capture_shortcut(Int(c), bits) == (:shortcut, join(vcat(names, [string(c)]), "+"))
        end
        for n in 1:12
            @test ST.capture_shortcut(ST_KEY_F1 + n - 1, bits) == (:shortcut, join(vcat(names, ["F$n"]), "+"))
        end
    end
end

@testset "settings: a captured shortcut round trips through the validator" begin
    for (bits, names) in ST_SUBSETS, key in (0x41, 0x37, ST_KEY_F1 + 4)
        kind, text = ST.capture_shortcut(key, bits)
        @test kind === :shortcut
        @test ST.parse_shortcut(text) == text
    end
    # The keypad bit does not change the key, so a keypad digit gives the digit.
    @test ST.capture_shortcut(0x35, ST_MOD_KEYPAD) == (:shortcut, "5")
    @test ST.capture_shortcut(0x35, ST_MOD_KEYPAD | ST_MOD_CTRL) == (:shortcut, "Ctrl+5")
end

@testset "settings: pressing the Meta, Ctrl, Shift, Alt or AltGr key alone is ignored" begin
    for key in (ST_KEY_SHIFT, ST_KEY_CONTROL, ST_KEY_META, ST_KEY_ALT, ST_KEY_ALTGR)
        @test ST.capture_shortcut(key, 0) == (:ignore, "")
        @test ST.capture_shortcut(key, ST_MOD_CTRL) == (:ignore, "")
    end
end

@testset "settings: Escape cancels a capture" begin
    @test ST.capture_shortcut(ST_KEY_ESCAPE, 0) == (:cancel, "")
    @test ST.capture_shortcut(ST_KEY_ESCAPE, ST_MOD_CTRL) == (:cancel, "")
end

@testset "settings: a Shift-digit press from a US keyboard gives the digit" begin
    @test ST.capture_shortcut(0x21, ST_MOD_SHIFT) == (:shortcut, "Shift+1")
    @test ST.capture_shortcut(0x40, ST_MOD_SHIFT | ST_MOD_CTRL) == (:shortcut, "Ctrl+Shift+2")
    @test ST.capture_shortcut(0x29, ST_MOD_SHIFT) == (:shortcut, "Shift+0")
    # Without Shift the same code is not a digit, so it is not captured.
    @test_throws "is not a key" ST.capture_shortcut(0x21, 0)
end

@testset "settings: a key outside the grammar gives the error that typing its name gives" begin
    @test_throws "\"Tab\" is not a key in \"Tab\"; use F1 to F12, a letter or a digit" ST.capture_shortcut(ST_KEY_TAB, 0)
    @test_throws "\"Tab\" is not a key in \"Tab\"" ST.capture_shortcut(ST_KEY_TAB, ST_MOD_CTRL)
    @test_throws "\"Space\" is not a key in \"Space\"" ST.capture_shortcut(0x20, 0)
    @test_throws "\"Key2D\" is not a key in \"Key2D\"" ST.capture_shortcut(0x2d, 0)
    @test_throws "\"F13\" is not a key in \"F13\"" ST.capture_shortcut(ST_KEY_F1 + 12, 0)
    @test_throws "\"Return\" is not a key in \"Return\"" ST.capture_shortcut(0x01000004, ST_MOD_META)
    # The error is the one from the validator, so the text is identical to the typed form.
    err = st_thrown(() -> ST.capture_shortcut(ST_KEY_TAB, 0))
    @test err.msg == st_thrown(() -> ST.parse_shortcut("Tab")).msg
end

@testset "settings: a key press matches the action whose shortcut it is" begin
    states = ST.default_shortcuts()
    @test ST.shortcut_action(ST_KEY_F1, 0, states) === :select
    @test ST.shortcut_action(ST_KEY_F1 + 1, 0, states) === :zoom
    @test ST.shortcut_action(ST_KEY_F1 + 2, 0, states) === :reset
    # Modifiers change the key press, so it matches nothing unless a shortcut has them.
    @test ST.shortcut_action(ST_KEY_F1, ST_MOD_SHIFT, states) === nothing
    @test ST.shortcut_action(ST_KEY_F1, ST_MOD_CTRL, states) === nothing
    @test ST.shortcut_action(ST_KEY_F1 + 4, 0, states) === nothing
    # A modifier pressed alone, Escape, Enter and a key that is not a shortcut key match nothing.
    @test ST.shortcut_action(ST_KEY_SHIFT, ST_MOD_SHIFT, states) === nothing
    @test ST.shortcut_action(ST_KEY_ESCAPE, 0, states) === nothing
    @test ST.shortcut_action(0x01000004, 0, states) === nothing
    @test ST.shortcut_action(0x01000003, 0, states) === nothing
end

@testset "settings: a stored shortcut with modifiers matches only that key press" begin
    root = st_root()
    global_file = st_global(root)
    mkpath(dirname(global_file))
    write(global_file, "[shortcuts]\nselect = \"Ctrl+Shift+K\"\n")
    states = ST.load_shortcuts(st_locations(root))
    @test ST.shortcut_action(0x4b, ST_MOD_CTRL | ST_MOD_SHIFT, states) === :select
    @test ST.shortcut_action(0x4b, ST_MOD_CTRL, states) === nothing
    @test ST.shortcut_action(ST_KEY_F1, 0, states) === nothing
    @test ST.shortcut_action(ST_KEY_F1 + 1, 0, states) === :zoom
end

@testset "settings: Shift+digit matches a digit shortcut as the Shift key press gives it" begin
    root = st_root()
    global_file = st_global(root)
    mkpath(dirname(global_file))
    write(global_file, "[shortcuts]\nzoom = \"Shift+1\"\n")
    states = ST.load_shortcuts(st_locations(root))
    @test ST.shortcut_action(0x21, ST_MOD_SHIFT, states) === :zoom
    @test ST.shortcut_action(0x31, ST_MOD_SHIFT, states) === :zoom
    @test ST.shortcut_action(0x31, 0, states) === nothing
end
