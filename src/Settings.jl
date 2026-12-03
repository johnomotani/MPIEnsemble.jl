"""
    Settings

Keyboard shortcuts, appearance settings and rank group templates of the window, and the files that store them. There are
two layers. The
global layer is the TOML file `mpiensemble.toml` in the config directory of the first depot, which applies to every
instance of MPIEnsemble. The local layer is the file `LocalPreferences.toml` in the directory of the local project (see
`select_local_project`), in its `[MPIEnsemble]` table. A local value overrides the global one. A setting's value is the
local value if there is one, else the global value, else the built-in default.

The functions here take the file locations as arguments (see `Locations`), so that they can be tested with temporary
files. Nothing here depends on the window.
"""
module Settings

import TOML
import ..KeyMap: KEY_ESCAPE, KEY_F1, KEY_TAB, KEY_BACKTAB, KEY_BACKSPACE, KEY_RETURN, KEY_ENTER, KEY_INSERT,
    KEY_DELETE, KEY_HOME, KEY_END, KEY_LEFT, KEY_UP, KEY_RIGHT, KEY_DOWN, KEY_PAGEUP, KEY_PAGEDOWN, KEY_NUMLOCK,
    KEY_SCROLLLOCK, MOD_SHIFT, MOD_CTRL, MOD_ALT, MOD_META, MODIFIER_KEYS

export capture_shortcut, shortcut_action, Locations, LocalProject, ShortcutState, SettingsError, default_global_file,
    select_local_project, project_flag, parse_shortcut, load_shortcuts, apply_shortcuts, local_unavailable_reason,
    local_preferences_file, source_label, default_shortcuts, SettingState, AppearanceState, WindowSize,
    default_appearance, load_appearance, apply_appearance, parse_default_tab, parse_font_size_text, font_scale,
    FONT_SIZE_NOMINAL, GroupTemplateState, load_group_templates,
    save_group_template, delete_group_template, LayoutTemplateState, load_layout_templates, save_layout_template,
    delete_layout_template

# The name of the package. Its table in LocalPreferences.toml is `[MPIEnsemble]`.
const PACKAGE_NAME = "MPIEnsemble"

# The actions that have a shortcut, in the order that the dialog lists them. The pane actions act on the focused MPI pane
# (see `shortcut_action`); the window actions are menu items, whose shortcut is the menu item's own (see `Main.qml`).
const PANE_ACTIONS = (:select, :zoom, :reset, :reset_layout)
const WINDOW_ACTIONS = (:separate, :combined, :add_group, :save_group_template, :shortcuts_dialog, :appearance_dialog,
    :rearrange_mode, :save_layout, :primary_rank)
const ACTIONS = (PANE_ACTIONS..., WINDOW_ACTIONS...)
const LABELS = Dict(:select => "Select", :zoom => "Zoom", :reset => "Reset view", :reset_layout => "Reset layout",
    :separate => "Separate panes mode", :combined => "Combined output mode", :add_group => "Add group pane",
    :save_group_template => "Save group template", :shortcuts_dialog => "Shortcuts dialog",
    :appearance_dialog => "Appearance dialog", :rearrange_mode => "Rearrange panes",
    :save_layout => "Save layout template", :primary_rank => "Primary rank")
const DEFAULTS = Dict(:select => "F1", :zoom => "F2", :reset => "F3", :reset_layout => "F4",
    :separate => "Ctrl+1", :combined => "Ctrl+2", :add_group => "Ctrl+G", :save_group_template => "Ctrl+Shift+G",
    :shortcuts_dialog => "Ctrl+Shift+S", :appearance_dialog => "Ctrl+Shift+A", :rearrange_mode => "Ctrl+R",
    :save_layout => "Ctrl+Shift+L", :primary_rank => "Ctrl+Shift+P")

const GLOBAL_FILE_NAME = "mpiensemble.toml"
const GLOBAL_TABLE = "shortcuts"
const LOCAL_FILE_NAME = "LocalPreferences.toml"
const LOCAL_KEY_PREFIX = "shortcut_"

# The appearance settings. Their stored keys are these in the global table `[appearance]`, and with the local prefix
# in the package's table of LocalPreferences.toml. The window size is stored as a width and a height, which are
# always stored together at each layer.
const APPEARANCE_GLOBAL_TABLE = "appearance"
const APPEARANCE_LOCAL_PREFIX = "appearance_"
const APPEARANCE_GLOBAL_KEYS = (maximise = "maximise_window", width = "window_width", height = "window_height",
    default_tab = "default_tab", font_size = "font_size")
const APPEARANCE_LOCAL_KEYS = (maximise = APPEARANCE_LOCAL_PREFIX * "maximise_window",
    width = APPEARANCE_LOCAL_PREFIX * "window_width", height = APPEARANCE_LOCAL_PREFIX * "window_height",
    default_tab = APPEARANCE_LOCAL_PREFIX * "default_tab", font_size = APPEARANCE_LOCAL_PREFIX * "font_size")

# The built-in defaults. The size is in characters of the terminal font of the panes: 123 by 33 is about 960 by 600
# pixels with that font (see `Main.qml`).
const APPEARANCE_DEFAULT_MAXIMISE = true
const APPEARANCE_DEFAULT_SIZE = (width = 123, height = 33)

# The mode that a new MPI tab starts in, as a string: "separate" (the built-in default), "combined", "group:NAME" for the
# group template NAME, or "layout:NAME" for the layout template NAME. See `parse_default_tab`.
const APPEARANCE_DEFAULT_TAB = "separate"

# The font size is the pixel size of the monospace font of the panes, which is the base of every font size in the
# window. The QML files write their sizes for `FONT_SIZE_NOMINAL` and scale them by `font_scale`. The stored font size
# is a whole number in `FONT_SIZE_RANGE`.
const FONT_SIZE_NOMINAL = 13
const FONT_SIZE_RANGE = 8:32
const APPEARANCE_DEFAULT_FONT_SIZE = FONT_SIZE_NOMINAL

# The group templates. The global file holds them in the table `group_templates`, and the local file in the key
# `group_templates` of the package's table. Each template is a key with its rank group specifications as an array of
# strings. A template stored locally overrides a global template of the same name.
const GROUP_TEMPLATE_GLOBAL_TABLE = "group_templates"
const GROUP_TEMPLATE_LOCAL_KEY = "group_templates"

# The layout templates, stored in the same places as the group templates, under `layout_templates`. Each template is a
# key with a table: `columns` and `cells` for the rank panes, and `group_columns` and `group_cells` for the rank groups,
# which are both present or both absent. A cell is `[row, col, rows, cols]`.
const LAYOUT_TEMPLATE_GLOBAL_TABLE = "layout_templates"
const LAYOUT_TEMPLATE_LOCAL_KEY = "layout_templates"

# The modifiers, in the order of a canonical shortcut, and the names that the shortcut text accepts for them.
const MODIFIERS = ("Ctrl", "Alt", "Shift", "Meta")
const MODIFIER_ALIASES = Dict("ctrl" => "Ctrl", "control" => "Ctrl", "alt" => "Alt", "shift" => "Shift",
    "meta" => "Meta")

"""
    SettingsError(msg)

A settings file cannot be read, or a value stored in it is not valid. `msg` names the file and the key.
"""
struct SettingsError <: Exception
    msg::String
end

Base.showerror(io::IO, err::SettingsError) = print(io, err.msg)

"""
    LocalProject(file, rule)

The project whose `LocalPreferences.toml` holds the local settings. `file` is the project's `Project.toml`, or `nothing`
when no project was chosen. `rule` says which rule chose the project, or why there is none.
"""
struct LocalProject
    file::Union{Nothing, String}
    rule::String
end

"""
    select_local_project(; flag = nothing, env_project = nothing, cwd = pwd()) -> LocalProject

Choose the project whose local settings are used, by these rules in order.

1. A project given explicitly to this process: the argument of `--project` (`flag`), or else the value of the
   `JULIA_PROJECT` environment variable (`env_project`). Either is `nothing` when it is not set. A value of `@.` (which
   `--project` alone gives) means the project that Julia finds from `cwd`, as in rule 2. A value that is a directory
   names the project in it, using `JuliaProject.toml` or `Project.toml`.
2. Otherwise the project that Julia finds from `cwd`, searching that directory and then its parents for a
   `Project.toml` or `JuliaProject.toml`. This is what `julia --project` uses when run from `cwd`.
3. Otherwise there is no project, and `file` is `nothing`.

`flag` is the value of `--project` for this process, which is `nothing` when the flag is not given. The rule given in
the result says which rule was used. The application's default (see `Locations`) reads the process's own options and
environment; the arguments make the rule testable with temporary directories.
"""
function select_local_project(; flag = nothing, env_project = nothing, cwd = pwd())
    cwd = String(cwd)
    for (value, label) in ((flag, "--project"), (env_project, "JULIA_PROJECT"))
        (value === nothing || isempty(value)) && continue
        value = String(value)
        if value == "@." || value == "@"
            file = Base.current_project(cwd)
            file === nothing && return LocalProject(nothing, "$label is $value, and no project was found from $cwd")
            return LocalProject(String(file), "from --project / JULIA_PROJECT")
        end
        startswith(value, "@") &&
            return LocalProject(nothing, "$label names the environment $value, which is not a project directory")
        path = normpath(isabspath(value) ? value : joinpath(cwd, value))
        if isdir(path)
            file = joinpath(path, "JuliaProject.toml")
            isfile(file) || (file = joinpath(path, "Project.toml"))
            isfile(file) || return LocalProject(nothing, "$label names $path, which has no Project.toml")
            return LocalProject(file, "from --project / JULIA_PROJECT")
        end
        isfile(path) && return LocalProject(path, "from --project / JULIA_PROJECT")
        return LocalProject(nothing, "$label names $path, which does not exist")
    end
    file = Base.current_project(cwd)
    file === nothing || return LocalProject(String(file), "found upwards from the current directory")
    return LocalProject(nothing, "no project was found in the current directory or above it")
end

"""
    project_flag() -> Union{String, Nothing}

The argument of `--project` for this process, or `nothing` when the flag is not given. A bare `--project` gives `"@."`.
"""
function project_flag()
    p = Base.JLOptions().project
    return p == C_NULL ? nothing : unsafe_string(p)
end

"""
    default_global_file() -> String

The global settings file, `mpiensemble.toml` in the `config` directory of the first depot.
"""
default_global_file() = joinpath(first(DEPOT_PATH), "config", GLOBAL_FILE_NAME)

"""
    Locations(; global_file = default_global_file(), project = select_local_project(...))

The files that hold the settings. `global_file` is the global settings file. `project` is the project whose
`LocalPreferences.toml` holds the local settings (see `select_local_project`).
"""
struct Locations
    global_file::String
    project::LocalProject
end

function Locations(; global_file = default_global_file(),
        project = select_local_project(flag = project_flag(), env_project = get(ENV, "JULIA_PROJECT", nothing)))
    return Locations(String(global_file), project)
end

"""
    ShortcutState

The shortcut of one action. `value` is the effective shortcut. `source` is where it comes from: `:local` for the local
project, `:global` for the global file, or `:default` for the built-in default. `local_value` is the value stored in
the local project, or `nothing`. `inherited` is the value without the local layer: the global value if the global file
has one, else the built-in default.
"""
struct ShortcutState
    value::String
    source::Symbol
    local_value::Union{Nothing, String}
    inherited::String
end

"""
    default_shortcuts() -> Dict{Symbol, ShortcutState}

The state of every action with the built-in defaults, as when no settings file exists.
"""
function default_shortcuts()
    return Dict{Symbol, ShortcutState}(a => ShortcutState(DEFAULTS[a], :default, nothing, DEFAULTS[a]) for a in ACTIONS)
end

"""
    WindowSize

The size of the window in characters: `width` and `height`, each a whole number of 1 or more.
"""
const WindowSize = NamedTuple{(:width, :height), Tuple{Int, Int}}

"""
    SettingState{T}

The effective value of one appearance setting, with the same fields as `ShortcutState`: `value` is the effective
value, `source` is `:local`, `:global` or `:default`, `local_value` is the value stored in the local project (or
`nothing`), and `inherited` is the value without the local layer.
"""
struct SettingState{T}
    value::T
    source::Symbol
    local_value::Union{Nothing, T}
    inherited::T
end

"""
    AppearanceState

The appearance settings. `maximise` says whether the window starts maximised. `size` is the size of the window when
it is not maximised, which is also the size it has at start-up when it is not maximised. `default_tab` is the mode that a
new MPI tab starts in, as stored (see `parse_default_tab`). `font_size` is the base font size that a new window starts
with, in pixels (see `FONT_SIZE_RANGE`).
"""
struct AppearanceState
    maximise::SettingState{Bool}
    size::SettingState{WindowSize}
    default_tab::SettingState{String}
    font_size::SettingState{Int}
end

"""
    font_scale(font_size) -> Float64

The factor by which the QML font sizes are scaled for a base font size of `font_size` pixels.
"""
font_scale(font_size::Integer) = font_size / FONT_SIZE_NOMINAL

"""
    parse_default_tab(value) -> (kind, name)

Split a stored default tab mode into its `kind`, which is `:separate`, `:combined`, `:group` or `:layout`, and the `name`
of its template, which is "" for `:separate` and `:combined`. Throws `ArgumentError` for any other text.
"""
function parse_default_tab(value::AbstractString)
    value == APPEARANCE_DEFAULT_TAB && return (:separate, "")
    value == "combined" && return (:combined, "")
    for (prefix, kind) in (("group:", :group), ("layout:", :layout))
        if startswith(value, prefix) && length(value) > length(prefix)
            return (kind, String(value[(length(prefix) + 1):end]))
        end
    end
    throw(ArgumentError("unknown default tab mode $(repr(value)): it must be \"separate\", \"combined\", " *
        "\"group:NAME\" or \"layout:NAME\""))
end

"""
    default_appearance() -> AppearanceState

The appearance settings with the built-in defaults, as when no settings file exists.
"""
function default_appearance()
    return AppearanceState(SettingState(APPEARANCE_DEFAULT_MAXIMISE, :default, nothing, APPEARANCE_DEFAULT_MAXIMISE),
        SettingState(APPEARANCE_DEFAULT_SIZE, :default, nothing, APPEARANCE_DEFAULT_SIZE),
        SettingState(APPEARANCE_DEFAULT_TAB, :default, nothing, APPEARANCE_DEFAULT_TAB),
        SettingState(APPEARANCE_DEFAULT_FONT_SIZE, :default, nothing, APPEARANCE_DEFAULT_FONT_SIZE))
end

"""
    parse_shortcut(text) -> String

Check that `text` is a shortcut, and return it in canonical form, which is what is stored, compared and shown. A
shortcut is a key, optionally preceded by modifiers. Any set of the modifiers `Ctrl`, `Alt`, `Shift` and `Meta` may
be given, each at most once, in any order; `Control` is accepted for `Ctrl`. The key is a function key `F1` to `F12`,
a letter or a digit. The parts are separated by `+` or `-`, or by a mixture of both. Names are not case-sensitive. The
canonical form lists the modifiers in the order `Ctrl`, `Alt`, `Shift`, `Meta`, joined by `+`, and then the key in
upper case, for example `Ctrl+Shift+S`. Throws `ArgumentError` for any other text.
"""
function parse_shortcut(text::AbstractString)
    s = strip(text)
    isempty(s) && throw(ArgumentError("the shortcut is empty"))
    any(isspace, s) && throw(ArgumentError("\"$s\" contains a space; write a shortcut such as Ctrl+Shift+S"))
    parts = split(s, r"[+-]"; keepempty = true)
    given = Set{String}()
    for part in parts[1:(end - 1)]
        isempty(part) && throw(ArgumentError("\"$s\" has an empty part before its key"))
        name = get(MODIFIER_ALIASES, lowercase(part), nothing)
        name === nothing && throw(ArgumentError("\"$part\" is not a modifier in \"$s\"; use Ctrl, Alt, Shift or Meta"))
        name in given && throw(ArgumentError("$name is given twice in \"$s\""))
        push!(given, name)
    end
    raw_key = last(parts)
    isempty(raw_key) && throw(ArgumentError("\"$s\" has no key after its modifiers"))
    haskey(MODIFIER_ALIASES, lowercase(raw_key)) &&
        throw(ArgumentError("\"$s\" ends with a modifier; a shortcut needs a key such as S or F1"))
    key = uppercase(raw_key)
    occursin(r"^(F([1-9]|1[0-2])|[A-Z0-9])$", key) ||
        throw(ArgumentError("\"$raw_key\" is not a key in \"$s\"; use F1 to F12, a letter or a digit"))
    return join(vcat([m for m in MODIFIERS if m in given], [key]), "+")
end

# Qt::Key_AltGr, which is a modifier key alone like the keys in `MODIFIER_KEYS`.
const KEY_ALTGR = 0x01001103

# Names of the keys that are not shortcut keys, for the error that names a key which cannot be captured.
const UNSUPPORTED_KEY_NAMES = Dict{Int, String}(KEY_TAB => "Tab", KEY_BACKTAB => "Backtab",
    KEY_BACKSPACE => "Backspace", KEY_RETURN => "Return", KEY_ENTER => "Enter", KEY_INSERT => "Insert",
    KEY_DELETE => "Delete", KEY_HOME => "Home", KEY_END => "End", KEY_LEFT => "Left", KEY_UP => "Up",
    KEY_RIGHT => "Right", KEY_DOWN => "Down", KEY_PAGEUP => "PageUp", KEY_PAGEDOWN => "PageDown",
    KEY_NUMLOCK => "NumLock", KEY_SCROLLLOCK => "ScrollLock", 0x20 => "Space")

# With Shift, a US keyboard gives the symbol above a digit as the key code (Shift+1 gives Qt::Key_Exclam), so these
# codes are read as the digit when Shift is held. Other layouts give other symbols, which are then not captured.
const SHIFTED_DIGITS = Dict{Int, Char}(0x21 => '1', 0x40 => '2', 0x23 => '3', 0x24 => '4', 0x25 => '5',
    0x5e => '6', 0x26 => '7', 0x2a => '8', 0x28 => '9', 0x29 => '0')

# The text of a key for the shortcut grammar: its letter, digit or function key. Any other key gives its name, which
# `parse_shortcut` then rejects with the same error that typing the name gives.
function key_token(key::Int, modifiers::Int)
    0x41 <= key <= 0x5a && return string(Char(key))
    0x30 <= key <= 0x39 && return string(Char(key))
    modifiers & MOD_SHIFT != 0 && haskey(SHIFTED_DIGITS, key) && return string(SHIFTED_DIGITS[key])
    KEY_F1 <= key <= KEY_F1 + 34 && return "F$(key - KEY_F1 + 1)"
    haskey(UNSUPPORTED_KEY_NAMES, key) && return UNSUPPORTED_KEY_NAMES[key]
    return "Key" * uppercase(string(key; base = 16))
end

"""
    capture_shortcut(key, modifiers) -> Tuple{Symbol, String}

The shortcut for a key press in the Settings dialog, from the Qt key code and the Qt modifier bits. The result is
`(:shortcut, text)` with `text` in canonical form, `(:ignore, "")` for a press of a modifier key alone, or
`(:cancel, "")` for Escape. A key that is not a shortcut key throws `ArgumentError` with the error that
`parse_shortcut` gives for typing the key's name. The text is checked by `parse_shortcut`, as typed text is.
"""
function capture_shortcut(key::Integer, modifiers::Integer)
    k = Int(key)
    m = Int(modifiers)
    (k in MODIFIER_KEYS || k == KEY_ALTGR) && return (:ignore, "")
    k == KEY_ESCAPE && return (:cancel, "")
    token = key_token(k, m)
    parse_shortcut(token)
    return (:shortcut, shortcut_text(token, m))
end

# The canonical shortcut for the key text `token` with the Qt modifier bits `modifiers`.
function shortcut_text(token::AbstractString, modifiers::Int)
    mods = [name for (bit, name) in ((MOD_CTRL, "Ctrl"), (MOD_ALT, "Alt"), (MOD_SHIFT, "Shift"), (MOD_META, "Meta"))
        if modifiers & bit != 0]
    return parse_shortcut(join(vcat(mods, [token]), "+"))
end

"""
    shortcut_action(key, modifiers, shortcuts) -> Union{Nothing, Symbol}

The action whose effective shortcut is the key press `key` with the Qt modifier bits `modifiers`, or `nothing`
when no action has it. `shortcuts` maps each action to its `ShortcutState`, as `load_shortcuts` gives. A modifier key
pressed alone, Escape and a key that is not a shortcut key match nothing. Never throws for a key press.
"""
function shortcut_action(key::Integer, modifiers::Integer, shortcuts)
    k = Int(key)
    m = Int(modifiers)
    (k in MODIFIER_KEYS || k == KEY_ALTGR || k == KEY_ESCAPE) && return nothing
    token = key_token(k, m)
    try
        parse_shortcut(token)
    catch err
        err isa ArgumentError || rethrow()
        return nothing
    end
    text = shortcut_text(token, m)
    for a in PANE_ACTIONS
        shortcuts[a].value == text && return a
    end
    return nothing
end

# Throws `ArgumentError` if two actions have the same shortcut. `shortcuts` maps each action to its canonical
# shortcut.
function check_distinct(shortcuts)
    for (i, a) in enumerate(ACTIONS), b in ACTIONS[(i + 1):end]
        shortcuts[a] == shortcuts[b] && throw(ArgumentError("$(LABELS[a]) and $(LABELS[b]) both use " *
            "$(shortcuts[a]); each action needs its own shortcut"))
    end
    return nothing
end

"""
    source_label(source) -> String

The text that the Settings dialog shows for where a shortcut comes from.
"""
function source_label(source::Symbol)
    source === :local && return "this project"
    source === :global && return "global file"
    source === :default && return "built-in default"
    throw(ArgumentError("unknown source $(repr(source))"))
end

"""
    local_unavailable_reason(project::LocalProject) -> Union{Nothing, String}

`nothing` when local settings can be read and written for `project`, else the reason they cannot.
"""
function local_unavailable_reason(project::LocalProject)
    project.file === nothing && return "there is no project for local settings: $(project.rule)"
    isfile(project.file) || return "the project file $(project.file) does not exist"
    return nothing
end

"""
    local_preferences_file(project_file) -> String

The `LocalPreferences.toml` of the project whose `Project.toml` is `project_file`: the file in the same directory.
"""
local_preferences_file(project_file::AbstractString) = joinpath(dirname(String(project_file)), LOCAL_FILE_NAME)

# Parse a TOML file. A file that is not valid TOML is an error that names the file.
function read_toml(path::AbstractString)
    try
        return TOML.parsefile(path)
    catch err
        err isa TOML.ParserError || rethrow()
        throw(SettingsError("$path: not valid TOML: $(sprint(showerror, err))"))
    end
end

# Write `data` as TOML to `path`. The text goes to a temporary file in the same directory, which then replaces `path`
# by a rename, so that a reader sees either the old file or the new one. An existing file keeps its mode, and a new
# file gets 0644 (`mktemp` would create it readable by its owner only).
function write_toml_atomic(path::AbstractString, data)
    dir = dirname(path)
    mkpath(dir)
    tmp, io = mktemp(dir)
    try
        TOML.print(io, data; sorted = true)
        close(io)
        chmod(tmp, isfile(path) ? filemode(path) & 0o777 : 0o644)
        mv(tmp, path; force = true)
    catch
        close(io)
        rm(tmp; force = true)
        rethrow()
    end
    return nothing
end

# The value of a shortcut setting read from a file. `location` names the file and the key in the error.
function checked_stored(value, location::AbstractString)
    value isa AbstractString || throw(SettingsError("$location must be a string, got $(repr(value))"))
    try
        return parse_shortcut(value)
    catch err
        err isa ArgumentError || rethrow()
        throw(SettingsError("$location: $(err.msg)"))
    end
end

# The shortcuts stored in the global file, for the actions that it sets. A file that does not exist sets none. Keys of
# the shortcuts table that are not actions are an error. Other tables and keys of the file are not read.
function read_global(path::AbstractString)
    values = Dict{Symbol, String}()
    isfile(path) || return values
    table = get(read_toml(path), GLOBAL_TABLE, nothing)
    table === nothing && return values
    table isa AbstractDict || throw(SettingsError("$path: \"$GLOBAL_TABLE\" must be a table"))
    valid = string.(ACTIONS)
    for key in sort!(collect(keys(table)))
        key in valid || throw(SettingsError("$path: key $GLOBAL_TABLE.$key is not a shortcut; " *
            "valid keys: $(join(valid, ", "))"))
    end
    for a in ACTIONS
        haskey(table, string(a)) || continue
        values[a] = checked_stored(table[string(a)], "$path: key $GLOBAL_TABLE.$(a)")
    end
    return values
end

# The shortcuts stored in the local project's LocalPreferences.toml. A project without a local file stores none.
# Other keys of the package's table are not shortcuts, and are not read, but keys with the shortcut prefix must be
# shortcut keys.
function read_local(project::LocalProject)
    values = Dict{Symbol, String}()
    project.file === nothing && return values
    file = local_preferences_file(project.file)
    isfile(file) || return values
    table = get(read_toml(file), PACKAGE_NAME, nothing)
    table === nothing && return values
    table isa AbstractDict || throw(SettingsError("$file: \"$PACKAGE_NAME\" must be a table"))
    valid = [LOCAL_KEY_PREFIX * string(a) for a in ACTIONS]
    for key in sort!(collect(keys(table)))
        startswith(key, LOCAL_KEY_PREFIX) && !(key in valid) &&
            throw(SettingsError("$file: key $PACKAGE_NAME.$key is not a shortcut setting; " *
                "valid keys: $(join(valid, ", "))"))
    end
    for a in ACTIONS
        key = LOCAL_KEY_PREFIX * string(a)
        haskey(table, key) || continue
        values[a] = checked_stored(table[key], "$file: key $PACKAGE_NAME.$key")
    end
    return values
end

"""
    load_shortcuts(locations) -> Dict{Symbol, ShortcutState}

Read the shortcut of every action from both layers, and give each its effective value. Throws `SettingsError` if a
file cannot be read, a stored value is not a valid shortcut, or a key is not a shortcut key, and also if the stored
shortcuts of two actions are the same. Nothing is replaced by a default when a stored value is wrong.
"""
function load_shortcuts(locations::Locations)
    global_values = read_global(locations.global_file)
    local_values = read_local(locations.project)
    states = Dict{Symbol, ShortcutState}()
    for a in ACTIONS
        inherited = get(global_values, a, DEFAULTS[a])
        if haskey(local_values, a)
            source = :local
            value = local_values[a]
        elseif haskey(global_values, a)
            source = :global
            value = global_values[a]
        else
            source = :default
            value = DEFAULTS[a]
        end
        states[a] = ShortcutState(value, source, get(local_values, a, nothing), inherited)
    end
    try
        check_distinct(Dict(a => st.value for (a, st) in states))
    catch err
        err isa ArgumentError || rethrow()
        throw(SettingsError("the stored shortcuts conflict: $(err.msg) (global file $(locations.global_file)" *
            (locations.project.file === nothing ? ")" : ", project $(local_preferences_file(locations.project.file)))")))
    end
    return states
end

# Set the keys of `updates` (a dictionary from key name to value) in the table `table_name` of the global file, and
# keep everything else in it. A key whose value is `nothing` is removed. A file that is not valid TOML is an error, and
# is not replaced.
function write_global(path::AbstractString, table_name::AbstractString, updates)
    data = isfile(path) ? read_toml(path) : Dict{String, Any}()
    table = get!(() -> Dict{String, Any}(), data, table_name)
    table isa AbstractDict || throw(SettingsError("$path: \"$table_name\" must be a table"))
    for (key, value) in updates
        value === nothing ? delete!(table, key) : (table[key] = value)
    end
    write_toml_atomic(path, data)
    return nothing
end

# Set or remove (for `nothing`) the local values of the project `project`, in its LocalPreferences.toml. `updates` maps
# each key of the package's table to its value. Other tables and keys of the file are kept. The package's table is
# removed when it is left empty, and so is the file when nothing is left in it.
function write_local(project::LocalProject, updates)
    file = local_preferences_file(project.file)
    data = isfile(file) ? read_toml(file) : Dict{String, Any}()
    table = get!(() -> Dict{String, Any}(), data, PACKAGE_NAME)
    table isa AbstractDict || throw(SettingsError("$file: \"$PACKAGE_NAME\" must be a table"))
    for (key, text) in updates
        text === nothing ? delete!(table, key) : (table[key] = text)
    end
    isempty(table) && delete!(data, PACKAGE_NAME)
    # A file left with no content is removed, so that no empty LocalPreferences.toml remains.
    isempty(data) ? rm(file; force = true) : write_toml_atomic(file, data)
    return nothing
end

"""
    apply_shortcuts(locations, drafts) -> Dict{Symbol, ShortcutState}

Store the shortcuts that the Settings dialog has checked. `drafts` maps each action to a tuple `(text, local)`: the
text in the dialog's field, and whether the 'Store for this project only' box is ticked. A ticked box stores the
shortcut in the local project, and removes nothing from the global file. An unticked box stores the shortcut in the
global file, and removes any local value of the action. Only settings that change are written. Every text is checked,
and the shortcuts must be distinct, before anything is written. Returns the state that `load_shortcuts` gives
afterwards.

Throws `ArgumentError`, with a message for the dialog, when a text is not a shortcut, two actions share one, or a local
value is wanted but there is no local project (see `local_unavailable_reason`). Nothing is written in those cases.
"""
function apply_shortcuts(locations::Locations, drafts)
    values = Dict{Symbol, String}()
    for a in ACTIONS
        text = first(drafts[a])
        try
            values[a] = parse_shortcut(text)
        catch err
            err isa ArgumentError || rethrow()
            throw(ArgumentError("$(LABELS[a]): $(err.msg)"))
        end
    end
    check_distinct(values)
    if any(last(drafts[a]) for a in ACTIONS)
        reason = local_unavailable_reason(locations.project)
        reason === nothing || throw(ArgumentError("the setting cannot be stored for this project: $reason"))
    end

    current = load_shortcuts(locations)
    global_updates = Dict{Symbol, String}()
    local_updates = Dict{Symbol, Union{Nothing, String}}()
    for a in ACTIONS
        st = current[a]
        text = values[a]
        if last(drafts[a])
            st.local_value == text || (local_updates[a] = text)
        else
            st.local_value === nothing || (local_updates[a] = nothing)
            st.inherited == text || (global_updates[a] = text)
        end
    end
    isempty(global_updates) || write_global(locations.global_file, GLOBAL_TABLE,
        Dict{String, Any}(string(a) => text for (a, text) in global_updates))
    isempty(local_updates) || write_local(locations.project,
        Dict{String, Union{Nothing, String}}(LOCAL_KEY_PREFIX * string(a) => text for (a, text) in local_updates))
    return load_shortcuts(locations)
end

# The window size text of a dialog field: a whole number of 1 or more. `label` names the field in the error.
function parse_size_text(text::AbstractString, label::AbstractString)
    s = strip(text)
    n = tryparse(Int, s)
    (n === nothing || n < 1) && throw(ArgumentError("$label must be a whole number of characters, at least 1; " *
        "got \"$s\""))
    return n
end

# The size part of an appearance setting read from a file. `location` names the file and the key in the error.
function checked_size_part(value, location::AbstractString)
    (value isa Integer && !(value isa Bool) && value >= 1) ||
        throw(SettingsError("$location must be a whole number of characters, at least 1; got $(repr(value))"))
    return Int(value)
end

"""
    parse_font_size_text(text, label) -> Int

Read a font size from the text of a dialog field, which must be a whole number in `FONT_SIZE_RANGE`. `label` names the
field in the error. Throws `ArgumentError` for any other text.
"""
function parse_font_size_text(text::AbstractString, label::AbstractString)
    s = strip(text)
    n = tryparse(Int, s)
    (n === nothing || n ∉ FONT_SIZE_RANGE) && throw(ArgumentError("$label must be a whole number of pixels from " *
        "$(first(FONT_SIZE_RANGE)) to $(last(FONT_SIZE_RANGE)); got \"$s\""))
    return n
end

# The font size part of an appearance setting read from a file. `location` names the file and the key in the error.
function checked_font_size(value, location::AbstractString)
    (value isa Integer && !(value isa Bool) && value in FONT_SIZE_RANGE) ||
        throw(SettingsError("$location must be a whole number of pixels from $(first(FONT_SIZE_RANGE)) to " *
            "$(last(FONT_SIZE_RANGE)); got $(repr(value))"))
    return Int(value)
end

# The default tab mode of a settings file, which must be a text that `parse_default_tab` accepts. `location` names the
# file and the key in the error.
function checked_default_tab(value, location::AbstractString)
    value isa AbstractString || throw(SettingsError("$location must be a text: \"separate\", \"group:NAME\" or " *
        "\"layout:NAME\""))
    try
        parse_default_tab(value)
    catch err
        err isa ArgumentError || rethrow()
        throw(SettingsError("$location: $(err.msg)"))
    end
    return String(value)
end

# The appearance settings in a table, whose stored keys are `keys` (see `APPEARANCE_GLOBAL_KEYS`). `location` gives
# the file and the table key in an error message for a stored key. The result has the entries `:maximise`, `:size`,
# `:default_tab` and `:font_size` for those that the table sets. The window size needs its width and its height together.
function read_appearance_table(table::AbstractDict, keys::NamedTuple, location)
    found = Dict{Symbol, Any}()
    if haskey(table, keys.maximise)
        value = table[keys.maximise]
        value isa Bool || throw(SettingsError("$(location(keys.maximise)) must be true or false, got $(repr(value))"))
        found[:maximise] = value
    end
    has_width = haskey(table, keys.width)
    has_height = haskey(table, keys.height)
    if has_width != has_height
        given, absent = has_width ? (keys.width, keys.height) : (keys.height, keys.width)
        throw(SettingsError("$(location(given)) is set without $absent: the window size needs both " *
            "$(keys.width) and $(keys.height)"))
    end
    if has_width
        found[:size] = (width = checked_size_part(table[keys.width], location(keys.width)),
            height = checked_size_part(table[keys.height], location(keys.height)))
    end
    if haskey(table, keys.default_tab)
        found[:default_tab] = checked_default_tab(table[keys.default_tab], location(keys.default_tab))
    end
    if haskey(table, keys.font_size)
        found[:font_size] = checked_font_size(table[keys.font_size], location(keys.font_size))
    end
    return found
end

# The appearance settings stored in the global file, in the table `[appearance]`. Keys of that table that are not
# appearance settings are an error.
function read_appearance_global(path::AbstractString)
    found = Dict{Symbol, Any}()
    isfile(path) || return found
    table = get(read_toml(path), APPEARANCE_GLOBAL_TABLE, nothing)
    table === nothing && return found
    table isa AbstractDict || throw(SettingsError("$path: \"$APPEARANCE_GLOBAL_TABLE\" must be a table"))
    valid = collect(values(APPEARANCE_GLOBAL_KEYS))
    for key in sort!(collect(keys(table)))
        key in valid || throw(SettingsError("$path: key $APPEARANCE_GLOBAL_TABLE.$key is not an appearance " *
            "setting; valid keys: $(join(valid, ", "))"))
    end
    return read_appearance_table(table, APPEARANCE_GLOBAL_KEYS, key -> "$path: key $APPEARANCE_GLOBAL_TABLE.$key")
end

# The appearance settings stored in the local project's LocalPreferences.toml. Keys with the appearance prefix that are
# not appearance settings are an error.
function read_appearance_local(project::LocalProject)
    found = Dict{Symbol, Any}()
    project.file === nothing && return found
    file = local_preferences_file(project.file)
    isfile(file) || return found
    table = get(read_toml(file), PACKAGE_NAME, nothing)
    table === nothing && return found
    table isa AbstractDict || throw(SettingsError("$file: \"$PACKAGE_NAME\" must be a table"))
    valid = collect(values(APPEARANCE_LOCAL_KEYS))
    for key in sort!(collect(keys(table)))
        startswith(key, APPEARANCE_LOCAL_PREFIX) && !(key in valid) &&
            throw(SettingsError("$file: key $PACKAGE_NAME.$key is not an appearance setting; " *
                "valid keys: $(join(valid, ", "))"))
    end
    return read_appearance_table(table, APPEARANCE_LOCAL_KEYS, key -> "$file: key $PACKAGE_NAME.$key")
end

# The effective state of one appearance setting: the local value if there is one, else the global value, else the
# default. `key` is the setting's name in the dictionaries that `read_appearance_global` and `read_appearance_local`
# give.
function appearance_state(global_values, local_values, key::Symbol, default::T) where {T}
    inherited = get(global_values, key, default)::T
    local_value = get(local_values, key, nothing)
    local_value === nothing || return SettingState{T}(local_value::T, :local, local_value::T, inherited)
    haskey(global_values, key) && return SettingState{T}(inherited, :global, nothing, inherited)
    return SettingState{T}(default, :default, nothing, default)
end

"""
    load_appearance(locations) -> AppearanceState

Read the appearance settings from both layers (see `Locations`), and give each its effective value. Throws
`SettingsError` if a file cannot be read or holds an invalid setting. Nothing is replaced by a default when a stored
value is wrong.
"""
function load_appearance(locations::Locations)
    global_values = read_appearance_global(locations.global_file)
    local_values = read_appearance_local(locations.project)
    return AppearanceState(appearance_state(global_values, local_values, :maximise, APPEARANCE_DEFAULT_MAXIMISE),
        appearance_state(global_values, local_values, :size, APPEARANCE_DEFAULT_SIZE),
        appearance_state(global_values, local_values, :default_tab, APPEARANCE_DEFAULT_TAB),
        appearance_state(global_values, local_values, :font_size, APPEARANCE_DEFAULT_FONT_SIZE))
end

# Add to the updates the changes that make a setting's value `value`, given its layers. The value goes to the local
# project when `local_here`, and otherwise to the global file, where a local value of the setting is removed. A value
# that the layer already gives is not written. `local_value` and `inherited` are the stored local value and the value
# without the local layer, for this one key.
function setting_updates!(global_updates, local_updates, global_key::AbstractString, local_key::AbstractString, value,
        local_value, inherited, local_here::Bool)
    if local_here
        local_value == value || (local_updates[local_key] = value)
    else
        local_value === nothing || (local_updates[local_key] = nothing)
        inherited == value || (global_updates[global_key] = value)
    end
    return nothing
end

"""
    apply_appearance(locations; maximise, maximise_local, width, height, size_local, default_tab, default_tab_local,
        font_size = nothing, font_size_local = false) -> AppearanceState

Store the appearance settings that the Appearance dialog has checked. `maximise` is the checkbox for maximising, and
`maximise_local` its 'Store for this project only' box. `width` and `height` are the texts of the two size fields,
which must be whole numbers of 1 or more, and `size_local` is the box of the size. A ticked box stores the setting in
the local project, and an unticked box stores it in the global file and removes the local value. Only settings that
change are written. Nothing is written when a value is invalid or a local value is wanted without a local project (see
`local_unavailable_reason`); then an `ArgumentError` with a message for the dialog is thrown. Returns the state that
`load_appearance` gives afterwards.

`default_tab` is the mode that a new MPI tab starts in (see `parse_default_tab`), and `default_tab_local` its 'Store for
this project only' box. It must name a template that exists. A template that is saved only in the local project can
only be named by a local setting, and then an `ArgumentError` is thrown when the box is not ticked.

`font_size` is the default base font size of a new window, as the text of its dialog field (see `parse_font_size_text`),
and `font_size_local` its 'Store for this project only' box. With `font_size = nothing` the default font size is not
changed.
"""
function apply_appearance(locations::Locations; maximise::Bool, maximise_local::Bool, width::AbstractString,
        height::AbstractString, size_local::Bool, default_tab::AbstractString, default_tab_local::Bool,
        font_size::Union{Nothing, AbstractString} = nothing, font_size_local::Bool = false)
    new_size = (width = parse_size_text(width, "Default window width"),
        height = parse_size_text(height, "Default window height"))
    kind, template_name = parse_default_tab(default_tab)
    kind in (:separate, :combined) || check_default_tab_template(locations, kind, template_name, default_tab_local)
    new_font_size = font_size === nothing ? nothing : parse_font_size_text(font_size, "Default font size")
    if maximise_local || size_local || default_tab_local || font_size_local
        reason = local_unavailable_reason(locations.project)
        reason === nothing || throw(ArgumentError("the setting cannot be stored for this project: $reason"))
    end

    current = load_appearance(locations)
    global_updates = Dict{String, Any}()
    local_updates = Dict{String, Any}()
    setting_updates!(global_updates, local_updates, APPEARANCE_GLOBAL_KEYS.maximise, APPEARANCE_LOCAL_KEYS.maximise,
        maximise, current.maximise.local_value, current.maximise.inherited, maximise_local)
    # The width and the height are stored together at each layer, so their local values are both set or both absent.
    local_size = current.size.local_value
    setting_updates!(global_updates, local_updates, APPEARANCE_GLOBAL_KEYS.width, APPEARANCE_LOCAL_KEYS.width,
        new_size.width, local_size === nothing ? nothing : local_size.width, current.size.inherited.width, size_local)
    setting_updates!(global_updates, local_updates, APPEARANCE_GLOBAL_KEYS.height, APPEARANCE_LOCAL_KEYS.height,
        new_size.height, local_size === nothing ? nothing : local_size.height, current.size.inherited.height,
        size_local)
    setting_updates!(global_updates, local_updates, APPEARANCE_GLOBAL_KEYS.default_tab,
        APPEARANCE_LOCAL_KEYS.default_tab, default_tab, current.default_tab.local_value,
        current.default_tab.inherited, default_tab_local)
    if new_font_size !== nothing
        setting_updates!(global_updates, local_updates, APPEARANCE_GLOBAL_KEYS.font_size,
            APPEARANCE_LOCAL_KEYS.font_size, new_font_size, current.font_size.local_value,
            current.font_size.inherited, font_size_local)
    end

    isempty(global_updates) || write_global(locations.global_file, APPEARANCE_GLOBAL_TABLE, global_updates)
    isempty(local_updates) || write_local(locations.project, local_updates)
    return load_appearance(locations)
end

# Throw an `ArgumentError` for a default tab mode that names a template which cannot be used: a template that does not
# exist, or one that is saved only in the local project while the setting would be stored in the global file.
function check_default_tab_template(locations::Locations, kind::Symbol, name::AbstractString, local_here::Bool)
    if kind === :group
        exists = any(t -> t.name == name, load_group_templates(locations))
        global_saved = haskey(read_group_templates_global(locations.global_file), name)
        label = "group template"
    else
        exists = any(t -> t.name == name, load_layout_templates(locations))
        global_saved = haskey(read_layout_templates_global(locations.global_file), name)
        label = "layout template"
    end
    exists || throw(ArgumentError("there is no $label named \"$name\""))
    !global_saved && !local_here && throw(ArgumentError("the $label \"$name\" is saved only for this project, " *
        "so the default tab mode can only be stored for this project"))
    return nothing
end

# Remove the default tab mode from the layers that name the template `name` of `kind`, once no template of that name is
# left in either layer. Called after the template is deleted, so that the setting does not name a missing template.
function clear_default_tab!(locations::Locations, kind::Symbol, name::AbstractString)
    templates = kind === :group ? load_group_templates(locations) : load_layout_templates(locations)
    any(t -> t.name == name, templates) && return nothing
    target = string(kind === :group ? "group:" : "layout:", name)
    global_values = read_appearance_global(locations.global_file)
    get(global_values, :default_tab, nothing) == target &&
        write_global(locations.global_file, APPEARANCE_GLOBAL_TABLE,
            Dict{String, Any}(APPEARANCE_GLOBAL_KEYS.default_tab => nothing))
    project = locations.project
    if project.file !== nothing
        local_values = read_appearance_local(project)
        get(local_values, :default_tab, nothing) == target &&
            write_local(project, Dict{String, Any}(APPEARANCE_LOCAL_KEYS.default_tab => nothing))
    end
    return nothing
end

"""
    GroupTemplateState

A group template stored in a settings file. `name` is its name, `specs` are the rank specifications of its groups, and
`source` is `:local` when the local project stores it, else `:global`.
"""
struct GroupTemplateState
    name::String
    specs::Vector{String}
    source::Symbol
end

# The templates of a table of a settings file, as a dictionary from name to specifications. `location` names the table
# in the errors. A template must be a non-empty array of strings.
function checked_group_templates(table, location::AbstractString)
    table isa AbstractDict || throw(SettingsError("$location must be a table"))
    templates = Dict{String, Vector{String}}()
    for name in sort!(collect(keys(table)))
        value = table[name]
        value isa AbstractVector && all(s -> s isa AbstractString, value) ||
            throw(SettingsError("$location: group template $(repr(name)) must be an array of rank specifications"))
        isempty(value) && throw(SettingsError("$location: group template $(repr(name)) has no rank specifications"))
        templates[name] = String.(value)
    end
    return templates
end

# The group templates of the global file. A file that does not exist, or has no such table, holds none.
function read_group_templates_global(path::AbstractString)
    isfile(path) || return Dict{String, Vector{String}}()
    table = get(read_toml(path), GROUP_TEMPLATE_GLOBAL_TABLE, nothing)
    table === nothing && return Dict{String, Vector{String}}()
    return checked_group_templates(table, "$path: table $GROUP_TEMPLATE_GLOBAL_TABLE")
end

# The group templates of the local project's LocalPreferences.toml. A project without a local file holds none.
function read_group_templates_local(project::LocalProject)
    project.file === nothing && return Dict{String, Vector{String}}()
    file = local_preferences_file(project.file)
    isfile(file) || return Dict{String, Vector{String}}()
    package = get(read_toml(file), PACKAGE_NAME, nothing)
    package === nothing && return Dict{String, Vector{String}}()
    package isa AbstractDict || throw(SettingsError("$file: \"$PACKAGE_NAME\" must be a table"))
    table = get(package, GROUP_TEMPLATE_LOCAL_KEY, nothing)
    table === nothing && return Dict{String, Vector{String}}()
    return checked_group_templates(table, "$file: key $PACKAGE_NAME.$GROUP_TEMPLATE_LOCAL_KEY")
end

# Replace the group templates of the global file with `templates`, and keep everything else in it. The table is removed
# when `templates` is empty, and so is the file when nothing is left in it.
function write_group_templates_global(path::AbstractString, templates::AbstractDict)
    data = isfile(path) ? read_toml(path) : Dict{String, Any}()
    if isempty(templates)
        delete!(data, GROUP_TEMPLATE_GLOBAL_TABLE)
    else
        data[GROUP_TEMPLATE_GLOBAL_TABLE] = Dict{String, Any}(n => s for (n, s) in templates)
    end
    isempty(data) ? rm(path; force = true) : write_toml_atomic(path, data)
    return nothing
end

# Replace the local group templates of `project` with `templates`.
function write_group_templates_local(project::LocalProject, templates::AbstractDict)
    value = isempty(templates) ? nothing : Dict{String, Any}(n => s for (n, s) in templates)
    write_local(project, Dict{String, Any}(GROUP_TEMPLATE_LOCAL_KEY => value))
    return nothing
end

"""
    load_group_templates(locations) -> Vector{GroupTemplateState}

The group templates of both layers, sorted by name. A name that the local project stores takes the local
specifications, and has source `:local`. Throws `SettingsError` if a file cannot be read or a template is not valid.
"""
function load_group_templates(locations::Locations)
    global_values = read_group_templates_global(locations.global_file)
    local_values = read_group_templates_local(locations.project)
    states = GroupTemplateState[]
    for name in sort!(collect(union(keys(global_values), keys(local_values))))
        if haskey(local_values, name)
            push!(states, GroupTemplateState(name, local_values[name], :local))
        else
            push!(states, GroupTemplateState(name, global_values[name], :global))
        end
    end
    return states
end

"""
    save_group_template(locations, name, specs; local_layer) -> Vector{GroupTemplateState}

Store the group template `name` with the rank specifications `specs`: in the local project when `local_layer` is true,
else in the global file. `name` is stripped of white space. Throws `ArgumentError`, with a message for the user, when the
name is empty, a template of that name already exists in either layer, `specs` is empty, or a local template is wanted
but there is no local project (see `local_unavailable_reason`). Nothing is written in those cases. Returns the templates
afterwards, as `load_group_templates` does.
"""
function save_group_template(locations::Locations, name::AbstractString, specs::AbstractVector{<:AbstractString};
        local_layer::Bool)
    name = String(strip(name))
    isempty(name) && throw(ArgumentError("enter a name for the group template"))
    isempty(specs) && throw(ArgumentError("the group template has no rank groups"))
    any(t -> t.name == name, load_group_templates(locations)) &&
        throw(ArgumentError("a group template named \"$name\" already exists"))
    if local_layer
        reason = local_unavailable_reason(locations.project)
        reason === nothing || throw(ArgumentError("the template cannot be stored for this project: $reason"))
        templates = read_group_templates_local(locations.project)
        templates[name] = String.(specs)
        write_group_templates_local(locations.project, templates)
    else
        templates = read_group_templates_global(locations.global_file)
        templates[name] = String.(specs)
        write_group_templates_global(locations.global_file, templates)
    end
    return load_group_templates(locations)
end

"""
    delete_group_template(locations, name) -> Vector{GroupTemplateState}

Remove the group template `name` from every layer that stores it. Throws `ArgumentError`, with a message for the user,
when no layer stores a template of that name. Returns the templates afterwards, as `load_group_templates` does.
"""
function delete_group_template(locations::Locations, name::AbstractString)
    name = String(name)
    global_values = read_group_templates_global(locations.global_file)
    local_values = read_group_templates_local(locations.project)
    in_global = haskey(global_values, name)
    in_local = haskey(local_values, name)
    in_global || in_local || throw(ArgumentError("there is no group template named \"$name\""))
    if in_global
        delete!(global_values, name)
        write_group_templates_global(locations.global_file, global_values)
    end
    if in_local
        delete!(local_values, name)
        write_group_templates_local(locations.project, local_values)
    end
    clear_default_tab!(locations, :group, name)
    return load_group_templates(locations)
end

"""
    LayoutTemplateState

A layout template stored in a settings file. `name` is its name. `columns` is the number of columns of the rank grid and
`cells` holds the rectangle of each rank pane as `(row, col, rows, cols)`, in rank order. `group_columns` and
`group_cells` hold the same for the rank groups, and are `nothing` when the template does not place them. `group_specs`
holds the rank specification of each rank group, in the order of `group_cells`, so that the groups can be made before they
are placed; it is `nothing` when the template does not place the groups. `source` is `:local` when the local project stores it, else `:global`. The
rectangles are checked for shape here, and for overlaps where they are applied (see `PaneLayout.check_layout`).
"""
struct LayoutTemplateState
    name::String
    columns::Int
    cells::Vector{NTuple{4, Int}}
    group_columns::Union{Nothing, Int}
    group_cells::Union{Nothing, Vector{NTuple{4, Int}}}
    group_specs::Union{Nothing, Vector{String}}
    source::Symbol
end

# A positive integer from a settings file, which must be given as `what` in `location`.
function checked_positive_integer(value, what::AbstractString, location::AbstractString)
    value isa Integer && value >= 1 || throw(SettingsError("$location: $what must be a positive integer"))
    return Int(value)
end

# The cells of a settings file, as tuples. Each cell must be an array of four positive integers.
function checked_layout_cells(value, what::AbstractString, location::AbstractString)
    value isa AbstractVector && !isempty(value) ||
        throw(SettingsError("$location: $what must be a non-empty array of cells"))
    cells = NTuple{4, Int}[]
    for cell in value
        cell isa AbstractVector && length(cell) == 4 ||
            throw(SettingsError("$location: each cell in $what must be an array of four integers [row, col, rows, cols]"))
        push!(cells, Tuple(checked_positive_integer(x, "a cell value in $what", location) for x in cell))
    end
    return cells
end

# The layout templates of a table of a settings file, as a dictionary from name to template, each with `source`.
# `location` names the table in the errors.
function checked_layout_templates(table, location::AbstractString, source::Symbol)
    table isa AbstractDict || throw(SettingsError("$location must be a table"))
    templates = Dict{String, LayoutTemplateState}()
    for name in sort!(collect(keys(table)))
        value = table[name]
        where_ = "$location: layout template $(repr(name))"
        value isa AbstractDict || throw(SettingsError("$where_ must be a table"))
        columns = checked_positive_integer(get(value, "columns", nothing), "columns", where_)
        cells = checked_layout_cells(get(value, "cells", nothing), "cells", where_)
        has_group = haskey(value, "group_columns") || haskey(value, "group_cells")
        group_columns = nothing
        group_cells = nothing
        group_specs = nothing
        if has_group
            group_columns = checked_positive_integer(get(value, "group_columns", nothing), "group_columns", where_)
            group_cells = checked_layout_cells(get(value, "group_cells", nothing), "group_cells", where_)
            specs = get(value, "group_specs", nothing)
            specs isa AbstractVector && all(s -> s isa AbstractString, specs) && length(specs) == length(group_cells) ||
                throw(SettingsError("$where_: group_specs must be an array of rank specifications, one for each " *
                    "cell of group_cells"))
            group_specs = String.(specs)
        end
        templates[name] = LayoutTemplateState(String(name), columns, cells, group_columns, group_cells, group_specs,
            source)
    end
    return templates
end

# The value that a layout template is stored as in a settings file.
function layout_template_value(template::LayoutTemplateState)
    value = Dict{String, Any}("columns" => template.columns, "cells" => [collect(c) for c in template.cells])
    if template.group_cells !== nothing
        value["group_columns"] = template.group_columns
        value["group_cells"] = [collect(c) for c in template.group_cells]
        template.group_specs === nothing || (value["group_specs"] = template.group_specs)
    end
    return value
end

# The layout templates of the global file. A file that does not exist, or has no such table, holds none.
function read_layout_templates_global(path::AbstractString)
    isfile(path) || return Dict{String, LayoutTemplateState}()
    table = get(read_toml(path), LAYOUT_TEMPLATE_GLOBAL_TABLE, nothing)
    table === nothing && return Dict{String, LayoutTemplateState}()
    return checked_layout_templates(table, "$path: table $LAYOUT_TEMPLATE_GLOBAL_TABLE", :global)
end

# The layout templates of the local project's LocalPreferences.toml. A project without a local file holds none.
function read_layout_templates_local(project::LocalProject)
    project.file === nothing && return Dict{String, LayoutTemplateState}()
    file = local_preferences_file(project.file)
    isfile(file) || return Dict{String, LayoutTemplateState}()
    package = get(read_toml(file), PACKAGE_NAME, nothing)
    package === nothing && return Dict{String, LayoutTemplateState}()
    package isa AbstractDict || throw(SettingsError("$file: \"$PACKAGE_NAME\" must be a table"))
    table = get(package, LAYOUT_TEMPLATE_LOCAL_KEY, nothing)
    table === nothing && return Dict{String, LayoutTemplateState}()
    return checked_layout_templates(table, "$file: key $PACKAGE_NAME.$LAYOUT_TEMPLATE_LOCAL_KEY", :local)
end

# Replace the layout templates of the global file with `templates`, and keep everything else in it. The table is removed
# when `templates` is empty, and so is the file when nothing is left in it.
function write_layout_templates_global(path::AbstractString, templates::AbstractDict)
    data = isfile(path) ? read_toml(path) : Dict{String, Any}()
    if isempty(templates)
        delete!(data, LAYOUT_TEMPLATE_GLOBAL_TABLE)
    else
        data[LAYOUT_TEMPLATE_GLOBAL_TABLE] = Dict{String, Any}(n => layout_template_value(t) for (n, t) in templates)
    end
    isempty(data) ? rm(path; force = true) : write_toml_atomic(path, data)
    return nothing
end

# Replace the local layout templates of `project` with `templates`.
function write_layout_templates_local(project::LocalProject, templates::AbstractDict)
    value = isempty(templates) ? nothing : Dict{String, Any}(n => layout_template_value(t) for (n, t) in templates)
    write_local(project, Dict{String, Any}(LAYOUT_TEMPLATE_LOCAL_KEY => value))
    return nothing
end

"""
    load_layout_templates(locations) -> Vector{LayoutTemplateState}

The layout templates of both layers, sorted by name. A name that the local project stores takes the local template, and
has source `:local`. Throws `SettingsError` if a file cannot be read or a template is not valid.
"""
function load_layout_templates(locations::Locations)
    global_values = read_layout_templates_global(locations.global_file)
    local_values = read_layout_templates_local(locations.project)
    states = LayoutTemplateState[]
    for name in sort!(collect(union(keys(global_values), keys(local_values))))
        push!(states, haskey(local_values, name) ? local_values[name] : global_values[name])
    end
    return states
end

"""
    save_layout_template(locations, name, columns, cells, group_columns, group_cells; local_layer) -> Vector{LayoutTemplateState}

Store the layout template `name`: in the local project when `local_layer` is true, else in the global file. `cells` and
`group_cells` are sequences of `(row, col, rows, cols)`, and `group_cells` is `nothing` when the template does not place
the rank groups; `group_columns` must then be `nothing` too. `name` is stripped of white space. Throws `ArgumentError`,
with a message for the user, when the name is empty, a template of that name already exists in either layer, the cells
are empty, or a local template is wanted but there is no local project (see `local_unavailable_reason`). Nothing is
written in those cases. Returns the templates afterwards, as `load_layout_templates` does.
"""
function save_layout_template(locations::Locations, name::AbstractString, columns::Integer, cells, group_columns,
        group_cells; group_specs = nothing, local_layer::Bool)
    name = String(strip(name))
    isempty(name) && throw(ArgumentError("enter a name for the layout template"))
    isempty(cells) && throw(ArgumentError("the layout template has no panes"))
    (group_columns === nothing) == (group_cells === nothing) ||
        throw(ArgumentError("the group columns and group cells of a layout template must be given together"))
    group_cells === nothing || group_specs !== nothing ||
        throw(ArgumentError("the rank groups of a layout template must be given with their rank specifications"))
    group_specs === nothing || length(group_specs) == length(group_cells) ||
        throw(ArgumentError("the rank specifications of a layout template must match its rank groups"))
    any(t -> t.name == name, load_layout_templates(locations)) &&
        throw(ArgumentError("a layout template named \"$name\" already exists"))
    source = local_layer ? :local : :global
    template = LayoutTemplateState(name, Int(columns), NTuple{4, Int}[Tuple(Int.(c)) for c in cells],
        group_columns === nothing ? nothing : Int(group_columns),
        group_cells === nothing ? nothing : NTuple{4, Int}[Tuple(Int.(c)) for c in group_cells],
        group_specs === nothing ? nothing : String.(group_specs), source)
    if local_layer
        reason = local_unavailable_reason(locations.project)
        reason === nothing || throw(ArgumentError("the template cannot be stored for this project: $reason"))
        templates = read_layout_templates_local(locations.project)
        templates[name] = template
        write_layout_templates_local(locations.project, templates)
    else
        templates = read_layout_templates_global(locations.global_file)
        templates[name] = template
        write_layout_templates_global(locations.global_file, templates)
    end
    return load_layout_templates(locations)
end

"""
    delete_layout_template(locations, name) -> Vector{LayoutTemplateState}

Remove the layout template `name` from every layer that stores it. Throws `ArgumentError`, with a message for the user,
when no layer stores a template of that name. Returns the templates afterwards, as `load_layout_templates` does.
"""
function delete_layout_template(locations::Locations, name::AbstractString)
    name = String(name)
    global_values = read_layout_templates_global(locations.global_file)
    local_values = read_layout_templates_local(locations.project)
    in_global = haskey(global_values, name)
    in_local = haskey(local_values, name)
    in_global || in_local || throw(ArgumentError("there is no layout template named \"$name\""))
    if in_global
        delete!(global_values, name)
        write_layout_templates_global(locations.global_file, global_values)
    end
    if in_local
        delete!(local_values, name)
        write_layout_templates_local(locations.project, local_values)
    end
    clear_default_tab!(locations, :layout, name)
    return load_layout_templates(locations)
end

end # module Settings
