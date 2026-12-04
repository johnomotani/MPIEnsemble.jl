"""
    Gui

Qt window for MPIEnsemble, built from the QML files in `qml/`. Qt is
initialised when the first QML engine is created, so loading this module
needs a display only when a window is opened.

Only one QML engine can exist per process: `run_single_repl` can open a
window once per Julia session. The window has tabs (`TabSet`). A REPL tab
shows one pane, and an MPI tab shows one pane per MPI rank. Each pane has an
id of its own (`TabView.id`), and `WindowState.views` maps pane ids to panes.
QML calls take a pane id, or a tab id for the tab bar, as their first argument,
and are dispatched through `pane_call` and `tab_call`.
"""
module Gui

using QML
import ..ReplSession
import ..ReplPane
import ..TabSet
import ..Settings
import ..RankEntry
import ..PaneLayout
import ..CombinedPanes
import ..MpiLauncher
import ..Resources
import ..RankSpec: split_command, shell_join, parse_rank_spec
using ..ReplSession: describe_exit, has_ended, is_started
using ..MPIEnsemble: check_tall_rows, check_rank_count, check_startup_count, check_startup_command
using ..VTParse: application_cursor, bracketed_paste
using ..KeyMap: key_bytes, paste_bytes, is_paste_chord
using ..PaneModel: follow_row, select_start!, select_extend!, select_extend_start!, select_end!,
    select_word!, select_line!, clear_selection!, selected_text, scroll_to_fraction!, page!,
    scroll_action, scroll_action!, scrollbar_state, user_scrolled!

export run_single_repl

const WINDOW_OPEN = Ref(false)

# Value of QClipboard::Selection, the mode of the PRIMARY selection.
const QT_CLIPBOARD_SELECTION = 1

# Lines appended to the logs per pass of the event loop, shared between all panes (see
# `TabSet.drain_fairly!`). Output beyond this waits for the next pass, so that the window stays
# responsive while a large output is being read.
const LINES_PER_TICK = 500

# Log entries read into the combined output per pass of the event loop, shared between the ranks of a tab (see
# `CombinedPanes.feed_logs!`). It exceeds `LINES_PER_TICK`, which bounds the lines that reach the logs in a pass,
# so the combined output keeps up with the ranks and works off the backlog of a tab that has just been switched
# to the combined mode.
const COMBINED_ENTRIES_PER_TICK = 2000

# Size of each MPI rank's terminal when its job starts, in characters. The first size reported by the
# rank's pane replaces it (see `ReplPane.size!`).
const RANK_ROWS = 24
const RANK_COLS = 80

"""
    TabView

The QML objects of one pane: the pane's rows as a model, and the properties that QML reads. `id` is the
pane's id, which QML uses in calls. `rank` is the MPI rank that the pane shows, or `nothing` for the pane of
a REPL tab. `ended_shown` is the ended state last reported in the tab bar (REPL tabs only). `failure` is the
error that stopped the pane's rank connection, or `nothing`. `killed` is true when the rank's job was killed
from the window while the rank had not ended (see `kill_mpi!`).
"""
mutable struct TabView
    const id::Int
    const session::ReplPane.State
    const model::Any
    const props::QML.JuliaPropertyMap
    const rank::Union{Nothing, Int}
    ended_shown::Bool
    failure::Any
    killed::Bool
end

# A rank group of an MPI tab: the combined output of some of its ranks, shown in a group pane in the groups mode (see
# `set_mode!`). `id` identifies the group for the window's calls, and is not reused in the tab. `ranks` are in increasing
# order, and the first of them is the primary rank of the group. `spec` is the rank specification that the group was
# added from (see `add_rank_group!`). `rows` is the model of the group pane's rows. `view` is
# the combined view that fills them, which exists while the tab has panes. `barriers` are the times of the input that
# ends a line, as in `MpiTab`. `props` holds the properties that the group pane reads: `selected` and `zoomed`.
mutable struct RankGroup
    const id::Int
    const title::String
    const ranks::Vector{Int}
    const spec::String
    const rows::Any
    view::Union{Nothing, CombinedPanes.CombinedView}
    const barriers::Vector{UInt64}
    const props::QML.JuliaPropertyMap
end

function RankGroup(id::Int, title::String, ranks::Vector{Int}, spec::String)
    props = QML.JuliaPropertyMap()
    props["label"] = ""
    props["selected"] = false
    props["zoomed"] = false
    props["endText"] = ""
    return RankGroup(id, title, ranks, spec, row_model(), nothing, UInt64[], props)
end

"""
    MpiTab(nranks, command = String[])

The state of an MPI tab. `views` holds one pane per rank, in rank order, once the job has started, and
`rank_panes` is the model of those panes that QML repeats. `props` holds the properties that QML reads for
the tab: `status`, `message`, `messageFailed`, `killable`, `panes` (true once the rank panes exist), `columns`
(the columns of the rank grid), `zoomed` and `single` (true while one rank pane fills the grid). They are set by the functions below, and are kept per tab.
`status` is `:starting`, `:running`, `:ended`, `:killed` or `:failed`, and `failure` holds the message of a
failed start. `:ended` means every rank has ended on its own, or a restart failed after the previous job
ended; `:killed` means the job was killed. Both can be restarted (see `restart_mpi!`). `job` is the
launcher of the job, and `task` is the task that starts it. A job that has been killed or has ended
keeps its `job` until it is restarted or the tab is closed. `result` is what that task produced:
the job, or the error that stopped the launch, or `nothing` while the launch is in progress. The event loop
turns the result into panes and state (see `finish_launch!`), so the task itself never touches the window.
`command` is the command that each rank runs, as arguments with the executable first, or empty for the default
command (see `MpiLauncher.launch`). It is kept for restarts. `props["command"]` shows it in the tab.
`selected` is the set of ranks whose Select boxes are checked; `toggle_rank!` adds or removes a rank, and
`reset_selection!` clears it, or ends a zoom when one is active. Input from the focused pane goes to the selected ranks, or to every rank when none is
selected (see `route_targets`). `zoomed` is
the rank that alone receives input and is shown, or `nothing`, and the other rank panes are hidden while a rank is
zoomed (see `show_selection!`). A zoom does not change `selected`, which takes effect when the zoom ends. The
`routing` property names the receiving ranks while they are fewer than all (see `routing_text`). `entry` is the
pane-number entry in progress (see `RankEntry`), or `nothing`, and `entry_error` is the message that its last Enter
or key gave, or `nothing`. Both are shown in the tab's bar (see `sync_entry_props!`).
`mode` is `:separate`, one pane per rank, `:combined`, or `:groups`, and `primary` is the rank that the combined mode compares
the others with (see `set_mode!` and `set_primary!`). In the combined mode, input goes to every rank, whatever the
selection or zoom are, and no rank pane is shown: the combined pane is, which shows the output of the primary rank
and the lines of the other ranks that differ from it. `combined` is its `CombinedPanes.CombinedView`, which exists
while the mode is combined and the ranks have panes, and `combined_rows` is the model of its rows, which QML shows.
Both settings are kept while the other mode is in use. In the groups mode, no rank pane is shown: the rank groups
(`groups`, in the order they were added, and `group_list`, the model that QML repeats) are shown instead, each as a
group pane of the combined output of its ranks. Input goes to the ranks given by `group_route_ranks`. The group
selection (`selected_groups`, the ids of the selected group panes) and the group zoom (`zoomed_group`, the id of
the zoomed group pane, or `nothing`) are kept separately from the rank selection and zoom, and reset_selection!
uses them in this mode.
"""
mutable struct MpiTab
    const nranks::Int
    const command::Vector{String}
    const views::Vector{TabView}
    const rank_panes::Any
    const props::QML.JuliaPropertyMap
    status::Symbol
    failure::Union{Nothing, String}
    job::Union{Nothing, MpiLauncher.Job}
    task::Union{Nothing, Task}
    result::Any
    const selected::Set{Int}
    zoomed::Union{Nothing, Int}
    entry::Union{Nothing, RankEntry.Entry}
    entry_error::Union{Nothing, String}
    mode::Symbol
    primary::Int
    const combined_rows::Any
    combined::Union{Nothing, CombinedPanes.CombinedView}
    # Times at which input that ends a line was sent in the combined mode (see `CombinedPanes.barrier!`), kept for
    # every combined view of the tab.
    const barriers::Vector{UInt64}
    # The rank groups of the tab, in the order they were added, and the model of them that QML repeats. `group_count`
    # is the number of groups ever added, which gives the next group's id.
    const groups::Vector{RankGroup}
    const group_list::Any
    group_count::Int
    # The ids of the group panes that are selected, and the id of the zoomed group pane, or `nothing`.
    const selected_groups::Set{Int}
    zoomed_group::Union{Nothing, Int}
    # The block that each rank pane occupies, indexed by rank + 1 (see `PaneLayout`), and whether the Rearrange panes
    # item is ticked. A pane can be moved or resized only while `rearranging` is true (see `check_rearrangeable`).
    layout::Vector{PaneLayout.Cell}
    rearranging::Bool
    # The blocks of the rank groups, in the order of `groups`, and the columns of their grid. Both are `nothing` and 1 until
    # a group is moved or resized, after which the blocks are kept here (see `group_grid`).
    group_layout::Union{Nothing, Vector{PaneLayout.Cell}}
    group_columns::Int
    # The number of columns of the rank grid. It grows as panes are moved or resized (see `PaneLayout.square_columns`).
    grid_columns::Int
end

# A model of the rows of a combined view or a group pane, with the role that QML reads.
function row_model()
    rows = QML.JuliaItemModel(String[], false)
    QML.addrole!(rows, "html", identity)
    return rows
end

function MpiTab(nranks::Int, command::Vector{String} = String[])
    props = QML.JuliaPropertyMap()
    props["status"] = ""
    props["message"] = ""
    props["messageFailed"] = false
    props["killable"] = false
    props["panes"] = false
    props["columns"] = rank_columns(nranks)
    props["zoomed"] = false
    props["single"] = false
    props["command"] = command_display(command)
    props["entry"] = ""
    props["entryError"] = ""
    props["routing"] = ""
    props["canReset"] = false
    props["canResetLayout"] = false
    props["combined"] = false
    props["combinedTitle"] = ""
    props["combinedEndText"] = ""
    props["groupMode"] = false
    props["groupZoomed"] = false
    props["rearranging"] = false
    props["groupColumns"] = 1
    group_list = QML.JuliaItemModel(RankGroup[], false)
    QML.addrole!(group_list, "groupId", g -> g.id)
    QML.addrole!(group_list, "groupRows", g -> QML.QVariant(g.rows))
    QML.addrole!(group_list, "groupProps", g -> QML.QVariant(g.props.propertymap))
    return MpiTab(nranks, command, TabView[], pane_model(), props, :starting, nothing, nothing, nothing, nothing,
        Set{Int}(), nothing, nothing, nothing, :separate, 0, row_model(), nothing, UInt64[], RankGroup[], group_list, 0,
        Set{Int}(), nothing, PaneLayout.default_layout(nranks, rank_columns(nranks)), false,
        nothing, 1, rank_columns(nranks))
end

# The command of an MPI tab as the tab shows it. The default command is named as such.
command_display(command::Vector{String}) = isempty(command) ? "julia -q (default)" : shell_join(command)

# State of the window. `views` maps the pane ids of the open panes to their views, and `closed_panes`
# holds the ids of the panes that were closed. `tab_rows` is the tab bar's model, and `mpi_tabs` is the
# model of the open MPI tabs, which QML repeats: each item is a `TabSet.Tab` whose state is an `MpiTab`.
# `repl_panes` is the model that QML repeats for the REPL panes. `props` holds the window's properties
# (see `WindowState`). `rank_count` is the start-up count given on the command line: `nothing`, `0` for a
# serial REPL tab, or the number of MPI ranks for an MPI tab. It opens the first tab at start-up (see
# `open_startup_tab!`). `closing` holds ids of tabs whose close was requested; they are closed by the event
# loop, not by the QML call. `failure` is the first error raised in a QML call, which the event loop
# rethrows. `offset` is where the fair drain of the panes starts next time (see `TabSet.drain_fairly!`).
# `launch_options` are keyword arguments for `MpiLauncher.launch`. `startup_command` is the command of the
# start-up MPI tab (empty for the default command). `props["lastCommand"]` is the command of the MPI tab opened
# last, as text, which the launch dialog starts with.
mutable struct WindowState
    const tabs::TabSet.Tabs
    const views::Dict{Int, TabView}
    const closed_panes::Set{Int}
    const tab_rows::Any
    const repl_panes::Any
    const mpi_tabs::Any
    const props::QML.JuliaPropertyMap
    const tall_rows::Union{Nothing, Int}
    const startup_input::String
    const launch_options::NamedTuple
    const rank_count::Union{Nothing, Int}
    const startup_command::Vector{String}
    startup_pending::Bool
    const closing::Vector{Int}
    failure::Any
    offset::Int
    next_pane_id::Int
    # `locations` holds the settings files, and `shortcuts` the effective shortcut of each action (see `Settings`).
    const locations::Settings.Locations
    shortcuts::Dict{Symbol, Settings.ShortcutState}
    # The appearance settings, which are read when the window opens (see `Settings.load_appearance`).
    appearance::Settings.AppearanceState
    # The group templates in the settings files, sorted by name, and the model of their names that the Mode menu
    # repeats (see `reload_group_templates!`).
    group_templates::Vector{Settings.GroupTemplateState}
    const template_list::Any
    # The layout templates in the settings files, sorted by name, and the model of their names that the Rearrange menu
    # repeats (see `reload_layout_templates!`).
    layout_templates::Vector{Settings.LayoutTemplateState}
    const layout_template_list::Any
    # The choices of the Appearance dialog's default tab mode, which repeat the templates of both kinds (see
    # `reload_default_tab_choices!`).
    const default_tab_list::Any
    # The base font size of this window in pixels. It starts at the default font size and is changed only by the
    # Appearance dialog, and it is not stored (see `set_font_size!`).
    font_size::Int
end

# One choice of the Appearance dialog's default tab mode: the `label` shown and the `value` that the setting stores.
struct DefaultTabChoice
    label::String
    value::String
end

function WindowState(startup_input::AbstractString, tall_rows::Union{Nothing, Int},
        rank_count::Union{Nothing, Int}; launch_options::NamedTuple = NamedTuple(), command::Vector{String} = String[],
        locations::Settings.Locations = Settings.Locations())
    props = QML.JuliaPropertyMap()
    props["selected"] = 0
    props["selectedPane"] = 0
    props["closeRequest"] = 0
    # `askLaunch` is true while the window has no tab yet, and the launch dialog is to be shown at start-up.
    props["askLaunch"] = rank_count === nothing
    # `lastRanks` is the rank count of the MPI tab opened last, or 0. The launch dialog starts with it, and
    # with 0 it starts at "Serial Julia REPL".
    props["lastRanks"] = rank_count === nothing ? 0 : rank_count
    # `lastCommand` is the text of the command of the MPI tab opened last, which the launch dialog starts with.
    props["lastCommand"] = shell_join(command)
    # The Mode menu's state for the selected tab (see `sync_mode_props!`).
    props["modeEnabled"] = false
    props["mode"] = "separate"
    props["primaryRank"] = 0
    props["primaryCount"] = 0
    props["hasGroups"] = false
    props["hasGroupTemplates"] = false
    props["hasLayoutTemplates"] = false
    props["rearranging"] = false
    rows = QML.JuliaItemModel(TabSet.Tab[], false)
    QML.addrole!(rows, "tabId", t -> t.id)
    QML.addrole!(rows, "tabTitle", t -> TabSet.tab_label(t, tab_ended(t)))
    QML.addrole!(rows, "ended", tab_ended)
    win = WindowState(TabSet.Tabs(), Dict{Int, TabView}(), Set{Int}(), rows, pane_model(), mpi_tab_model(),
        props, tall_rows, String(startup_input), launch_options, rank_count, command, true, Int[], nothing, 0, 1,
        locations, Settings.default_shortcuts(), Settings.default_appearance(), Settings.GroupTemplateState[],
        template_list(), Settings.LayoutTemplateState[], layout_template_list(), default_tab_list(),
        Settings.APPEARANCE_DEFAULT_FONT_SIZE)
    sync_shortcut_props!(win)
    sync_appearance_props!(win)
    sync_font_props!(win)
    return win
end

# The model of the open MPI tabs that QML repeats. The roles are the required properties of MpiTabView.qml.
function mpi_tab_model()
    model = QML.JuliaItemModel(TabSet.Tab[], false)
    QML.addrole!(model, "tabId", t -> t.id)
    QML.addrole!(model, "rankModel", t -> QML.QVariant(t.state.rank_panes))
    QML.addrole!(model, "mpiProps", t -> QML.QVariant(t.state.props.propertymap))
    QML.addrole!(model, "combinedModel", t -> QML.QVariant(t.state.combined_rows))
    QML.addrole!(model, "groupModel", t -> QML.QVariant(t.state.group_list))
    return model
end

# The model of panes that QML repeats. Each item is a `TabView`, and its roles are the required properties
# of Pane.qml.
function pane_model()
    model = QML.JuliaItemModel(TabView[], false)
    QML.addrole!(model, "paneId", v -> v.id)
    QML.addrole!(model, "rowModel", v -> QML.QVariant(v.model))
    QML.addrole!(model, "props", v -> QML.QVariant(v.props.propertymap))
    return model
end

# Whether the REPL of a REPL tab has ended. An MPI tab has no REPL of its own, so it has not ended.
tab_ended(tab::TabSet.Tab) = tab.kind === :repl && has_ended(tab.state.session.repl)

# The panes of a tab: the one pane of a REPL tab, or the rank panes of an MPI tab.
tab_views(tab::TabSet.Tab) = tab.kind === :mpi ? tab.state.views : (tab.state,)

# Number of columns of the rank grid: the smallest integer whose square is at least `nranks`.
rank_columns(nranks::Integer) = isqrt(nranks - 1) + 1

# A new pane's view, with the next pane id. `start` is called with the `changed` callback, which the pane
# calls when its rows are refilled while it is visible, and returns the pane's `ReplPane.State`. `rank` is
# the MPI rank that the pane shows, or `nothing`. The view is registered in `win.views`.
function new_view(win::WindowState, start::Function; rank::Union{Nothing, Int} = nothing)
    id = win.next_pane_id
    win.next_pane_id += 1
    props = QML.JuliaPropertyMap()
    props["follow"] = true
    props["target"] = 0
    props["refill"] = 0
    props["thumbTop"] = 0.0
    props["thumbSize"] = 1.0
    props["ended"] = false
    props["exitText"] = ""
    props["rankLabel"] = rank === nothing ? "" : string(rank)
    props["selected"] = false
    props["dimmed"] = false
    props["zoomed"] = false
    props["zoomHidden"] = false
    owner = Ref{Any}(nothing)
    session = start(() -> publish_rows!(owner[]))
    model = QML.JuliaItemModel(session.pane.rows, false)
    QML.addrole!(model, "html", identity)
    QML.get_julia_data(model).values[] === session.pane.rows || error("the item model does not wrap the pane rows")
    view = TabView(id, session, model, props, rank, false, nothing, false)
    owner[] = view
    win.views[id] = view
    return view
end

# Remove a closed pane from `win.views` and from the model that QML repeats for it.
function remove_view!(win::WindowState, view::TabView, panes)
    delete!(win.views, view.id)
    push!(win.closed_panes, view.id)
    i = findfirst(v -> v === view, Base.values(panes)[])
    i === nothing && error("pane $(view.id) is not in its model")
    delete!(panes, i)
    return nothing
end

# The pane's matrix keeps its size and identity, so each refill is one `dataChanged`.
function publish_rows!(view::TabView)
    QML.emit_data_changed(view.model, 1, 1, size(view.session.pane.rows, 1), 1)
    return nothing
end

# Set the properties read by QML for the pane. Nothing is set for a hidden pane: its properties are set
# when it is shown. `refill` is set last: QML moves the view when it changes, and must then see the
# current `follow`, `target` and scrollbar thumb.
function sync_props!(view::TabView)
    st = view.session
    st.visible || return nothing
    pane = st.pane
    p = view.props
    follow = pane.follow
    follow == p["follow"] || (p["follow"] = follow)
    target = follow_row(pane)
    target == p["target"] || (p["target"] = target)
    thumb_top, thumb_size = scrollbar_state(pane)
    thumb_top == p["thumbTop"] || (p["thumbTop"] = thumb_top)
    thumb_size == p["thumbSize"] || (p["thumbSize"] = thumb_size)
    ended = rank_ended(view)
    ended == p["ended"] || (p["ended"] = ended)
    exit_text = ended ? end_text(view) : ""
    exit_text == p["exitText"] || (p["exitText"] = exit_text)
    if st.refilled
        p["refill"] = p["refill"] + 1
        st.refilled = false
    end
    return nothing
end

# Whether a rank's pane has ended: its connection failed, its job was killed, or its command has exited.
rank_ended(view::TabView) = view.failure !== nothing || view.killed || has_ended(view.session.repl)

# The restart note of an ended rank. A rank cannot be restarted on its own: its whole job must restart.
const RANK_RESTART_NOTE = "Restarting needs the whole MPI job to restart."

# A sentence saying how the rank of an ended pane ended: its connection failed, its job was killed, or its
# command exited.
function rank_end_clause(view::TabView)
    view.failure === nothing || return "Rank $(view.rank) failed: $(sprint(showerror, view.failure))"
    view.killed && return "Rank $(view.rank) ended: the MPI job was killed."
    return "Rank $(view.rank) ended: $(describe_exit(view.session.repl.exit; rank = true))."
end

# The text of the prompt at the bottom of an ended pane. A rank whose connection failed has no restart note.
function end_text(view::TabView)
    view.rank === nothing && return describe_exit(view.session.repl.exit)
    view.failure === nothing || return rank_end_clause(view)
    return rank_end_clause(view) * " " * RANK_RESTART_NOTE
end

# The text of the banner at the bottom of a combined or group pane that shows `views`: one sentence for each of
# their ranks that has ended, then the restart note once. It is "" when none of them has ended.
function ranks_end_text(views)
    ended = [view for view in views if rank_ended(view)]
    isempty(ended) && return ""
    return join((rank_end_clause(view) for view in ended), " ") * " " * RANK_RESTART_NOTE
end

# Set the banner properties of the combined pane and of each group pane of `mpi`, when they change. A group pane
# shows the ranks of its group; the combined pane shows every rank. Nothing is set before the ranks have panes.
function sync_end_props!(mpi::MpiTab)
    isempty(mpi.views) && return nothing
    combined_text = ranks_end_text(mpi.views)
    combined_text == mpi.props["combinedEndText"] || (mpi.props["combinedEndText"] = combined_text)
    for group in mpi.groups
        text = ranks_end_text(group_views(mpi, group))
        text == group.props["endText"] || (group.props["endText"] = text)
    end
    return nothing
end

# Julia runs the finalizers of the property maps when the process exits. A finalizer deletes the map's keys,
# and deleting a key clears the QML property that reads it, so the bindings that are still in the engine would
# evaluate against cleared values. Destroying the engine before the finalizers run leaves no bindings to evaluate.
const QML_TEARDOWN_REGISTERED = Ref(false)

function register_qml_teardown!()
    QML_TEARDOWN_REGISTERED[] && return nothing
    QML_TEARDOWN_REGISTERED[] = true
    atexit(destroy_qml_engine)
    return nothing
end

# The shutdown sequence that QML.jl's `exec_async` runs when its event loop ends.
function destroy_qml_engine()
    QML.quit(QML.get_qmlengine())
    QML.quit()
    QML.cleanup()
    QML.process_events()
    return nothing
end

"""
    run_single_repl(; startup_input = "", tall_rows = nothing, rank_count = nothing, command = String[])

Open the window and run the Qt event loop on the calling thread until the window is closed. Must be called
from the main thread, not from an `@async` task. Throws an error if a window is already open in this process.
The shortcuts and the appearance settings are read from the settings files before the window opens (see
`Settings`). A settings file that cannot be read, or holds an invalid value, throws `Settings.SettingsError` and
no window opens.

`rank_count` sets the window's only tab at start-up. `0` opens a serial Julia REPL tab, and a positive integer
opens an MPI tab that launches that many ranks, each running `command` (see `open_mpi_tab!`). Empty `command`
runs the default command. A command needs a positive `rank_count`. With a positive count, the window has no
REPL tab until one is opened with "+". With `nothing`, the window has no tab at start-up and first shows a modal
launch dialog, which asks for the first tab. The dialog offers "Serial Julia REPL", which opens a REPL tab, or
"MPI with N ranks", which opens an MPI tab with N ranks, where N is a whole number of 1 or more. Cancel, or
Escape, closes the window, and this function then returns. An invalid `rank_count` throws `ArgumentError`.

Each REPL tab is an independent REPL with its own pane, output, scrollback, selection, scrollbar and restart
prompt. The tab bar at the top of the window lists the tabs as "Julia 1", "Julia 2", and so on, in the
order they were opened; the number is never reused in the window. The first MPI tab is titled "MPI", and later
ones "MPI 2", "MPI 3", and so on. The "+" button opens the launch dialog again. Its result is a new tab, a REPL
tab or an MPI tab, which is selected. Cancel then adds no tab. A window may hold any number of MPI tabs at once,
each with its own job. The close button of a tab, or a middle-click on it, closes the tab and ends its
REPL. The tab to its right is then selected, or the tab to its left if there is none. Closing the last tab closes
the window. A tab whose REPL has ended is labelled "(ended)" and its title is dimmed. Only the selected
tab is shown and takes keyboard input, but the other tabs keep running, and their output is read while
they are hidden. Each tab keeps its scroll position while hidden. Closing the window ends every tab's REPL.

The window starts `julia -q --startup-file=no` in a pseudo-terminal, sized to the pane. When the
first `julia> ` prompt appears, `startup_input` is written to the pseudo-terminal, as if typed. Use
`"\\r"` at the end of each line to submit it. Only the first REPL tab opened in the window receives
`startup_input`.

With `tall_rows = nothing` (the default), the pseudo-terminal has as many rows as the pane. An
integer `tall_rows` gives the pseudo-terminal and the screen model `max(tall_rows, rows that fit the
pane)` rows, so that a multi-line input taller than the pane stays on the child's screen and can be
edited from its first line. The pane then shows a viewport onto that screen and the log. Resizing the
window changes only the columns, unless the pane grows taller than `tall_rows`. Side effect: the
child's `displaysize` reports the tall row count, not the pane height, so programs that use the
terminal height, such as the REPL's output truncation, see the tall count. Throws `ArgumentError` if
`tall_rows` is neither `nothing` nor a positive integer.

A vertical scrollbar at the right of the pane shows where the view is in the whole output, which may
be far longer than the pane's matrix of rows: the thumb's position and size are fractions of the whole
sequence, and dragging the thumb sets the view by fraction. A click on the track above or below the
thumb moves the view by one page. Shift+PageUp and Shift+PageDown move the view by one page, and
Ctrl+Home and Ctrl+End move to the top of the output and to the bottom (resuming following). These
keys are not sent to the child.

Left-button drags, double-clicks and triple-clicks in the pane select text. The selection is highlighted
and its text becomes the PRIMARY selection. With a selection, a Shift-click or Shift-drag moves its
active end and keeps the other end fixed. Selecting sends nothing to the session. Key presses in the
pane clear the highlight, except the jump keys, but not the PRIMARY selection; pressing Shift alone
does not clear it. See `PaneModel` for the selection model.

Key presses in the pane are sent to the session as bytes (see `KeyMap`). Ctrl+Shift+V pastes the
clipboard, using bracketed paste when the child has enabled it. Typing returns the pane to the
bottom of the output. Once the child has exited, a prompt at the bottom of the pane says how it ended and
offers to restart it, with the Restart button or Return. Restarting starts a new REPL in the same pane,
after a separator in the output. The output stays visible and selectable while the prompt is shown, and
input is ignored.

Each log line is one row of the pane: a line wider than the pane is cut off at its right edge.

Each MPI tab has a Kill MPI button while its job can be killed. After confirmation in a dialog, the job is
killed at once, and each rank that had not ended shows that its job was killed. The rank panes stay in the
tab with their output, and refuse input. When every rank has ended on its own, or the job was killed, the
tab offers a Restart MPI button, which starts a new job with the same number of ranks in the same panes.
Each pane keeps its output, and the new session's output follows it. Killing, restarting or closing one MPI
tab does not affect the jobs of the other tabs.

An error from a tab's reader or writer task, or from a QML call, is rethrown by this function once the
window has closed. The error of a rank's connection is shown in that rank's pane and printed to standard
error instead, and the other panes keep working.

Each rank pane has a Zoom button. Zooming a rank makes its pane fill its MPI tab and hides the other rank panes
of that tab, which keep receiving and buffering their output. While the rank is zoomed, keys and pastes go only
to it. The selection is kept, and takes effect again when the zoom ends, by a second click on the Zoom button.
The zoom survives a Kill MPI, a restart, and a change of tab. Each MPI tab has its own zoom and selection.
"""
function run_single_repl(; startup_input::AbstractString = "", tall_rows = nothing, rank_count = nothing,
        command = String[])
    tall = check_tall_rows(tall_rows)
    ranks = check_startup_count(rank_count)
    cmd = check_startup_command(command, ranks)
    WINDOW_OPEN[] && error("the MPIEnsemble window is already open in this process")
    win = WindowState(startup_input, tall, ranks; command = cmd)
    reload_shortcuts!(win)
    reload_appearance!(win)
    set_font_size!(win, win.appearance.font_size.value)
    reload_group_templates!(win)
    reload_layout_templates!(win)
    register_functions!(win)
    WINDOW_OPEN[] = true
    try
        QML.loadqml(Resources.resource_path("qml", "Main.qml");tabModel = win.tab_rows, replModel = win.repl_panes, mpiTabs = win.mpi_tabs,
            windowProps = win.props, templateList = win.template_list,
            layoutTemplateList = win.layout_template_list, defaultTabList = win.default_tab_list)
        register_qml_teardown!()
        open_startup_tab!(win)
        run_loop!(win)
    finally
        WINDOW_OPEN[] = false
        shutdown!(win)
    end
    return nothing
end

# Each QML function is registered once. Functions that take a pane id run `pane_call`, and those that
# take a tab id run `tab_call`.
function register_functions!(win::WindowState)
    QML.qmlfunction("windowClosed", () -> (WINDOW_OPEN[] = false; nothing))
    QML.qmlfunction("launchSerial", () -> guarded(() -> launch_serial!(win), win, nothing))
    QML.qmlfunction("launchMpi", (n, text) -> guarded(() -> launch_mpi!(win, Int(n), String(text)), win, nothing))
    QML.qmlfunction("commandError", text -> command_error(String(text)))
    QML.qmlfunction("cancelLaunch", () -> guarded(() -> cancel_launch!(win), win, nothing))
    QML.qmlfunction("selectTab", id -> tab_call(tab_id -> select_tab!(win, tab_id), win, id, nothing))
    QML.qmlfunction("closeTab", id -> tab_call(tab_id -> request_close!(win, tab_id), win, id, nothing))
    QML.qmlfunction("paneSized", (id, w, h, cw, ch) ->
        pane_call(view -> pane_sized!(view, w, h, cw, ch), win, id, nothing; hidden_ok = true))
    QML.qmlfunction("userScrolled", (id, first, count, at_end) ->
        pane_call(view -> scrolled!(view, first, count, at_end), win, id, 0; hidden_ok = true))
    QML.qmlfunction("scrollToFraction", (id, f) ->
        pane_call(view -> view_op!(view, p -> scroll_to_fraction!(p, Float64(f))), win, id, 0))
    QML.qmlfunction("pageView", (id, dir) -> pane_call(view -> view_op!(view, p -> page!(p, Int(dir))), win, id, 0))
    QML.qmlfunction("scrollKey", (id, key, modifiers) -> pane_call(view -> scroll_key!(view, key, modifiers), win, id, -1))
    # Text from QML arrives as a QString, whose code units are UTF-16. It is converted to a String
    # here, so that the bytes sent are UTF-8.
    QML.qmlfunction("keyPressed", (id, key, text, modifiers) ->
        pane_call(view -> key_input!(win, view, key, String(text), modifiers), win, id, false))
    QML.qmlfunction("isPasteChord", (key, modifiers) -> is_paste_chord(Int(key), Int(modifiers)))
    QML.qmlfunction("pasteText", (id, text) ->
        pane_call(view -> paste_input!(win, view, String(text)), win, id, false))
    QML.qmlfunction("selectionStart", (id, slot, col) ->
        pane_call(view -> selection_op!(view, p -> select_start!(p, Int(slot), Int(col))), win, id, nothing))
    QML.qmlfunction("selectionExtendStart", (id, slot, col) ->
        pane_call(view -> selection_op!(view, p -> select_extend_start!(p, Int(slot), Int(col))), win, id, nothing))
    QML.qmlfunction("selectionExtend", (id, slot, col) ->
        pane_call(view -> selection_op!(view, p -> select_extend!(p, Int(slot), Int(col))), win, id, nothing))
    QML.qmlfunction("selectionEnd", id -> pane_call(view -> selection_end!(view), win, id, nothing))
    # Middle-button pastes: Julia reads PRIMARY itself, so the text does not pass through QML.
    QML.qmlfunction("pasteSelection", id ->
        pane_call(view -> paste_input!(win, view, primary_selection_text()), win, id, false))
    QML.qmlfunction("combinedPasteSelection", id ->
        tab_call(tab_id -> combined_paste!(win, tab_id, primary_selection_text()), win, id, false))
    QML.qmlfunction("groupPasteSelection", (id, group_id) ->
        tab_call(tab_id -> group_paste!(win, tab_id, Int(group_id), primary_selection_text()), win, id, false))
    # The selection of the combined pane (`group_id` -1) or of a group pane of the MPI tab `id` (see `row_selection_op!`).
    QML.qmlfunction("rowSelectStart", (id, group_id, row, col) -> tab_call(tab_id ->
        row_selection_op!(win, tab_id, Int(group_id), view -> CombinedPanes.row_select_start!(view, row, col)),
        win, id, nothing))
    QML.qmlfunction("rowSelectExtend", (id, group_id, row, col) -> tab_call(tab_id ->
        row_selection_op!(win, tab_id, Int(group_id), view -> CombinedPanes.row_select_extend!(view, row, col)),
        win, id, nothing))
    QML.qmlfunction("rowSelectWord", (id, group_id, row, col) -> tab_call(tab_id ->
        row_selection_op!(win, tab_id, Int(group_id), view -> CombinedPanes.row_select_word!(view, row, col)),
        win, id, nothing))
    QML.qmlfunction("rowSelectLine", (id, group_id, row) -> tab_call(tab_id ->
        row_selection_op!(win, tab_id, Int(group_id), view -> CombinedPanes.row_select_line!(view, row)),
        win, id, nothing))
    QML.qmlfunction("rowSelectEnd", (id, group_id) -> tab_call(tab_id ->
        finish_row_selection!(win, tab_id, Int(group_id)), win, id, nothing))
    QML.qmlfunction("rowSelectClear", (id, group_id) -> tab_call(tab_id ->
        row_selection_op!(win, tab_id, Int(group_id), CombinedPanes.row_clear_selection!), win, id, nothing))
    QML.qmlfunction("selectWord", (id, slot, col) ->
        pane_call(view -> selection_end_op!(view, p -> select_word!(p, Int(slot), Int(col))), win, id, nothing))
    QML.qmlfunction("selectLine", (id, slot) ->
        pane_call(view -> selection_end_op!(view, p -> select_line!(p, Int(slot))), win, id, nothing))
    QML.qmlfunction("clearSelection", id -> pane_call(view -> selection_op!(view, clear_selection!), win, id, nothing))
    QML.qmlfunction("restartSession", id -> pane_call(restart_session!, win, id, nothing))
    QML.qmlfunction("killMpi", id -> tab_call(tab_id -> kill_mpi!(win, tab_id), win, id, nothing))
    QML.qmlfunction("restartMpi", id -> tab_call(tab_id -> restart_mpi!(win, tab_id), win, id, nothing))
    QML.qmlfunction("toggleRank", id -> pane_call(view -> toggle_rank_pane!(win, view), win, id, nothing))
    QML.qmlfunction("toggleZoom", id -> pane_call(view -> toggle_zoom_pane!(win, view), win, id, nothing))
    QML.qmlfunction("resetSelection", id -> tab_call(tab_id -> reset_selection_tab!(win, tab_id), win, id, nothing))
    QML.qmlfunction("resetLayout", id -> tab_call(tab_id -> reset_layout_tab!(win, tab_id), win, id, nothing))
    QML.qmlfunction("setMode", (id, mode) -> tab_call(tab_id -> set_mode_tab!(win, tab_id, String(mode)), win, id, nothing))
    QML.qmlfunction("setRearranging", (id, on) ->
        tab_call(tab_id -> set_rearranging_tab!(win, tab_id, Bool(on)), win, id, nothing))
    QML.qmlfunction("resizeRank", (id, rank, rows, cols) -> tab_call(tab_id ->
        resize_rank!(mpi_state(win, tab_id, "a rank pane"), Int(rank), Int(rows), Int(cols)), win, id, nothing))
    QML.qmlfunction("moveRank", (id, rank, target) -> tab_call(tab_id ->
        move_rank!(mpi_state(win, tab_id, "a rank pane"), Int(rank), Int(target)), win, id, nothing))
    QML.qmlfunction("resizeGroup", (id, group_id, rows, cols) -> tab_call(tab_id ->
        resize_group!(mpi_state(win, tab_id, "a group pane"), Int(group_id), Int(rows), Int(cols)), win, id, nothing))
    QML.qmlfunction("moveGroup", (id, group_id, target) -> tab_call(tab_id ->
        move_group!(mpi_state(win, tab_id, "a group pane"), Int(group_id), Int(target)), win, id, nothing))
    QML.qmlfunction("moveRankTo", (id, rank, row, col) -> tab_call(tab_id ->
        move_rank_to!(mpi_state(win, tab_id, "a rank pane"), Int(rank), Int(row), Int(col)), win, id, nothing))
    QML.qmlfunction("moveGroupTo", (id, group_id, row, col) -> tab_call(tab_id ->
        move_group_to!(mpi_state(win, tab_id, "a group pane"), Int(group_id), Int(row), Int(col)), win, id, nothing))
    QML.qmlfunction("setPrimaryRank", (id, text) ->
        tab_call(tab_id -> set_primary_tab!(win, tab_id, String(text)), win, id, "the tab has closed"))
    QML.qmlfunction("combinedKey", (id, key, text, modifiers) ->
        tab_call(tab_id -> combined_key!(win, tab_id, key, String(text), modifiers), win, id, false))
    QML.qmlfunction("combinedPaste", (id, text) ->
        tab_call(tab_id -> combined_paste!(win, tab_id, String(text)), win, id, false))
    QML.qmlfunction("combinedSized", (id, w, h, cw, ch) ->
        tab_call(tab_id -> combined_sized!(win, tab_id, w, h, cw, ch), win, id, nothing))
    QML.qmlfunction("shortcutKey", (id, key, modifiers) ->
        pane_call(view -> shortcut_key_pane!(win, view, Int(key), Int(modifiers)), win, id, false))
    QML.qmlfunction("openShortcuts", () -> guarded(() -> shortcut_dialog_open!(win), win, "unexpected error"))
    QML.qmlfunction("captureShortcut", (key, modifiers) ->
        guarded(() -> capture_key_result(key, modifiers), win, "error:unexpected error"))
    QML.qmlfunction("applyShortcuts", rows -> guarded(() -> shortcut_dialog_apply!(win, String(rows)), win,
        "unexpected error"))
    QML.qmlfunction("addRankGroup", (id, text) -> guarded(
        () -> add_rank_group!(win, Int(id), String(text)), win, "unexpected error"))
    QML.qmlfunction("groupKey", (id, group_id, key, text, modifiers) -> guarded(
        () -> group_key!(win, Int(id), Int(group_id), key, String(text), modifiers), win, false))
    QML.qmlfunction("groupPaste", (id, group_id, text) -> guarded(
        () -> group_paste!(win, Int(id), Int(group_id), String(text)), win, false))
    QML.qmlfunction("removeRankGroup", (id, group_id) -> guarded(
        () -> remove_rank_group!(win, Int(id), Int(group_id)), win, nothing))
    QML.qmlfunction("groupShortcutKey", (id, group_id, key, modifiers) -> guarded(
        () -> group_shortcut_key!(win, Int(id), Int(group_id), key, modifiers), win, false))
    QML.qmlfunction("toggleGroupSelection", (id, group_id) -> guarded(
        () -> toggle_group_selection_tab!(win, Int(id), Int(group_id)), win, nothing))
    QML.qmlfunction("toggleGroupZoom", (id, group_id) -> guarded(
        () -> toggle_group_zoom_tab!(win, Int(id), Int(group_id)), win, nothing))
    QML.qmlfunction("rankSpecPreview", (id, text) -> guarded(
        () -> rank_spec_preview(win, Int(id), String(text)), win, "error:unexpected error"))
    QML.qmlfunction("defaultTemplateName", () -> guarded(() -> default_group_template_name(win), win, ""))
    QML.qmlfunction("saveGroupTemplate", (id, name, local_layer) -> guarded(
        () -> save_group_template!(win, Int(id), String(name), Bool(local_layer)), win, "unexpected error"))
    QML.qmlfunction("selectGroupTemplate", (id, name) -> guarded(
        () -> select_group_template!(win, Int(id), String(name)), win, "unexpected error"))
    QML.qmlfunction("deleteGroupTemplate", name -> guarded(
        () -> delete_group_template!(win, String(name)), win, "unexpected error"))
    QML.qmlfunction("defaultLayoutTemplateName", () -> guarded(() -> default_layout_template_name(win), win, ""))
    QML.qmlfunction("saveLayoutTemplate", (id, name, local_layer) -> guarded(
        () -> save_layout_template!(win, Int(id), String(name), Bool(local_layer)), win, "unexpected error"))
    QML.qmlfunction("selectLayoutTemplate", (id, name) -> guarded(
        () -> select_layout_template!(win, Int(id), String(name)), win, "unexpected error"))
    QML.qmlfunction("deleteLayoutTemplate", name -> guarded(
        () -> delete_layout_template!(win, String(name)), win, "unexpected error"))
    QML.qmlfunction("openAppearance", () -> guarded(() -> appearance_dialog_open!(win), win, "unexpected error"))
    QML.qmlfunction("applyAppearance", (maximise, maximise_local, width, height, size_local, default_tab,
            default_tab_local, font_size, font_size_local, window_font_size) -> guarded(() -> appearance_dialog_apply!(
            win, Bool(maximise), Bool(maximise_local), String(width), String(height), Bool(size_local),
            String(default_tab), Bool(default_tab_local), String(font_size), Bool(font_size_local),
            String(window_font_size)), win, "unexpected error"))
    return nothing
end

# Run `f` for the open tab `id`, which is given its id. Returns `default` for a tab that has been closed:
# a QML event queued before the close can still arrive. An id that was never a tab of this window is
# an error.
function tab_call(f, win::WindowState, id, default)
    return guarded(() -> begin
        if !TabSet.is_open(win.tabs, Int(id))
            TabSet.check_closed(win.tabs, Int(id))
            return default
        end
        return f(Int(id))
    end, win, default)
end

# Run `f` for the pane `id`, which is given its view. Returns `default` for a pane that has been closed,
# as `tab_call` does. A hidden pane is neither refilled nor sized, so an event for it is an error, unless
# `hidden_ok` is set: the scroll and size events that QML can send just after the pane has been hidden
# return `default` instead.
function pane_call(f, win::WindowState, id, default; hidden_ok::Bool = false)
    return guarded(() -> begin
        view = get(win.views, Int(id), nothing)
        if view === nothing
            Int(id) in win.closed_panes || error("pane $id is neither open nor closed in this window")
            return default
        end
        if !view.session.visible
            hidden_ok && return default
            error("event for pane $id, whose pane is hidden")
        end
        return f(view)
    end, win, default)
end

# Run `f`, and keep the first error for the event loop. The QML call then returns `default`.
function guarded(f, win::WindowState, default)
    try
        return f()
    catch e
        win.failure === nothing && (win.failure = CapturedException(e, catch_backtrace()))
        return default
    end
end

function run_loop!(win::WindowState)
    while WINDOW_OPEN[]
        QML.process_events()
        check_failure!(win)
        service!(win)
        check_failure!(win)
        sleep(0.005)
    end
    return nothing
end

check_failure!(win::WindowState) = win.failure === nothing || throw(win.failure)

# One pass of the event loop: close the tabs that were asked to close, take the results of MPI launches,
# then feed the output of every pane of every tab, sharing `LINES_PER_TICK` lines between all of them.
function service!(win::WindowState)
    while !isempty(win.closing)
        id = popfirst!(win.closing)
        TabSet.is_open(win.tabs, id) && close_tab!(win, id)
    end
    for tab in win.tabs.tabs
        tab.kind === :mpi && finish_launch!(win, tab.state)
    end
    win.offset = TabSet.drain_fairly!((view, limit) -> feed_view!(win, view, limit), open_views(win),
        LINES_PER_TICK, win.offset)
    # Ranks end while their output is fed, so whether the job has ended is checked afterwards.
    for tab in win.tabs.tabs
        tab.kind === :mpi || continue
        update_job_state!(tab.state)
        service_combined!(tab.state)
        service_groups!(tab.state)
        sync_end_props!(tab.state)
    end
    return nothing
end

# The panes of the open tabs, in tab order: the pane of each REPL tab, and the rank panes of each MPI tab.
function open_views(win::WindowState)
    views = TabView[]
    for tab in win.tabs.tabs
        append!(views, tab_views(tab))
    end
    return views
end

# Feed one pane, and return the number of lines fed. A rank pane is fed by `feed_rank!`. A REPL tab's pane
# is fed here, and its ended state is reported in the tab bar.
function feed_view!(win::WindowState, view::TabView, limit::Int)
    view.rank === nothing || return feed_rank!(view, limit)
    lines = ReplPane.feed!(view.session, limit)
    sync_props!(view)
    ended = has_ended(view.session.repl)
    if ended != view.ended_shown
        view.ended_shown = ended
        i = findfirst(t -> t.kind === :repl && t.state === view, win.tabs.tabs)
        i === nothing && error("pane $(view.id) is not the pane of an open REPL tab")
        QML.emit_data_changed(win.tab_rows, i, 1, i, 1)
    end
    return lines
end

# Feed one rank's pane. An error from the rank's connection, such as its wrapper closing the socket
# without an EXIT frame, is kept as the pane's failure: it is shown in the pane and printed, and the pane
# is not fed again. The other panes are not affected.
function feed_rank!(view::TabView, limit::Int)
    view.failure === nothing || return 0
    lines = try
        ReplPane.feed!(view.session, limit)
    catch e
        view.failure = e
        println(stderr, end_text(view))
        sync_props!(view)
        return 0
    end
    sync_props!(view)
    return lines
end

# Add a REPL tab at the end and select it. The startup input goes to the first REPL tab only.
function new_tab!(win::WindowState)
    startup = win.startup_pending ? win.startup_input : ""
    win.startup_pending = false
    view = new_view(win, changed -> ReplPane.State(ReplSession.julia_repl_command(), startup, win.tall_rows; changed))
    tab = TabSet.open!(win.tabs, :repl, view)
    show_selection!(win)
    push!(win.tab_rows, tab)
    push!(win.repl_panes, view)
    return nothing
end

function select_tab!(win::WindowState, id::Int)
    TabSet.select!(win.tabs, id)
    show_selection!(win)
    return nothing
end

# The selected tab, or `nothing` when no tab is open.
function selected_tab(win::WindowState)
    id = TabSet.selected_id(win.tabs)
    id == 0 && return nothing
    return win.tabs.tabs[TabSet.index_of(win.tabs, id)]
end

# Make the panes of the selected tab visible and those of every other tab hidden, and tell QML which tab
# is selected (`selected`, which an MPI tab compares with its own id). While one rank of an MPI tab is shown alone (see `shown_rank`), its other rank panes are hidden as well. Each rank pane
# has the props `zoomed` and `zoomHidden`, which QML reads for its zoom button and its visibility: they are
# set here, for every pane, so that a pane which is hidden by the zoom is hidden in QML too. A pane's
# visibility is set before the properties that QML binds to it change, so that a pane which QML creates or
# shows finds itself visible.
function show_selection!(win::WindowState)
    current = TabSet.selected_id(win.tabs)
    for tab in win.tabs.tabs
        shown = tab.id == current
        mpi = tab.kind === :mpi ? tab.state : nothing
        if mpi !== nothing
            update_combined!(mpi)
            mpi.props["zoomed"] = mpi.zoomed !== nothing
            single = shown_rank(mpi) !== nothing
            single == mpi.props["single"] || (mpi.props["single"] = single)
        end
        for view in tab_views(tab)
            zoom_hidden = mpi !== nothing && zoom_hides(mpi, view)
            ReplPane.set_visible!(view.session, shown && !zoom_hidden)
            zoom_hidden == view.props["zoomHidden"] || (view.props["zoomHidden"] = zoom_hidden)
            if mpi !== nothing
                is_zoomed = view.rank == mpi.zoomed
                is_zoomed == view.props["zoomed"] || (view.props["zoomed"] = is_zoomed)
            end
            sync_props!(view)
        end
    end
    tab = selected_tab(win)
    win.props["selected"] = current
    win.props["selectedPane"] = tab !== nothing && tab.kind === :repl ? tab.state.id : 0
    sync_mode_props!(win)
    return nothing
end

"""
    open_mpi_tab!(win, nranks, command = String[]) -> Tab

Open an MPI tab with `nranks` ranks after the tabs that are open, select it, and start its ranks. Each rank runs
`command`, as arguments with the executable first, or the default command when `command` is empty (see
`MpiLauncher.launch`). The tab shows that the ranks are starting, and the launch runs in a task, so that the
window stays responsive while the job starts. When the job has started, the tab shows one pane per rank, in rank
order; if it cannot start, the tab shows the error and the error is printed to standard error. Each MPI tab has
its own job and command, so a window may hold several. The window's `lastRanks` becomes `nranks`, and its
`lastCommand` becomes `command`, which the launch dialog offers next time.
Throws `ArgumentError`, and opens nothing, if `nranks` is not a positive integer.
"""
function open_mpi_tab!(win::WindowState, nranks::Integer, command::Vector{String} = String[])
    n = check_rank_count(nranks)
    default = default_tab_start(win, n)
    notice = default[3]
    notice == "" || println(stderr, notice)
    mpi = MpiTab(n, command)
    tab = TabSet.open!(win.tabs, :mpi, mpi)
    set_mpi_status!(mpi, :starting, notice == "" ? "Starting $n MPI ranks…" : "Starting $n MPI ranks. $notice")
    show_selection!(win)
    push!(win.tab_rows, tab)
    push!(win.mpi_tabs, tab)
    apply_default_tab!(win, tab.id, default)
    win.props["askLaunch"] = false
    win.props["lastRanks"] = n
    win.props["lastCommand"] = shell_join(command)
    mpi.task = @async start_ranks!(mpi, win.launch_options)
    return tab
end

"""
    open_startup_tab!(win) -> Nothing

Open the first tab that the command line asked for: nothing when the window's `rank_count` is `nothing`
(the launch dialog then asks), a serial REPL tab when it is `0`, and an MPI tab with that many ranks, running the
window's start-up command, otherwise.
"""
function open_startup_tab!(win::WindowState)
    n = win.rank_count
    n === nothing && return nothing
    n == 0 ? launch_serial!(win) : open_mpi_tab!(win, n, win.startup_command)
    return nothing
end

"""
    open_mpi_tab!(win) -> Tab

Open the MPI tab that the command line asked for, with the window's rank count and start-up command (see
`open_mpi_tab!(win, nranks, command)`). Throws if the window's rank count is `nothing` or `0`, which give no MPI tab.
"""
function open_mpi_tab!(win::WindowState)
    n = win.rank_count
    (n === nothing || n == 0) &&
        error("the window's rank count is $(repr(n)), so there are no MPI ranks to launch")
    return open_mpi_tab!(win, n, win.startup_command)
end

# The default tab mode of the window's appearance, checked for an MPI tab of `nranks` ranks, as `(kind, template, notice)`.
# The template is `nothing` for a separate or combined tab. When the mode cannot be used, because the template it names
# does not exist or does not fit a tab of `nranks` ranks, the tab is a separate tab, and `notice` says why; otherwise
# `notice` is "".
function default_tab_start(win::WindowState, nranks::Integer)
    kind, name = Settings.parse_default_tab(win.appearance.default_tab.value)
    kind in (:separate, :combined) && return (kind, nothing, "")
    if kind === :group
        template = find_group_template(win, name)
        template === nothing && return default_tab_refused("there is no group template named \"$name\"")
        message = group_template_error(template, nranks)
    else
        template = find_layout_template(win, name)
        template === nothing && return default_tab_refused("there is no layout template named \"$name\"")
        specs = template.group_specs === nothing ? String[] : template.group_specs
        message = group_specs_error(specs, nranks)
        message == "" && (message = layout_template_error(template, nranks, length(specs)))
    end
    message == "" || return default_tab_refused(message)
    return (kind, template, "")
end

# The result of `default_tab_start` for a mode that cannot be used, with the message for the user.
function default_tab_refused(message::AbstractString)
    return (:separate, nothing, "The default tab mode could not be used, so this tab starts in separate panes: $message.")
end

# Give the new MPI tab `id` the default tab mode checked by `default_tab_start`: its mode for the combined output, its rank
# groups from a group template, which also shows the groups, or its placement from a layout template.
function apply_default_tab!(win::WindowState, id::Int, default)
    kind, template, _ = default
    kind === :separate && return nothing
    if kind === :combined
        set_mode!(win, mpi_state(win, id, "a mode"), :combined)
        return nothing
    end
    if kind === :layout && template.group_specs !== nothing
        for spec in template.group_specs
            add_rank_group!(win, id, spec) == "" ||
                error("rank group specification $(repr(spec)) of layout template $(repr(template.name)) was checked but not added")
        end
    end
    message = kind === :group ? select_group_template!(win, id, template.name) :
        select_layout_template!(win, id, template.name)
    message == "" || error("the default tab mode could not be applied to the new tab: $message")
    return nothing
end

# Set the status of an MPI tab and the properties that QML reads for it. `message` is the text shown in
# the tab: the note above the rank panes once they exist, or the text in place of them otherwise. It is
# the failure message when the tab has failed. `is_error` marks a note that reports an error.
function set_mpi_status!(mpi::MpiTab, status::Symbol, message::AbstractString; is_error::Bool = false)
    mpi.status = status
    mpi.failure = status === :failed ? String(message) : nothing
    mpi.props["status"] = String(status)
    mpi.props["message"] = String(message)
    mpi.props["messageFailed"] = is_error || status === :failed
    update_killable!(mpi)
    return nothing
end

# A rank can be killed while it has not ended: the job has started, and some rank has neither delivered its
# exit status nor been killed. A rank whose connection failed may still be running, so it counts as running.
rank_running(view::TabView) = !view.killed && !has_ended(view.session.repl)
mpi_killable(mpi::MpiTab) = mpi.status === :running && any(rank_running, mpi.views)

# Set the property that enables the Kill MPI button, when it changes.
function update_killable!(mpi::MpiTab)
    killable = mpi_killable(mpi)
    killable == mpi.props["killable"] || (mpi.props["killable"] = killable)
    return nothing
end

# The job has ended when it is running and no rank is running: each rank has ended on its own, or was killed.
# Then the tab says so, and the job can be restarted.
function update_job_state!(mpi::MpiTab)
    if mpi.status === :running && !any(rank_running, mpi.views)
        set_mpi_status!(mpi, :ended, "The MPI job has ended.")
    end
    update_killable!(mpi)
    return nothing
end

# Launch the job of an MPI tab, in a task. The task only records the outcome in `mpi.result`: the window is
# changed by the event loop (see `finish_launch!`). An interrupt is the tab being closed while the job
# starts (see `close_mpi!`), and the launcher stops what it has started.
function start_ranks!(mpi::MpiTab, launch_options::NamedTuple)
    try
        mpi.result = MpiLauncher.launch(mpi.nranks, RANK_ROWS, RANK_COLS; command = mpi.command, launch_options...)
    catch e
        e isa InterruptException && return nothing
        mpi.result = e
    end
    return nothing
end

# Act on the outcome of an MPI launch, from the event loop, once it is known. A started job gets its panes,
# or, when it is a restart, the panes that it already has. An error is shown in the tab and printed to
# standard error, and the window keeps running. A failed restart leaves the panes with their output, and
# the job can be restarted again.
function finish_launch!(win::WindowState, mpi::MpiTab)
    mpi.status === :starting || return nothing
    result = mpi.result
    result === nothing && return nothing
    if result isa MpiLauncher.Job
        attach_job!(win, mpi, result)
    elseif isempty(mpi.views)
        message = "Could not start $(mpi.nranks) MPI ranks: $(sprint(showerror, result))"
        set_mpi_status!(mpi, :failed, message)
        println(stderr, message)
    else
        message = "Could not restart $(mpi.nranks) MPI ranks: $(sprint(showerror, result)). " *
            "Restart MPI to try again."
        set_mpi_status!(mpi, :ended, message; is_error = true)
        println(stderr, message)
    end
    return nothing
end

# Make the panes of a started job. The panes are made visible before they are added to the model that QML
# repeats, so that each pane is visible when QML creates it. Pane `i` shows the connection of rank `i - 1`,
# which the rank labels rely on: the rank comes from each connection's HELLO frame.
#
# A restart keeps the panes, their logs and the selection, and gives each pane the connection of the new job's rank
# with the same number. Each pane's output from the old job stays, and the new session follows it.
function attach_job!(win::WindowState, mpi::MpiTab, job::MpiLauncher.Job)
    for (i, conn) in enumerate(job.ranks)
        conn.rank == i - 1 || error("connection $i of the job is for rank $(conn.rank), not rank $(i - 1)")
    end
    mpi.job = job
    fresh = isempty(mpi.views)
    if fresh
        for conn in job.ranks
            push!(mpi.views, new_view(win, changed -> ReplPane.State(conn, RANK_ROWS, RANK_COLS; changed);
                rank = conn.rank))
        end
        # QML sizes a pane when it is shown, and the rank panes are hidden in the groups mode. A rank prints its output
        # at the size it has been given, so each new pane is sized here, or the groups would show no output until
        # a rank pane is shown.
        for view in mpi.views
            ReplPane.size!(view.session, RANK_ROWS, RANK_COLS)
        end
        mpi.props["panes"] = true
        sync_layout_props!(mpi)
    else
        length(mpi.views) == length(job.ranks) || error("the restarted job has $(length(job.ranks)) ranks, " *
            "but the tab has $(length(mpi.views)) panes")
        for (view, conn) in zip(mpi.views, job.ranks)
            view.rank == conn.rank || error("the pane of rank $(view.rank) was given the connection of rank $(conn.rank)")
            view.killed = false
            view.failure = nothing
            ReplPane.restart!(view.session, conn; rows = RANK_ROWS, cols = RANK_COLS)
            sync_props!(view)
        end
    end
    sync_selection_props!(mpi)
    set_mpi_status!(mpi, :running, "")
    show_selection!(win)
    if fresh
        for view in mpi.views
            push!(mpi.rank_panes, view)
        end
    end
    return nothing
end

"""
    kill_mpi!(win, id)

Kill the job of the MPI tab `id`, as Kill MPI does after it is confirmed. The launcher and the ranks are
stopped at once (see `MpiLauncher.kill!`). Each rank that had not ended is marked as killed, and its pane
says that its job was killed. The panes keep their output and refuse input, and the tab shows the job as
killed, so that it can be restarted (see `restart_mpi!`). Killing a job that is already killed does nothing.
A job that has not started, has ended, or whose launch failed, has nothing to kill, and throws. Throws if
`id` is not an MPI tab.
"""
function kill_mpi!(win::WindowState, id::Int)
    tab = win.tabs.tabs[TabSet.index_of(win.tabs, id)]
    tab.kind === :mpi || error("tab $id is not an MPI tab, so it has no MPI job to kill")
    mpi = tab.state
    mpi.status === :killed && return nothing
    mpi.status === :running || error("the MPI job of tab $id cannot be killed while it is $(mpi.status)")
    MpiLauncher.kill!(mpi.job)
    for view in mpi.views
        rank_running(view) || continue
        view.killed = true
        sync_props!(view)
    end
    set_mpi_status!(mpi, :killed, "The MPI job was killed.")
    return nothing
end

"""
    restart_mpi!(win, id)

Restart the job of the MPI tab `id` with the same number of ranks, once the job has ended: either every
rank ended on its own, or the job was killed (see `kill_mpi!`). The old job is shut down first, and its
socket directory removed, so that the old and the new job never run together. The rank panes are kept, and
each keeps its output: the new session's output follows it, after a line that says how the old session
ended. The new job is launched in a task, as the first one is (see `finish_launch!`). A tab that is starting,
running or failed throws, and so does a tab that is not an MPI tab.
"""
function restart_mpi!(win::WindowState, id::Int)
    tab = win.tabs.tabs[TabSet.index_of(win.tabs, id)]
    tab.kind === :mpi || error("tab $id is not an MPI tab, so it has no MPI job to restart")
    mpi = tab.state
    mpi.status in (:killed, :ended) ||
        error("the MPI job of tab $id cannot be restarted while it is $(mpi.status)")
    # Output that is queued for the panes is fed before the old job's sockets close, since a rank whose
    # connection failed reports the failure only when its output is fed.
    for view in mpi.views
        feed_rank!(view, typemax(Int))
    end
    if mpi.job !== nothing
        MpiLauncher.shutdown!(mpi.job)
        mpi.job = nothing
    end
    set_mpi_status!(mpi, :starting, "Restarting $(mpi.nranks) MPI ranks…")
    mpi.result = nothing
    mpi.task = @async start_ranks!(mpi, win.launch_options)
    return nothing
end

# The launch dialog's result "MPI with n ranks": open an MPI tab with n ranks, whose ranks run the command
# written in the dialog's command field, `text` (see `split_command`). Throws, before anything is opened, if n is
# not a positive integer or the text cannot be split.
function launch_mpi!(win::WindowState, n::Integer, text::AbstractString = "")
    command = split_command(text)
    open_mpi_tab!(win, n, command)
    return nothing
end

# The error for the text of the launch dialog's command field, or "" when the text splits into arguments. The
# dialog shows the error and does not offer the launch.
function command_error(text::AbstractString)
    try
        split_command(text)
    catch e
        e isa ArgumentError || rethrow()
        return e.msg
    end
    return ""
end

# The launch dialog's result "Serial Julia REPL": open a REPL tab, which is selected.
function launch_serial!(win::WindowState)
    new_tab!(win)
    win.props["askLaunch"] = false
    return nothing
end

# The launch dialog was cancelled. Cancelling the dialog of the first tab closes the window, which has no
# tab to show. Otherwise nothing changes.
function cancel_launch!(win::WindowState)
    win.props["askLaunch"] = false
    TabSet.window_should_close(win.tabs) && (win.props["closeRequest"] = win.props["closeRequest"] + 1)
    return nothing
end

# Ask the event loop to close the tab `id`. The loop closes it on its next pass.
function request_close!(win::WindowState, id::Int)
    push!(win.closing, id)
    return nothing
end

# Close the tab `id`: hide its panes, remove it from the tab bar, select its neighbour if it was selected,
# and end what it runs. Closing the last tab asks QML to close the window. A REPL is ended last, because
# `ReplPane.shutdown!` can throw after the session is closed; the tab is then already removed, so
# `shutdown!(win)` does not end it again.
function close_tab!(win::WindowState, id::Int)
    i = TabSet.index_of(win.tabs, id)
    tab = win.tabs.tabs[i]
    for view in tab_views(tab)
        ReplPane.set_visible!(view.session, false)
    end
    TabSet.close!(win.tabs, id)
    delete!(win.tab_rows, i)
    if tab.kind === :mpi
        j = findfirst(t -> t === tab, Base.values(win.mpi_tabs)[])
        j === nothing && error("MPI tab $id is not in the model of MPI tabs")
        delete!(win.mpi_tabs, j)
    end
    show_selection!(win)
    if TabSet.window_should_close(win.tabs)
        win.props["closeRequest"] = win.props["closeRequest"] + 1
    end
    if tab.kind === :mpi
        close_mpi!(win, tab.state)
    else
        view = tab.state
        remove_view!(win, view, win.repl_panes)
        ReplPane.shutdown!(view.session)
    end
    return nothing
end

# End an MPI tab. A launch still in progress is interrupted, and the launcher stops what it has started.
# Each rank's session is shut down, and then the job is shut down, so that the ranks stop even when a
# rank's session fails. The first failure is rethrown afterwards. A failure that was already shown in its
# rank's pane is not repeated.
function close_mpi!(win::WindowState, mpi::MpiTab)
    failures = Any[]
    task = mpi.task
    if task !== nothing && !istaskdone(task)
        schedule(task, InterruptException(); error = true)
        try
            wait(task)
        catch e
            (e isa TaskFailedException && e.task.result isa InterruptException) || push!(failures, e)
        end
    end
    # A job that finished launching but was not attached yet is shut down with the others.
    if mpi.job === nothing && mpi.result isa MpiLauncher.Job
        mpi.job = mpi.result
    end
    for view in mpi.views
        ReplPane.set_visible!(view.session, false)
    end
    for view in mpi.views
        remove_view!(win, view, mpi.rank_panes)
        try
            ReplPane.shutdown!(view.session)
        catch e
            view.failure === e || push!(failures, e)
        end
    end
    empty!(mpi.views)
    if mpi.job !== nothing
        try
            MpiLauncher.shutdown!(mpi.job)
        catch e
            push!(failures, e)
        end
        mpi.job = nothing
    end
    isempty(failures) || throw(first(failures))
    return nothing
end

# Called from QML with the pane size and the measured cell size, in pixels.
function pane_sized!(view::TabView, w, h, cw, ch)
    pane_rows = max(1, floor(Int, h / ch))
    cols = max(1, floor(Int, w / cw))
    ReplPane.size!(view.session, pane_rows, cols)
    sync_props!(view)
    return nothing
end

# Start a new REPL in the pane after the previous one has ended. The output of the previous session
# stays in the pane, and the new session's output follows it.
function restart_session!(view::TabView)
    st = view.session
    has_ended(st.repl) || error("the REPL is still running, so it cannot be restarted")
    ReplPane.restart!(st)
    sync_props!(view)
    return nothing
end

# Scrolling by the scrollbar and by the jump keys. Returns the matrix row at the top of the view after
# the change, or 0 when the pane now follows the bottom (QML then places the view by the follow rule).
function view_op!(view::TabView, f)
    row = f(view.session.pane)
    sync_props!(view)
    return row
end

# Called from QML for each key press before it is translated. Returns the row as `view_op!` does, or
# -1 when the key is not a jump key, in which case QML passes it on.
function scroll_key!(view::TabView, key, modifiers)
    action = scroll_action(Int(key), Int(modifiers))
    action === nothing && return -1
    return view_op!(view, p -> scroll_action!(p, action))
end

# The MPI tab that holds `view` as one of its rank panes, or `nothing` for a REPL tab's pane.
function mpi_tab_of(win::WindowState, view::TabView)
    for tab in win.tabs.tabs
        tab.kind === :mpi && any(v -> v === view, tab.state.views) && return tab.state
    end
    return nothing
end

# The rank panes that receive input from the focused pane of an MPI tab, in rank order: every pane in the combined
# mode, the panes of the ranks given by `group_route_ranks` in the groups mode, else the zoomed rank alone when one is
# zoomed, else the panes of the selected ranks, or every pane when no rank is selected. A selected rank without a pane
# is an error.
function route_targets(mpi::MpiTab)
    mpi.mode === :combined && return copy(mpi.views)
    if mpi.mode === :groups
        ranks = group_route_ranks(mpi)
        views = [v for v in mpi.views if v.rank in ranks]
        # The panes are made when the job starts, so a tab without panes has none of the ranks.
        (isempty(mpi.views) || length(views) == length(ranks)) ||
            error("a rank of the group panes has no pane in this MPI tab")
        return views
    end
    if mpi.zoomed !== nothing
        views = [v for v in mpi.views if v.rank == mpi.zoomed]
        length(views) == 1 || error("zoomed rank $(mpi.zoomed) has no pane in this MPI tab")
        return views
    end
    isempty(mpi.selected) && return copy(mpi.views)
    views = [v for v in mpi.views if v.rank in mpi.selected]
    length(views) == length(mpi.selected) || error("a selected rank of this MPI tab has no pane")
    return views
end

# Add `rank` to the selection, or remove it when it is selected. Input goes to the selected ranks, and to every
# rank when none is selected. Throws if `rank` is not a rank of the job, and leaves the selection as it was.
function toggle_rank!(mpi::MpiTab, rank::Integer)
    0 <= rank < mpi.nranks || error("rank $rank is not one of the $(mpi.nranks) ranks of this MPI tab")
    if Int(rank) in mpi.selected
        delete!(mpi.selected, Int(rank))
    else
        push!(mpi.selected, Int(rank))
    end
    return nothing
end

# The text of the bar that says which ranks receive input, when they are fewer than all: the zoomed rank, or
# the selected ranks, or a note that the combined mode sends input to every pane. In the groups mode the text names
# the zoomed or selected group panes by their numbers. Empty when every rank receives input otherwise.
function routing_text(mpi::MpiTab)
    mpi.mode === :combined && return "$(combined_title(mpi)): input goes to every pane"
    if mpi.mode === :groups
        mpi.zoomed_group !== nothing &&
            return "Input goes to group pane $(group_number(mpi, mpi.zoomed_group)) only, while zoomed"
        isempty(mpi.selected_groups) && return ""
        numbers = string.(sort!([group_number(mpi, g.id) for g in mpi.groups if g.id in mpi.selected_groups]))
        return "Input goes to group panes " * and_list(numbers)
    end
    mpi.zoomed !== nothing && return "Input goes to pane $(mpi.zoomed) only, while zoomed"
    isempty(mpi.selected) && return ""
    labels = string.(sort!(collect(mpi.selected)))
    if length(labels) == 1
        return "Input goes to pane $(only(labels))"
    end
    return "Input goes to panes " * join(labels[1:(end - 1)], ", ") * " and " * labels[end]
end

# The items of `items` in a sentence: "a", "a and b", or "a, b and c".
function and_list(items::AbstractVector{<:AbstractString})
    length(items) <= 1 && return join(items)
    return join(items[1:(end - 1)], ", ") * " and " * items[end]
end

# Reset an MPI tab, as the Reset button and the Reset shortcut do. While a pane is zoomed, the zoom ends and the
# selection is left as it is, so that input goes to the selected panes again. Otherwise the selection is cleared,
# so that input goes to every rank, or in the groups mode to the ranks in every group pane. Clearing an empty
# selection does nothing. In the groups mode only the group panes' zoom and selection are reset.
function reset_selection!(win::WindowState, mpi::MpiTab)
    if mpi.mode === :groups
        if mpi.zoomed_group !== nothing
            mpi.zoomed_group = nothing
        else
            empty!(mpi.selected_groups)
        end
    elseif mpi.zoomed !== nothing
        mpi.zoomed = nothing
        show_selection!(win)
    else
        empty!(mpi.selected)
    end
    sync_selection_props!(mpi)
    return nothing
end

# Reset the placement of the panes that the mode of the MPI tab shows, to the placement before any rearranging (see
# `reset_layout_tab!`). In the separate mode the rank panes return to the default grid in rank order, and in the groups
# mode the group panes return to the default grid of the groups. The combined mode has no pane to place, so it does
# nothing. Any pane that is zoomed stays zoomed.
function reset_layout!(mpi::MpiTab)
    if mpi.mode === :separate
        mpi.layout = PaneLayout.default_layout(mpi.nranks, rank_columns(mpi.nranks))
        mpi.grid_columns = rank_columns(mpi.nranks)
        sync_layout_props!(mpi)
    elseif mpi.mode === :groups
        mpi.group_layout = nothing
        sync_group_layout_props!(mpi)
    end
    return nothing
end

# Reset the placement of the MPI tab `id` (see `reset_layout!`). Throws if tab `id` is not an MPI tab.
function reset_layout_tab!(win::WindowState, id::Int)
    tab = win.tabs.tabs[TabSet.index_of(win.tabs, id)]
    tab.kind === :mpi || error("tab $id is not an MPI tab, so it has no layout to reset")
    reset_layout!(tab.state)
    return nothing
end

# Reset the MPI tab `id` (see `reset_selection!`). Throws if tab `id` is not an MPI tab.
function reset_selection_tab!(win::WindowState, id::Int)
    tab = win.tabs.tabs[TabSet.index_of(win.tabs, id)]
    tab.kind === :mpi || error("tab $id is not an MPI tab, so it has no selection to reset")
    reset_selection!(win, tab.state)
    return nothing
end

# Zoom the rank `rank` of an MPI tab, so that it alone receives input and is shown. Throws if `rank` is not a
# rank of the job, or has no pane in the tab yet.
function zoom_rank!(mpi::MpiTab, rank::Integer)
    0 <= rank < mpi.nranks || error("rank $rank is not one of the $(mpi.nranks) ranks of this MPI tab")
    any(v -> v.rank == Int(rank), mpi.views) || error("rank $rank has no pane in this MPI tab")
    mpi.zoomed = Int(rank)
    return nothing
end

# Unzoom `rank` if it is zoomed, else zoom it. Zooming another rank while one is zoomed moves the zoom to it.
function toggle_zoom!(mpi::MpiTab, rank::Integer)
    if mpi.zoomed == Int(rank)
        mpi.zoomed = nothing
    else
        zoom_rank!(mpi, rank)
    end
    return nothing
end

# The rank whose pane fills the grid, or `nothing` while every rank has a pane or the combined pane is shown: the
# zoomed rank, if there is one and the mode is separate.
shown_rank(mpi::MpiTab) = mpi.mode !== :separate ? nothing : mpi.zoomed

# Whether the rank pane `view` is hidden: in the combined mode every rank pane is, since the combined pane is shown
# instead, and otherwise the panes of the ranks other than the zoomed one are.
zoom_hides(mpi::MpiTab, view::TabView) = mpi.mode !== :separate || (shown_rank(mpi) !== nothing && view.rank != shown_rank(mpi))

const MODES = (:separate, :combined, :groups)

# Set the display mode of an MPI tab: `:separate` shows a pane for each rank, and `:combined` shows the combined
# pane and sends input to every rank. The selection, the zoom and every pane's output are kept. Throws for any
# other mode.
function set_mode!(win::WindowState, mpi::MpiTab, mode::Symbol)
    mode in MODES || error("unknown mode $(repr(mode)): it must be one of $(join(repr.(MODES), ", "))")
    mpi.mode = mode
    show_selection!(win)
    sync_selection_props!(mpi)
    return nothing
end

# The rank number that `text` gives, as a rank of `mpi`. Throws an `ArgumentError` whose message is for the user
# when `text` is not a whole number or not a rank of the tab.
function parse_rank(mpi::MpiTab, text::AbstractString)
    rank = tryparse(Int, strip(text))
    rank === nothing && throw(ArgumentError("\"$(strip(text))\" is not a whole number"))
    0 <= rank < mpi.nranks || throw(ArgumentError(
        "$rank is not a rank of this MPI tab: ranks are 0 to $(mpi.nranks - 1)"))
    return rank
end

# Set the primary rank of an MPI tab, the one whose pane the combined mode shows. Throws if `rank` is not a rank
# of the tab, and then leaves the primary rank as it was.
function set_primary!(win::WindowState, mpi::MpiTab, rank::Integer)
    0 <= rank < mpi.nranks || error("rank $rank is not one of the $(mpi.nranks) ranks of this MPI tab")
    mpi.primary = Int(rank)
    show_selection!(win)
    sync_selection_props!(mpi)
    return nothing
end

# The header of the combined pane, which is also the start of the bar's text.
combined_title(mpi::MpiTab) = "Combined output, primary rank $(mpi.primary)"

# Make the combined view of `mpi` match its mode and primary rank. It is dropped, with its rows, when the mode is
# separate or the primary rank changed, and it is made from the complete logs of the ranks when the mode is combined
# and the ranks have panes (the rows then fill over the next passes of the event loop, see `service_combined!`).
function update_combined!(mpi::MpiTab)
    combined = mpi.mode === :combined
    combined == mpi.props["combined"] || (mpi.props["combined"] = combined)
    groups = mpi.mode === :groups
    groups == mpi.props["groupMode"] || (mpi.props["groupMode"] = groups)
    title = combined ? combined_title(mpi) : ""
    title == mpi.props["combinedTitle"] || (mpi.props["combinedTitle"] = title)
    view = mpi.combined
    if view !== nothing && !(combined && view.primary == mpi.primary)
        n = length(view.rows)
        n > 0 && QML.remove_rows!(mpi.combined_rows, 1, n)
        mpi.combined = nothing
    end
    if combined && mpi.combined === nothing && !isempty(mpi.views)
        primary = primary_view(mpi)
        rows = QML.get_julia_data(mpi.combined_rows).values[]
        mpi.combined = CombinedPanes.CombinedView([v.rank for v in mpi.views], [v.session.log for v in mpi.views],
            mpi.primary, primary.session.pane; rows, barriers = mpi.barriers,
            remove_rows = (rows, from, count) -> QML.remove_rows!(mpi.combined_rows, from, count),
            push_row = (rows, row) -> push!(mpi.combined_rows, row))
    end
    return nothing
end

# The pane of the primary rank of `mpi`. Throws if the tab has no such pane.
function primary_view(mpi::MpiTab)
    view = get(mpi.views, mpi.primary + 1, nothing)
    (view !== nothing && view.rank == mpi.primary) || error("the primary rank $(mpi.primary) has no pane in this MPI tab")
    return view
end

# The pane of rank `rank` of `mpi`. Throws if the tab has no such pane.
function rank_view(mpi::MpiTab, rank::Integer)
    view = get(mpi.views, rank + 1, nothing)
    (view !== nothing && view.rank == rank) || error("rank $rank has no pane in this MPI tab")
    return view
end

# Add a rank group to `mpi`, from the text of the Add group pane dialog. The group takes the ranks that the text
# matches, and the tab then shows the groups. Returns "" when the group was added, else the message for the user, and
# the groups are unchanged.
function add_rank_group!(win::WindowState, id::Int, text::AbstractString)
    mpi = mpi_state(win, id, "a rank group")
    ranks = try
        parse_rank_spec(text, mpi.nranks)
    catch err
        err isa ArgumentError || rethrow()
        return err.msg
    end
    mpi.group_count += 1
    group = RankGroup(mpi.group_count, "Ranks " * join(ranks, ", "), ranks, String(text))
    push!(mpi.groups, group)
    if mpi.group_layout !== nothing
        mpi.group_layout, mpi.group_columns = PaneLayout.push_cell(mpi.group_layout, mpi.group_columns)
    end
    sync_group_layout_props!(mpi)
    renumber_groups!(mpi)
    push!(mpi.group_list, group)
    set_mode!(win, mpi, :groups)
    return ""
end

# Make the view of each rank group of `mpi` match the panes of its ranks. A group's view is made from the complete logs
# of its ranks, once the tab has panes. It is dropped, with its rows, when a rank's log is no longer the one that the
# view reads, which happens after a restart.
function update_groups!(mpi::MpiTab)
    isempty(mpi.views) && return nothing
    for group in mpi.groups
        members = [rank_view(mpi, r) for r in group.ranks]
        view = group.view
        if view !== nothing && any(view.logs[i] !== members[i].session.log for i in eachindex(members))
            n = length(QML.get_julia_data(group.rows).values[])
            n > 0 && QML.remove_rows!(group.rows, 1, n)
            group.view = nothing
        end
        group.view === nothing || continue
        rows = QML.get_julia_data(group.rows).values[]
        group.view = CombinedPanes.CombinedView(group.ranks, [m.session.log for m in members], group.ranks[1],
            members[1].session.pane; rows, barriers = group.barriers,
            remove_rows = (rows, from, count) -> QML.remove_rows!(group.rows, from, count),
            push_row = (rows, row) -> push!(group.rows, row))
    end
    return nothing
end

# The rank group of `mpi` with id `group_id`, or `nothing` when there is none, as after its removal.
function find_group(mpi::MpiTab, group_id::Integer)
    i = findfirst(g -> g.id == group_id, mpi.groups)
    return i === nothing ? nothing : mpi.groups[i]
end

# The panes of the ranks of `group`, in increasing rank order.
group_views(mpi::MpiTab, group::RankGroup) = [rank_view(mpi, r) for r in group.ranks]

# The ranks that receive input in the groups mode, in increasing order, as in the separate mode: the ranks of the
# zoomed group pane while one is zoomed, else the ranks of the selected group panes, else every rank.
function group_route_ranks(mpi::MpiTab)
    if mpi.zoomed_group !== nothing
        group = find_group(mpi, mpi.zoomed_group)
        group === nothing && error("zoomed group $(mpi.zoomed_group) is not a rank group of this MPI tab")
        return copy(group.ranks)
    end
    if !isempty(mpi.selected_groups)
        selected = [g for g in mpi.groups if g.id in mpi.selected_groups]
        length(selected) == length(mpi.selected_groups) || error("a selected group is not a rank group of this MPI tab")
        return sort(reduce(union, (g.ranks for g in selected)))
    end
    return collect(0:(mpi.nranks - 1))
end

# Send input in the groups mode through `send(view)`, for each rank pane that `route_targets` gives. Returns whether
# `send` succeeded for at least one of them.
function route_group_input!(send, mpi::MpiTab)
    sent = false
    for view in route_targets(mpi)
        sent = send(view) || sent
    end
    return sent
end

# Record that input that ends a line was sent to the ranks `ranks`, as `add_barrier!` does for the combined view of the
# tab. Each group that has one of them gets a barrier, and reads its ranks' output first.
function add_group_barriers!(mpi::MpiTab, ranks::AbstractVector{<:Integer})
    yield()
    for group in mpi.groups
        group.view === nothing && continue
        any(r -> r in ranks, group.ranks) || continue
        for view in group_views(mpi, group)
            feed_rank!(view, typemax(Int))
        end
        push!(group.barriers, CombinedPanes.barrier!(group.view))
    end
    return nothing
end

# Called from QML for each key press in the group pane `group_id` of the MPI tab `id`, which the pane sends unless it
# is a shortcut (see `group_shortcut_key!`). The key goes to the ranks that `group_route_ranks` gives, whichever group
# pane has the focus. Returns whether it was sent to a rank. A group that has been removed takes no key.
function group_key!(win::WindowState, id::Int, group_id::Int, key, text, modifiers)
    mpi = mpi_state(win, id, "a rank group")
    find_group(mpi, group_id) === nothing && return false
    sent = route_group_input!(view -> key_pressed!(view, key, text, modifiers), mpi)
    sent && ends_line(key, text) && add_group_barriers!(mpi, group_route_ranks(mpi))
    return sent
end

# Called from QML for each paste in the group pane `group_id` of the MPI tab `id` (see `group_key!`).
function group_paste!(win::WindowState, id::Int, group_id::Int, text)
    mpi = mpi_state(win, id, "a rank group")
    find_group(mpi, group_id) === nothing && return false
    sent = route_group_input!(view -> paste_text!(view, text), mpi)
    sent && ends_line(0, text) && add_group_barriers!(mpi, group_route_ranks(mpi))
    return sent
end

# Called from QML for each key press in the group pane `group_id` of the MPI tab `id`, before the pane sends it. The
# Select, Zoom and Reset shortcuts and the pane-number entry work as they do for the rank panes (see `shortcut_key!`),
# with the group numbers as the pane numbers. Returns whether the key was handled, so that no rank receives it. A
# group that has been removed handles no key.
function group_shortcut_key!(win::WindowState, id::Int, group_id::Int, key, modifiers)
    mpi = mpi_state(win, id, "a rank group")
    find_group(mpi, group_id) === nothing && return false
    return shortcut_key!(win, mpi, key, modifiers)
end

# The number of the group `group_id` in the tab, which is its position among the groups, from 0.
function group_number(mpi::MpiTab, group_id::Integer)
    i = findfirst(g -> g.id == group_id, mpi.groups)
    i === nothing && error("group $group_id is not a rank group of this MPI tab")
    return i - 1
end

# Set the label that each group pane shows, "number: ranks", from the groups' positions. Called whenever the groups
# change, so that the numbers run from 0 without gaps.
function renumber_groups!(mpi::MpiTab)
    for (i, group) in enumerate(mpi.groups)
        label = "$(i - 1): $(group.title)"
        label == group.props["label"] || (group.props["label"] = label)
    end
    return nothing
end

# Add the group `group_id` to the selection, or remove it when it is selected. Throws if the tab has no such group.
function toggle_group_selection!(mpi::MpiTab, group_id::Integer)
    find_group(mpi, group_id) === nothing && error("group $group_id is not a rank group of this MPI tab")
    if Int(group_id) in mpi.selected_groups
        delete!(mpi.selected_groups, Int(group_id))
    else
        push!(mpi.selected_groups, Int(group_id))
    end
    return nothing
end

# Zoom the group `group_id`, or unzoom it when it is zoomed. Zooming another group moves the zoom to it. Throws if the
# tab has no such group.
function toggle_group_zoom!(mpi::MpiTab, group_id::Integer)
    find_group(mpi, group_id) === nothing && error("group $group_id is not a rank group of this MPI tab")
    mpi.zoomed_group = mpi.zoomed_group == Int(group_id) ? nothing : Int(group_id)
    return nothing
end

# Called from QML for the Select button of the group pane `group_id` of the MPI tab `id` (see `toggle_group_selection!`).
function toggle_group_selection_tab!(win::WindowState, id::Int, group_id::Int)
    mpi = mpi_state(win, id, "a rank group")
    toggle_group_selection!(mpi, group_id)
    sync_selection_props!(mpi)
    return nothing
end

# Called from QML for the Zoom button of the group pane `group_id` of the MPI tab `id` (see `toggle_group_zoom!`).
function toggle_group_zoom_tab!(win::WindowState, id::Int, group_id::Int)
    mpi = mpi_state(win, id, "a rank group")
    toggle_group_zoom!(mpi, group_id)
    sync_selection_props!(mpi)
    return nothing
end

# Remove the rank group `group_id` of the MPI tab `id`, with its group pane. When no group is left, the tab leaves the
# groups mode and shows its rank panes. A group that has already been removed is left as it is.
function remove_rank_group!(win::WindowState, id::Int, group_id::Int)
    mpi = mpi_state(win, id, "a rank group")
    i = findfirst(g -> g.id == group_id, mpi.groups)
    i === nothing && return nothing
    group = mpi.groups[i]
    deleteat!(mpi.groups, i)
    if mpi.group_layout !== nothing
        isempty(mpi.groups) ? (mpi.group_layout = nothing) : deleteat!(mpi.group_layout, i)
    end
    sync_group_layout_props!(mpi)
    QML.remove_rows!(mpi.group_list, i, 1)
    group.view = nothing
    delete!(mpi.selected_groups, group.id)
    mpi.zoomed_group == group.id && (mpi.zoomed_group = nothing)
    renumber_groups!(mpi)
    isempty(mpi.groups) && set_mode!(win, mpi, :separate)
    sync_selection_props!(mpi)
    sync_mode_props!(win)
    return nothing
end

# Take the live rows of each group pane from the lowest rank of its group that receives input (see `group_route_ranks`),
# so that text typed for the tab shows in every group pane that holds a receiving rank, before its line ends. A group
# with no receiving rank keeps its primary rank.
function update_live_ranks!(mpi::MpiTab)
    receiving = group_route_ranks(mpi)
    for group in mpi.groups
        view = group.view
        view === nothing && continue
        i = findfirst(r -> r in receiving, group.ranks)
        rank = i === nothing ? group.ranks[1] : group.ranks[i]
        CombinedPanes.set_live!(view, rank, rank_view(mpi, rank).session.pane)
    end
    return nothing
end

# One pass of the rank groups of `mpi`, in the groups mode: the views follow the panes of their ranks, and read the new
# log entries and publish their rows.
function service_groups!(mpi::MpiTab)
    mpi.mode === :groups || return nothing
    update_groups!(mpi)
    update_live_ranks!(mpi)
    for group in mpi.groups
        view = group.view
        view === nothing && continue
        CombinedPanes.feed_logs!(view, COMBINED_ENTRIES_PER_TICK)
        CombinedPanes.publish!(view)
    end
    return nothing
end

# One pass of the combined output of `mpi`: read the new log entries into the stream and update the rows.
function service_combined!(mpi::MpiTab)
    view = mpi.combined
    view === nothing && return nothing
    CombinedPanes.feed_logs!(view, COMBINED_ENTRIES_PER_TICK)
    CombinedPanes.publish!(view)
    return nothing
end

# Called from QML for each key press in the combined pane of the MPI tab `id`. The primary rank's pane stands for
# the focused pane, so the key goes to every rank (see `route_input!`). Returns whether it was sent.
function combined_key!(win::WindowState, id::Int, key, text, modifiers)
    mpi = combined_tab(win, id)
    sent = key_input!(win, primary_view(mpi), key, text, modifiers)
    sent && ends_line(key, text) && add_barrier!(mpi)
    return sent
end

# Record that input that ends a line was sent in the combined mode. The output that the ranks have already printed is
# read first, so that it is dated before the barrier.
function add_barrier!(mpi::MpiTab)
    mpi.combined === nothing && return nothing
    yield()
    for view in mpi.views
        feed_rank!(view, typemax(Int))
    end
    push!(mpi.barriers, CombinedPanes.barrier!(mpi.combined))
    return nothing
end

# Whether a key press or a paste ends a line, so that a rank runs what it has been sent: the Return and Enter keys,
# or text with a line break.
ends_line(key, text::AbstractString) = key in (0x01000004, 0x01000005) || any(c -> c in ('\r', '\n'), text)

# Called from QML for each paste in the combined pane of the MPI tab `id`.
function combined_paste!(win::WindowState, id::Int, text)
    mpi = combined_tab(win, id)
    sent = paste_input!(win, primary_view(mpi), text)
    sent && ends_line(0, text) && add_barrier!(mpi)
    return sent
end

# The output view of the combined pane of the MPI tab `id` (`group_id` < 0), or of the rank group `group_id`, whose
# selection the row selection calls from QML change. Returns `nothing` when the pane has no view yet.
function row_selection_view(win::WindowState, id::Int, group_id::Int)
    group_id < 0 && return combined_tab(win, id).combined
    group = find_group(mpi_state(win, id, "a rank group"), group_id)
    return group === nothing ? nothing : group.view
end

# Apply `f` to the selection of the output view of a combined or group pane, if the pane has one. Rows and columns
# are counted from 1, as in CombinedPanes.
function row_selection_op!(win::WindowState, id::Int, group_id::Int, f)
    view = row_selection_view(win, id, group_id)
    view === nothing || f(view)
    return nothing
end

# Called from QML when a drag or click in a combined or group pane ends: the selected text becomes the PRIMARY selection,
# if there is one.
function finish_row_selection!(win::WindowState, id::Int, group_id::Int)
    row_selection_op!(win, id, group_id, view -> begin
        CombinedPanes.row_select_end!(view)
        set_primary_selection!(CombinedPanes.row_selected_text(view))
    end)
end

# Called from QML with the size of the combined pane of the MPI tab `id`, in pixels, and the measured cell size.
# Every rank takes this size, so that the ranks' own lines and prompts fit the pane. A pane that has just stopped
# being shown reports nothing.
function combined_sized!(win::WindowState, id::Int, w, h, cw, ch)
    mpi = mpi_state(win, id, "a combined pane")
    mpi.mode === :combined || return nothing
    for view in mpi.views
        pane_sized!(view, w, h, cw, ch)
    end
    return nothing
end

# The state of the MPI tab `id`, which must be in the combined mode.
function combined_tab(win::WindowState, id::Int)
    mpi = mpi_state(win, id, "a combined pane")
    mpi.mode === :combined || error("event for the combined pane of tab $id, which is not in the combined mode")
    return mpi
end

# Set the display mode of the MPI tab `id` from the Mode menu (see `set_mode!`). Throws if tab `id` is not an MPI tab.
function set_mode_tab!(win::WindowState, id::Int, mode::AbstractString)
    set_mode!(win, mpi_state(win, id, "a mode"), Symbol(mode))
    return nothing
end

# Tick or untick Rearrange panes for the MPI tab `id` from the Rearrange menu (see `set_rearranging!`). Throws if tab
# `id` is not an MPI tab.
function set_rearranging_tab!(win::WindowState, id::Int, on::Bool)
    set_rearranging!(win, mpi_state(win, id, "a Rearrange setting"), on)
    return nothing
end

# Set whether the panes of the MPI tab can be dragged to move or resize them. The Rearrange menu reads the setting
# through `sync_mode_props!`, and the rank panes read it through their `rearranging` property.
function set_rearranging!(win::WindowState, mpi::MpiTab, on::Bool)
    mpi.rearranging = on
    mpi.props["rearranging"] = on
    sync_mode_props!(win)
    return nothing
end

# Write the grid placement of each rank pane from the layout of the tab. QML places the pane with these properties,
# which are zero-based as GridLayout expects.
function sync_layout_props!(mpi::MpiTab)
    for view in mpi.views
        cell = mpi.layout[view.rank + 1]
        view.props["gridRow"] = cell.row - 1
        view.props["gridColumn"] = cell.col - 1
        view.props["gridRowSpan"] = cell.rows
        view.props["gridColumnSpan"] = cell.cols
    end
    mpi.props["columns"] = mpi.grid_columns
    return nothing
end

# Write the blocks of the rank groups, in the order of `groups`, to their properties, which QML places the group panes
# with. The properties are zero-based, as GridLayout expects, and `groupColumns` is the number of columns of the grid.
function sync_group_layout_props!(mpi::MpiTab)
    layout, columns = group_grid(mpi)
    for (group, cell) in zip(mpi.groups, layout)
        group.props["gridRow"] = cell.row - 1
        group.props["gridColumn"] = cell.col - 1
        group.props["gridRowSpan"] = cell.rows
        group.props["gridColumnSpan"] = cell.cols
    end
    mpi.props["groupColumns"] = columns
    return nothing
end

# The blocks of the rank groups, in the order of `groups`, and the columns of their grid. Until a group has been moved or
# resized, these are the blocks of the grid that holds one block per group, of about square shape.
function group_grid(mpi::MpiTab)
    mpi.group_layout === nothing || return (mpi.group_layout, mpi.group_columns)
    n = length(mpi.groups)
    columns = n == 0 ? 1 : rank_columns(n)
    return (PaneLayout.default_layout(n, columns), columns)
end

# Throw unless the panes of `mpi` may be moved now in `mode`, which is `:separate` for the rank panes and `:groups` for the
# group panes: Rearrange panes is ticked, the tab is in that mode, and no pane of that kind is zoomed. The window only
# calls these functions while the panes are shown this way, so a failure is a fault in the window's state.
function check_rearrangeable(mpi::MpiTab, mode::Symbol)
    what = mode === :separate ? "rank" : "group"
    mpi.rearranging || error("the panes of this tab can be moved only while Rearrange panes is ticked")
    mpi.mode === mode || error("the $what panes of this tab can be moved only in the $mode mode, not $(mpi.mode)")
    zoomed = mode === :separate ? mpi.zoomed !== nothing : mpi.zoomed_group !== nothing
    zoomed && error("the $what panes of this tab cannot be moved while one is zoomed")
    return nothing
end

# Resize the pane of `rank` to `rows` by `cols` blocks, from its drag handle. The panes that the pane covers are pushed
# along the grid, and the grid grows as needed (see `PaneLayout.resize_cell`). Throws if the tab cannot be rearranged in
# the separate mode (see `check_rearrangeable`).
function resize_rank!(mpi::MpiTab, rank::Integer, rows::Integer, cols::Integer)
    check_rearrangeable(mpi, :separate)
    mpi.layout, mpi.grid_columns = PaneLayout.resize_cell(mpi.layout, mpi.grid_columns, rank + 1, rows, cols)
    sync_layout_props!(mpi)
    return nothing
end

# Move the pane of `rank` onto the place of the pane of rank `target`, from dropping one pane on the other. The pane keeps
# its size, and the panes in its way are pushed along the grid (see `PaneLayout.move_cell`). Throws as `resize_rank!`
# does, and if `target` is not a rank of the tab.
function move_rank!(mpi::MpiTab, rank::Integer, target::Integer)
    place = mpi.layout[target + 1]
    move_rank_to!(mpi, rank, place.row - 1, place.col - 1)
    return nothing
end

# Move the pane of `rank` so that its top left block is the zero-based block (`row`, `col`), which may be empty. The panes
# in its way are pushed as in `move_rank!`. Throws as `resize_rank!` does.
function move_rank_to!(mpi::MpiTab, rank::Integer, row::Integer, col::Integer)
    check_rearrangeable(mpi, :separate)
    mpi.layout, mpi.grid_columns = PaneLayout.move_cell(mpi.layout, mpi.grid_columns, rank + 1, row + 1, col + 1)
    sync_layout_props!(mpi)
    return nothing
end

# Resize the rank group `group_id` to `rows` by `cols` blocks, from its drag handle, as `resize_rank!` does for a rank pane.
# Throws if the tab cannot be rearranged in the groups mode (see `check_rearrangeable`), or if `group_id` is not a group of
# the tab.
function resize_group!(mpi::MpiTab, group_id::Integer, rows::Integer, cols::Integer)
    check_rearrangeable(mpi, :groups)
    i = group_number(mpi, group_id) + 1
    layout, columns = group_grid(mpi)
    mpi.group_layout, mpi.group_columns = PaneLayout.resize_cell(layout, columns, i, rows, cols)
    sync_group_layout_props!(mpi)
    return nothing
end

# Move the group `group_id` onto the place of the group `other`, from dropping one group pane on the other, as `move_rank!`
# does for a rank pane. Throws as `resize_group!` does.
function move_group!(mpi::MpiTab, group_id::Integer, other::Integer)
    j = group_number(mpi, other) + 1
    place = group_grid(mpi)[1][j]
    move_group_to!(mpi, group_id, place.row - 1, place.col - 1)
    return nothing
end

# Move the rank group `group_id` so that its top left block is the zero-based block (`row`, `col`), which may be empty, as
# `move_rank_to!` does for a rank pane. Throws as `resize_group!` does.
function move_group_to!(mpi::MpiTab, group_id::Integer, row::Integer, col::Integer)
    check_rearrangeable(mpi, :groups)
    i = group_number(mpi, group_id) + 1
    layout, columns = group_grid(mpi)
    mpi.group_layout, mpi.group_columns = PaneLayout.move_cell(layout, columns, i, row + 1, col + 1)
    sync_group_layout_props!(mpi)
    return nothing
end

# Set the primary rank of the MPI tab `id` from the Primary rank dialog, which passes its text. Returns "" when the
# rank was set, else the message for the user, and the primary rank is unchanged. Throws if tab `id` is not an MPI tab.
function set_primary_tab!(win::WindowState, id::Int, text::AbstractString)
    mpi = mpi_state(win, id, "a primary rank")
    rank = try
        parse_rank(mpi, text)
    catch err
        err isa ArgumentError || rethrow()
        return err.msg
    end
    set_primary!(win, mpi, rank)
    return ""
end

# The text that the Rank group dialog shows for the specification `text` of the MPI tab `id`: "matches:" and the
# ranks it matches, or "error:" and the message for the user when it does not parse. Throws if tab `id` is not an MPI
# tab.
function rank_spec_preview(win::WindowState, id::Int, text::AbstractString)
    mpi = mpi_state(win, id, "a rank group")
    try
        ranks = parse_rank_spec(text, mpi.nranks)
        return "matches:" * join(ranks, ", ")
    catch err
        err isa ArgumentError || rethrow()
        return "error:" * err.msg
    end
end

# The model of the group template names that the Mode menu repeats, with the role `templateName`.
function template_list()
    model = QML.JuliaItemModel(Settings.GroupTemplateState[], false)
    QML.addrole!(model, "templateName", t -> t.name)
    return model
end

# The model of the layout template names that the Rearrange menu repeats, with the role `templateName`.
function layout_template_list()
    model = QML.JuliaItemModel(Settings.LayoutTemplateState[], false)
    QML.addrole!(model, "templateName", t -> t.name)
    return model
end

# The group template named `name` in the window, or `nothing` when there is none.
function find_group_template(win::WindowState, name::AbstractString)
    i = findfirst(t -> t.name == name, win.group_templates)
    return i === nothing ? nothing : win.group_templates[i]
end

# The name that the Save group template dialog suggests: "template" followed by the least number from 1 that no
# template of the window has.
function default_group_template_name(win::WindowState)
    n = 1
    while find_group_template(win, "template$n") !== nothing
        n += 1
    end
    return "template$n"
end

# Read the group templates from the settings files into `win`, and set the properties and the model that the Mode
# menu reads. A settings file that cannot be read, or holds an invalid template, throws `Settings.SettingsError`.
function reload_group_templates!(win::WindowState)
    templates = Settings.load_group_templates(win.locations)
    win.group_templates = templates
    n = length(win.template_list)
    n > 0 && QML.remove_rows!(win.template_list, 1, n)
    for template in templates
        push!(win.template_list, template)
    end
    reload_default_tab_choices!(win)
    sync_mode_props!(win)
    return nothing
end

# Save the rank groups of the MPI tab `id` as the group template `name` in the local project when `local_layer` is true,
# else in the global settings file (see `Settings.save_group_template`). Returns "" when it was saved, else the message
# for the user, and nothing is written.
function save_group_template!(win::WindowState, id::Int, name::AbstractString, local_layer::Bool)
    mpi = mpi_state(win, id, "a group template")
    isempty(mpi.groups) && return "the tab has no rank groups to save"
    try
        Settings.save_group_template(win.locations, name, [g.spec for g in mpi.groups]; local_layer)
    catch err
        (err isa ArgumentError || err isa Settings.SettingsError) || rethrow()
        return err.msg
    end
    reload_group_templates!(win)
    return ""
end

# Replace the rank groups of the MPI tab `id` with those of the group template `name`, which shows the groups. Returns
# "" when the groups were replaced, else the message for the user, and the groups are unchanged. A specification that
# does not parse for the ranks of this tab refuses the template, as a template may have been saved from a tab with more
# ranks.
function select_group_template!(win::WindowState, id::Int, name::AbstractString)
    mpi = mpi_state(win, id, "a group template")
    template = find_group_template(win, name)
    template === nothing && return "there is no group template named \"$name\""
    message = group_template_error(template, mpi.nranks)
    message == "" || return message
    for group_id in [g.id for g in mpi.groups]
        remove_rank_group!(win, id, group_id)
    end
    for spec in template.specs
        add_rank_group!(win, id, spec) == "" ||
            error("rank group specification $(repr(spec)) of group template $(repr(name)) was checked but not added")
    end
    return ""
end

# The message for why the group template `template` cannot give rank groups to a tab of `nranks` ranks, or "" when it can.
function group_template_error(template::Settings.GroupTemplateState, nranks::Integer)
    return group_specs_error(template.specs, nranks)
end

# The message for the first of the rank specifications `specs` that does not match ranks of a tab of `nranks` ranks, or
# "" when all of them do.
function group_specs_error(specs::AbstractVector{<:AbstractString}, nranks::Integer)
    for spec in specs
        try
            parse_rank_spec(spec, nranks)
        catch err
            err isa ArgumentError || rethrow()
            return err.msg
        end
    end
    return ""
end

# Delete the group template `name` from the settings files. Returns "" when it was deleted, else the message for the user.
function delete_group_template!(win::WindowState, name::AbstractString)
    try
        Settings.delete_group_template(win.locations, name)
    catch err
        (err isa ArgumentError || err isa Settings.SettingsError) || rethrow()
        return err.msg
    end
    reload_group_templates!(win)
    return ""
end

# The layout template named `name` in the window, or `nothing` when there is none.
function find_layout_template(win::WindowState, name::AbstractString)
    i = findfirst(t -> t.name == name, win.layout_templates)
    return i === nothing ? nothing : win.layout_templates[i]
end

# The name that the Save layout template dialog suggests: "layout" followed by the least number from 1 that no layout
# template of the window has.
function default_layout_template_name(win::WindowState)
    n = 1
    while find_layout_template(win, "layout$n") !== nothing
        n += 1
    end
    return "layout$n"
end

# Read the layout templates from the settings files into `win`, and set the properties and the model that the Rearrange
# menu reads. A settings file that cannot be read, or holds an invalid template, throws `Settings.SettingsError`.
function reload_layout_templates!(win::WindowState)
    templates = Settings.load_layout_templates(win.locations)
    win.layout_templates = templates
    n = length(win.layout_template_list)
    n > 0 && QML.remove_rows!(win.layout_template_list, 1, n)
    for template in templates
        push!(win.layout_template_list, template)
    end
    reload_default_tab_choices!(win)
    sync_mode_props!(win)
    return nothing
end

# The model of the default tab mode choices that the Appearance dialog repeats, with the roles `label` and `value`.
function default_tab_list()
    model = QML.JuliaItemModel(DefaultTabChoice[], false)
    QML.addrole!(model, "label", c -> c.label)
    QML.addrole!(model, "value", c -> c.value)
    return model
end

# The choices of the default tab mode: "Separate panes", then each group template and each layout template, in the order
# that the templates are held.
function default_tab_choices(win::WindowState)
    choices = [DefaultTabChoice("Separate panes", Settings.APPEARANCE_DEFAULT_TAB),
        DefaultTabChoice("Combined output", "combined")]
    for t in win.group_templates
        push!(choices, DefaultTabChoice("Group template: $(t.name)", "group:$(t.name)"))
    end
    for t in win.layout_templates
        push!(choices, DefaultTabChoice("Layout template: $(t.name)", "layout:$(t.name)"))
    end
    return choices
end

# Set the model that the Appearance dialog repeats to the current choices (see `default_tab_choices`). Called when either
# kind of template is read again.
function reload_default_tab_choices!(win::WindowState)
    n = length(win.default_tab_list)
    n > 0 && QML.remove_rows!(win.default_tab_list, 1, n)
    for choice in default_tab_choices(win)
        push!(win.default_tab_list, choice)
    end
    return nothing
end

# The rectangles of the panes of `layout`, as the tuples that the settings files hold.
layout_tuples(layout::AbstractVector{PaneLayout.Cell}) = [(c.row, c.col, c.rows, c.cols) for c in layout]

# Save the placement of the panes of the MPI tab `id` as the layout template `name`, in the local project when
# `local_layer` is true, else in the global settings file (see `Settings.save_layout_template`). The placement of the rank
# groups is saved only when the tab has placed them, after a group was moved or resized. Returns "" when it was saved,
# else the message for the user, and nothing is written.
function save_layout_template!(win::WindowState, id::Int, name::AbstractString, local_layer::Bool)
    mpi = mpi_state(win, id, "a layout template")
    placed = mpi.group_layout !== nothing
    try
        Settings.save_layout_template(win.locations, name, mpi.grid_columns, layout_tuples(mpi.layout),
            placed ? mpi.group_columns : nothing, placed ? layout_tuples(mpi.group_layout) : nothing;
            group_specs = placed ? [g.spec for g in mpi.groups] : nothing, local_layer)
    catch err
        (err isa ArgumentError || err isa Settings.SettingsError) || rethrow()
        return err.msg
    end
    reload_layout_templates!(win)
    return ""
end

# Replace the placement of the panes of the MPI tab `id` with that of the layout template `name`. Returns "" when the
# placement was replaced, else the message for the user, and the placement is unchanged. The template is refused when it
# does not fit the tab: it must place as many rank panes as the tab has ranks, and when it places the rank groups, as many
# groups as the tab has. A template without a placement of the rank groups returns them to the default grid.
function select_layout_template!(win::WindowState, id::Int, name::AbstractString)
    mpi = mpi_state(win, id, "a layout template")
    template = find_layout_template(win, name)
    template === nothing && return "there is no layout template named \"$name\""
    message = layout_template_error(template, mpi.nranks, length(mpi.groups))
    message == "" || return message
    layout = [PaneLayout.Cell(c...) for c in template.cells]
    group_layout = template.group_cells === nothing ? nothing : [PaneLayout.Cell(c...) for c in template.group_cells]
    mpi.layout = layout
    mpi.grid_columns = template.columns
    sync_layout_props!(mpi)
    mpi.group_layout = group_layout
    if group_layout !== nothing
        mpi.group_columns = template.group_columns
    end
    sync_group_layout_props!(mpi)
    return ""
end

# The message for why the layout template `template` cannot be applied to a tab of `nranks` ranks and `ngroups` rank
# groups, or "" when it can. The template must place as many panes as the tab has ranks, and when it places the rank
# groups, as many groups as the tab has.
function layout_template_error(template::Settings.LayoutTemplateState, nranks::Integer, ngroups::Integer)
    name = template.name
    nplaced = length(template.cells)
    nplaced == nranks || return "layout template $(repr(name)) places $nplaced panes, but this tab has $nranks ranks"
    try
        PaneLayout.check_layout([PaneLayout.Cell(c...) for c in template.cells], template.columns)
    catch err
        err isa ArgumentError || rethrow()
        return "layout template $(repr(name)) is not a valid layout: $(err.msg)"
    end
    template.group_cells === nothing && return ""
    ngroup_cells = length(template.group_cells)
    ngroup_cells == ngroups ||
        return "layout template $(repr(name)) places $ngroup_cells rank groups, but this tab has $ngroups"
    try
        PaneLayout.check_layout([PaneLayout.Cell(c...) for c in template.group_cells], template.group_columns)
    catch err
        err isa ArgumentError || rethrow()
        return "layout template $(repr(name)) is not a valid layout of the rank groups: $(err.msg)"
    end
    return ""
end

# Delete the layout template `name` from the settings files. Returns "" when it was deleted, else the message for the user.
function delete_layout_template!(win::WindowState, name::AbstractString)
    try
        Settings.delete_layout_template(win.locations, name)
    catch err
        (err isa ArgumentError || err isa Settings.SettingsError) || rethrow()
        return err.msg
    end
    reload_layout_templates!(win)
    return ""
end

function mpi_state(win::WindowState, id::Int, what::AbstractString)
    tab = win.tabs.tabs[TabSet.index_of(win.tabs, id)]
    tab.kind === :mpi || error("tab $id is not an MPI tab, so it has no $what")
    return tab.state
end

# Set the window properties that the Mode menu reads for the selected tab: `modeEnabled` is true when it is an MPI
# tab, and then `mode` is "separate", "combined" or "groups", `primaryRank` is the primary rank and `primaryCount` is
# the tab's number of ranks. `hasGroups` is true when the tab has rank groups. `hasGroupTemplates` is true when the
# window has group templates. For any other tab, or no tab, they are "separate", 0, 0 and false.
function sync_mode_props!(win::WindowState)
    tab = selected_tab(win)
    mpi = tab !== nothing && tab.kind === :mpi ? tab.state : nothing
    values = (modeEnabled = mpi !== nothing, mode = mpi === nothing ? "separate" : String(mpi.mode),
        primaryRank = mpi === nothing ? 0 : mpi.primary, primaryCount = mpi === nothing ? 0 : mpi.nranks,
        hasGroups = mpi !== nothing && !isempty(mpi.groups), hasGroupTemplates = !isempty(win.group_templates),
        hasLayoutTemplates = !isempty(win.layout_templates), rearranging = mpi !== nothing && mpi.rearranging)
    for (key, value) in pairs(values)
        k = String(key)
        value == win.props[k] || (win.props[k] = value)
    end
    return nothing
end

# Toggle the zoom from the Zoom button of the rank pane `view`. The selection is not changed: while a rank is
# zoomed, a Select button still changes the selection, which takes effect when the zoom ends. Throws if `view`
# is not a rank pane of an MPI tab.
function toggle_zoom_pane!(win::WindowState, view::TabView)
    mpi = mpi_tab_of(win, view)
    mpi === nothing && error("pane $(view.id) is not a rank pane of an MPI tab, so it cannot be zoomed")
    toggle_zoom!(mpi, view.rank)
    show_selection!(win)
    sync_selection_props!(mpi)
    return nothing
end

# Toggle the selection from the Select button of the rank pane `view`. Throws if `view` is not a rank pane
# of an MPI tab.
function toggle_rank_pane!(win::WindowState, view::TabView)
    mpi = mpi_tab_of(win, view)
    mpi === nothing && error("pane $(view.id) is not a rank pane of an MPI tab, so it has no rank to select")
    toggle_rank!(mpi, view.rank)
    sync_selection_props!(mpi)
    return nothing
end

# Set the properties that QML reads for the selection. `selected` is true for the pane of a rank in
# `mpi.selected`, which shows its Select button as checked. `dimmed` is true for a pane that does not receive
# input from the focused pane (see `route_targets`). `routing` is the bar's text (see `routing_text`).
# `canReset` is true while a rank is selected or zoomed, which enables the Reset button.
function sync_selection_props!(mpi::MpiTab)
    receivers = Set(v.rank for v in route_targets(mpi))
    for view in mpi.views
        selected = view.rank in mpi.selected
        selected == view.props["selected"] || (view.props["selected"] = selected)
        dimmed = !(view.rank in receivers)
        dimmed == view.props["dimmed"] || (view.props["dimmed"] = dimmed)
    end
    for group in mpi.groups
        selected = group.id in mpi.selected_groups
        selected == group.props["selected"] || (group.props["selected"] = selected)
        zoomed = group.id == mpi.zoomed_group
        zoomed == group.props["zoomed"] || (group.props["zoomed"] = zoomed)
    end
    group_zoomed = mpi.zoomed_group !== nothing
    group_zoomed == mpi.props["groupZoomed"] || (mpi.props["groupZoomed"] = group_zoomed)
    routing = routing_text(mpi)
    routing == mpi.props["routing"] || (mpi.props["routing"] = routing)
    can_reset = if mpi.mode === :groups
        !isempty(mpi.selected_groups) || mpi.zoomed_group !== nothing
    else
        !isempty(mpi.selected) || mpi.zoomed !== nothing
    end
    can_reset == mpi.props["canReset"] || (mpi.props["canReset"] = can_reset)
    can_reset_layout = mpi.mode !== :combined
    can_reset_layout == mpi.props["canResetLayout"] || (mpi.props["canResetLayout"] = can_reset_layout)
    return nothing
end

# Messages for the outcomes of `RankEntry.key_step` that are errors. The entry stays open after each of them.
const ENTRY_ERRORS = Dict{Symbol, String}(
    :invalid => "Type a pane number, then Enter. Escape cancels.",
    :too_long => "A pane number has at most $(RankEntry.MAX_DIGITS) digits.")

# Set the properties that QML reads for the pane-number entry: the prompt while the entry is in progress, and the
# error that the last key or Enter gave. Both are empty when there is nothing to show.
function sync_entry_props!(mpi::MpiTab)
    entry = mpi.entry
    prompt = entry === nothing ? "" :
        "$(Settings.LABELS[entry.action]) pane: $(entry.digits)  (Enter applies, Escape cancels)"
    prompt == mpi.props["entry"] || (mpi.props["entry"] = prompt)
    error_text = mpi.entry_error === nothing ? "" : mpi.entry_error
    error_text == mpi.props["entryError"] || (mpi.props["entryError"] = error_text)
    return nothing
end

# The pane that Enter applies the entry to, or the message that says why there is none. `digits` is the number that
# the entry holds. Pane numbers are the ranks, as the pane labels show them.
function entry_target(mpi::MpiTab, digits::AbstractString)
    isempty(digits) && return "Type a pane number before Enter."
    rank = parse(Int, digits)
    0 <= rank < mpi.nranks || return "There is no pane $rank. This MPI tab has panes 0 to $(mpi.nranks - 1)."
    i = findfirst(v -> v.rank == rank, mpi.views)
    i === nothing && return "Pane $rank has not started yet."
    return mpi.views[i]
end

# The group pane that Enter applies the entry of the groups mode to, or the message that says why there is none. Group
# panes are numbered from 0, as their labels show.
function group_entry_target(mpi::MpiTab, digits::AbstractString)
    isempty(digits) && return "Type a pane number before Enter."
    isempty(mpi.groups) && return "There are no group panes."
    number = parse(Int, digits)
    0 <= number < length(mpi.groups) ||
        return "There is no group pane $number. The group panes are 0 to $(length(mpi.groups) - 1)."
    return mpi.groups[number + 1]
end

# Apply the entry of `mpi` to its pane, with the Select or Zoom button's function for the entry's action, and leave
# the entry mode. An entry that names no pane keeps the mode, and shows the reason. In the groups mode the pane is a
# group pane, named by its number.
function apply_entry!(win::WindowState, mpi::MpiTab)
    entry = mpi.entry
    if mpi.mode === :groups
        target = group_entry_target(mpi, entry.digits)
        if target isa String
            mpi.entry_error = target
        else
            entry.action === :select ? toggle_group_selection!(mpi, target.id) : toggle_group_zoom!(mpi, target.id)
            mpi.entry = nothing
            mpi.entry_error = nothing
            sync_selection_props!(mpi)
        end
        sync_entry_props!(mpi)
        return nothing
    end
    target = entry_target(mpi, entry.digits)
    if target isa String
        mpi.entry_error = target
    else
        entry.action === :select ? toggle_rank_pane!(win, target) : toggle_zoom_pane!(win, target)
        mpi.entry = nothing
        mpi.entry_error = nothing
    end
    sync_entry_props!(mpi)
    return nothing
end

# Called from QML for each key press in a rank pane, before the pane sends it (see Pane.qml). A Select or Zoom
# shortcut starts the pane-number entry of its MPI tab, and while the entry is in progress every key is handled here.
# The Reset shortcut resets the selection at once (see `shortcut_key!`). Returns true when the key was handled, so that
# no rank receives it. A pane of a REPL tab handles no key.
function shortcut_key_pane!(win::WindowState, view::TabView, key::Integer, modifiers::Integer)
    mpi = mpi_tab_of(win, view)
    mpi === nothing && return false
    return shortcut_key!(win, mpi, key, modifiers)
end

# Handle a key press in the MPI tab `mpi` (see `shortcut_key_pane!`). Returns whether the key was handled.
# The Reset view and Reset layout shortcuts are handled here, not by `RankEntry`: each cancels the entry in progress, if any,
# then resets the selection or the layout, whether or not anything is selected.
function shortcut_key!(win::WindowState, mpi::MpiTab, key::Integer, modifiers::Integer)
    action = Settings.shortcut_action(key, modifiers, win.shortcuts)
    if action === :reset || action === :reset_layout
        mpi.entry = nothing
        mpi.entry_error = nothing
        sync_entry_props!(mpi)
        action === :reset ? reset_selection!(win, mpi) : reset_layout!(mpi)
        return true
    end
    next, outcome = RankEntry.key_step(mpi.entry, key, modifiers, action)
    outcome === :pass && return false
    if outcome === :apply
        apply_entry!(win, mpi)
        return true
    end
    mpi.entry = next
    mpi.entry_error = get(ENTRY_ERRORS, outcome, nothing)
    sync_entry_props!(mpi)
    return true
end

# Deliver input from the focused pane `view`, by calling `send(target)` for each pane that receives it.
# In a REPL tab that is `view` alone. In an MPI tab it is every pane from `route_targets`, and the result is
# whether `send` succeeded for `view`, which is false when `view` does not receive input.
function route_input!(send, win::WindowState, view::TabView)
    mpi = mpi_tab_of(win, view)
    mpi === nothing && return send(view)
    sent = false
    for target in route_targets(mpi)
        ok = send(target)
        target === view && (sent = ok)
    end
    return sent
end

# Called from QML for each key press in a pane. Returns whether the focused pane's key was sent.
key_input!(win::WindowState, view::TabView, key, text, modifiers) =
    route_input!(target -> key_pressed!(target, key, text, modifiers), win, view)

# Called from QML for each paste in a pane. Returns whether the focused pane's text was sent.
paste_input!(win::WindowState, view::TabView, text) = route_input!(target -> paste_text!(target, text), win, view)

# Called from QML for each key press. Returns whether the key was sent, so that QML accepts only
# the events that were handled. Input is ignored once the child has exited. Each pane encodes the key with
# its own terminal state, since application-cursor mode is set per rank.
function key_pressed!(view::TabView, key, text, modifiers)
    st = view.session
    is_started(st.repl) || error("keyboard input before the session has started")
    bytes = key_bytes(Int(key), text, Int(modifiers); application_cursor = application_cursor(st.repl.term))
    bytes === nothing && return false
    return send_bytes!(view, bytes)
end

# Apply a change to the selection, then update the properties that QML reads.
function selection_op!(view::TabView, f)
    f(view.session.pane)
    sync_props!(view)
    return nothing
end

# A change that ends a selection gesture: the selected text becomes the PRIMARY selection, if any.
function selection_end_op!(view::TabView, f)
    selection_op!(view, f)
    set_primary_selection!(selected_text(view.session.pane))
    return nothing
end

selection_end!(view::TabView) = selection_end_op!(view, select_end!)

# Layout of Qt 6's QLatin1String, passed by value: the size, then the data pointer.
struct QLatin1StringView
    size::Int
    data::Ptr{UInt8}
end

# Make `text` the PRIMARY selection, to paste elsewhere with the middle button. Selecting text in a
# QML TextEdit from code did not publish PRIMARY under Xvfb, so the text is given to Qt's clipboard
# directly. Empty text is not published, so a click that clears the highlight leaves PRIMARY as it was.
#
# The QString is stored as Qt 6's QArrayDataPointer<char16_t>: three words (shared-data pointer,
# data pointer, size). After the clipboard has taken its copy, QString::operator=(QLatin1String) with
# an empty string drops the QString's reference to the shared data, so this code never touches Qt's
# reference counts. The layouts used here were checked against the Qt 6 headers only, hence
# `qt_check_version`.
function set_primary_selection!(text::Union{Nothing, String})
    (text === nothing || isempty(text)) && return nothing
    qt_check_version()
    clipboard = ccall(qt_symbol(:_ZN15QGuiApplication9clipboardEv), Ptr{Cvoid}, ())
    clipboard == C_NULL && error("no clipboard: the QML application is not running")
    units = transcode(UInt16, text)
    qstring = Ref{NTuple{3, UInt}}((0, 0, 0))
    empty = Ref{UInt8}(0)
    GC.@preserve units qstring empty begin
        p = Base.unsafe_convert(Ptr{Cvoid}, qstring)
        ccall(qt_symbol(:_ZN7QStringC1EPK5QCharx), Cvoid, (Ptr{Cvoid}, Ptr{UInt16}, Int),
            p, pointer(units), length(units))
        ccall(qt_symbol(:_ZN10QClipboard7setTextERK7QStringNS_4ModeE), Cvoid,
            (Ptr{Cvoid}, Ptr{Cvoid}, Cint), clipboard, p, QT_CLIPBOARD_SELECTION)
        ccall(qt_symbol(:_ZN7QStringaSE13QLatin1String), Cvoid, (Ptr{Cvoid}, QLatin1StringView),
            p, QLatin1StringView(0, Base.unsafe_convert(Ptr{UInt8}, empty)))
    end
    return nothing
end

# The text of the PRIMARY selection, which holds the text last selected in any application, or "" when it is empty.
# QClipboard::text(Mode) returns its QString by value, so the result is written to a buffer of the QString's size. The
# copy is taken before the QString is emptied, which drops its reference to the shared data, as in
# `set_primary_selection!`.
function primary_selection_text()
    qt_check_version()
    clipboard = ccall(qt_symbol(:_ZN15QGuiApplication9clipboardEv), Ptr{Cvoid}, ())
    clipboard == C_NULL && error("no clipboard: the QML application is not running")
    qstring = Ref{NTuple{3, UInt}}((0, 0, 0))
    empty = Ref{UInt8}(0)
    units = UInt16[]
    GC.@preserve qstring empty begin
        p = Base.unsafe_convert(Ptr{Cvoid}, qstring)
        ccall(qt_symbol(:_ZNK10QClipboard4textENS_4ModeE), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Cint),
            p, clipboard, QT_CLIPBOARD_SELECTION)
        _, data, n = qstring[]
        n == 0 || (units = copy(unsafe_wrap(Vector{UInt16}, Ptr{UInt16}(data), Int(n))))
        ccall(qt_symbol(:_ZN7QStringaSE13QLatin1String), Cvoid, (Ptr{Cvoid}, QLatin1StringView),
            p, QLatin1StringView(0, Base.unsafe_convert(Ptr{UInt8}, empty)))
    end
    return transcode(String, units)
end

# Qt's `qVersion` (C linkage) returns the version string of the loaded QtCore.
function qt_check_version()
    version = unsafe_string(ccall(qt_symbol(:qVersion), Cstring, ()))
    startswith(version, "6.") || error(
        "the QString layout was verified for Qt 6 only, but the loaded Qt is version $version")
    return nothing
end

# Qt symbol `name` from the libraries already loaded into the process. Linux only.
function qt_symbol(name::Symbol)
    ptr = ccall(:dlsym, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring), C_NULL, name)
    ptr == C_NULL && error("Qt symbol $name is not loaded")
    return ptr
end

# Called from QML with the clipboard text for Ctrl+Shift+V. Returns whether anything was sent.
function paste_text!(view::TabView, text)
    is_started(view.session.repl) || error("paste before the session has started")
    isempty(text) && return false
    return send_bytes!(view, paste_bytes(text; bracketed = bracketed_paste(view.session.repl.term)))
end

# Queue bytes for the child. The pane then follows the bottom, since the child's echo follows input.
# Returns false, and does nothing else, when the child has ended, its connection has failed, or its job was
# killed.
function send_bytes!(view::TabView, bytes::Vector{UInt8})
    (view.failure === nothing && !view.killed) || return false
    ReplPane.send_input!(view.session, bytes) || return false
    sync_props!(view)
    return true
end

function scrolled!(view::TabView, first, count, at_end)
    shift = user_scrolled!(view.session.pane, Int(first), Int(count), Bool(at_end))
    sync_props!(view)
    return shift
end

# Load the shortcuts from the settings files into `win`, and set the properties that QML reads. A settings file that
# cannot be read, or that holds an invalid value, throws `Settings.SettingsError`, and `win` is then unchanged.
function reload_shortcuts!(win::WindowState)
    win.shortcuts = Settings.load_shortcuts(win.locations)
    sync_shortcut_props!(win)
    return nothing
end

# The prefix of the properties that the Shortcuts dialog reads for action `a`, such as "shortcutResetLayout" for the
# label "Reset layout".
shortcut_property(a::Symbol) = "shortcut" * join(uppercasefirst.(split(Settings.LABELS[a])))

# Set the properties that the Shortcuts dialog reads. For each action these are its effective shortcut, where it
# comes from, its value without the local layer, and whether it has a local value. `localAvailable` says whether a
# shortcut can be stored in the local project, `localReason` says why not, and `localRule` says which rule chose the
# project.
function sync_shortcut_props!(win::WindowState)
    for a in Settings.ACTIONS
        st = win.shortcuts[a]
        name = shortcut_property(a)
        win.props[name] = st.value
        win.props[name * "Source"] = Settings.source_label(st.source)
        win.props[name * "Inherited"] = st.inherited
        win.props[name * "Local"] = st.local_value !== nothing
    end
    project = win.locations.project
    reason = Settings.local_unavailable_reason(project)
    win.props["localAvailable"] = reason === nothing
    win.props["localReason"] = reason === nothing ? "" : reason
    win.props["localFile"] = reason === nothing ? Settings.local_preferences_file(project.file) : ""
    win.props["localRule"] = project.rule
    return nothing
end

# Called when the Shortcuts dialog opens: the settings are read again, so that the dialog shows what the files hold.
# Returns the error for the dialog, or "" when they were read.
function shortcut_dialog_open!(win::WindowState)
    try
        reload_shortcuts!(win)
    catch err
        err isa Settings.SettingsError || rethrow()
        return err.msg
    end
    return ""
end

# Called from the Shortcuts dialog for each key press while a field captures a shortcut (see `Settings.capture_shortcut`).
# Returns "shortcut:TEXT" with the canonical shortcut, "ignore" for a modifier key alone, "cancel" for Escape, or
# "error:MESSAGE" for a key that is not a shortcut key, which the dialog shows.
function capture_key_result(key, modifiers)
    try
        kind, text = Settings.capture_shortcut(key, modifiers)
        return kind === :shortcut ? "shortcut:" * text : String(kind)
    catch err
        err isa ArgumentError || rethrow()
        return "error:" * err.msg
    end
end

# Called from the Shortcuts dialog's OK button, with the text and the local box of each action (see
# `Settings.apply_shortcuts`). Returns the error for the dialog, or "" when the shortcuts were stored. Nothing is
# written when the dialog's values are invalid.
function shortcut_dialog_apply!(win::WindowState, rows::AbstractString)
    try
        win.shortcuts = Settings.apply_shortcuts(win.locations, shortcut_drafts(rows))
    catch err
        (err isa ArgumentError || err isa Settings.SettingsError) || rethrow()
        return err.msg
    end
    sync_shortcut_props!(win)
    return ""
end

# The drafts of the Shortcuts dialog for `Settings.apply_shortcuts`, from its rows: one line for each action, as the
# action's name, its text and "true" or "false" for whether it is stored for this project, separated by tabs. Throws
# `ArgumentError` for a line of another form, or when the rows do not give every action once.
function shortcut_drafts(rows::AbstractString)
    drafts = Dict{Symbol, Tuple{String, Bool}}()
    for line in split(rows, '\n'; keepempty = false)
        fields = split(line, '\t')
        length(fields) == 3 && fields[3] in ("true", "false") ||
            throw(ArgumentError("the shortcut row $(repr(line)) is not an action, a shortcut and a box"))
        action = Symbol(fields[1])
        action in Settings.ACTIONS || throw(ArgumentError("unknown shortcut action $(repr(fields[1]))"))
        haskey(drafts, action) && throw(ArgumentError("the shortcut $(repr(fields[1])) is given twice"))
        drafts[action] = (String(fields[2]), fields[3] == "true")
    end
    Set(keys(drafts)) == Set(Settings.ACTIONS) ||
        throw(ArgumentError("the shortcut rows do not give every action"))
    return drafts
end

# Load the appearance settings into `win`, and set the properties that QML reads. A settings file that cannot be read,
# or that holds an invalid value, throws `Settings.SettingsError`, and `win` is then unchanged.
function reload_appearance!(win::WindowState)
    win.appearance = Settings.load_appearance(win.locations)
    sync_appearance_props!(win)
    return nothing
end

# Set the properties that the Appearance dialog and the window's start-up read: the effective values, and for each
# setting where it comes from and whether it is stored for this project. `windowWidth` and `windowHeight` are in
# characters. The local-project availability is in the properties set by `sync_shortcut_props!`.
function sync_appearance_props!(win::WindowState)
    a = win.appearance
    win.props["maximiseWindow"] = a.maximise.value
    win.props["maximiseSource"] = Settings.source_label(a.maximise.source)
    win.props["maximiseLocal"] = a.maximise.local_value !== nothing
    win.props["windowWidth"] = a.size.value.width
    win.props["windowHeight"] = a.size.value.height
    win.props["sizeSource"] = Settings.source_label(a.size.source)
    win.props["sizeLocal"] = a.size.local_value !== nothing
    win.props["defaultTab"] = a.default_tab.value
    win.props["defaultTabSource"] = Settings.source_label(a.default_tab.source)
    win.props["defaultTabLocal"] = a.default_tab.local_value !== nothing
    win.props["defaultFontSize"] = a.font_size.value
    win.props["defaultFontSizeSource"] = Settings.source_label(a.font_size.source)
    win.props["defaultFontSizeLocal"] = a.font_size.local_value !== nothing
    # The built-in defaults, which the dialog's Reset buttons fill in.
    win.props["builtinWidth"] = Settings.APPEARANCE_DEFAULT_SIZE.width
    win.props["builtinHeight"] = Settings.APPEARANCE_DEFAULT_SIZE.height
    win.props["builtinFontSize"] = Settings.APPEARANCE_DEFAULT_FONT_SIZE
    return nothing
end

# Set the properties that scale the window's font sizes: `fontSize` is the base font size of the window in pixels, and
# `fontScale` the factor that QML applies to each size it writes for `Settings.FONT_SIZE_NOMINAL`.
function sync_font_props!(win::WindowState)
    win.props["fontSize"] = win.font_size
    win.props["fontScale"] = Settings.font_scale(win.font_size)
    return nothing
end

# Set the base font size of this window, which takes effect at once. The stored default is not changed.
function set_font_size!(win::WindowState, font_size::Integer)
    win.font_size = font_size
    sync_font_props!(win)
    return nothing
end

# Called when the Appearance dialog opens: the settings are read again, so that the dialog shows what the files hold.
# Returns the error for the dialog, or "" when they were read.
function appearance_dialog_open!(win::WindowState)
    try
        reload_appearance!(win)
    catch err
        err isa Settings.SettingsError || rethrow()
        return err.msg
    end
    return ""
end

# Called from the Appearance dialog's OK button (see `Settings.apply_appearance`). `font_size` is the stored default
# font size, and `window_font_size` the font size of this window, which is not stored. Returns the error for the dialog,
# or "" when the settings were stored. Nothing is written, and the window's font size is unchanged, when a value of the
# dialog is invalid.
function appearance_dialog_apply!(win::WindowState, maximise::Bool, maximise_local::Bool, width::AbstractString,
        height::AbstractString, size_local::Bool, default_tab::AbstractString, default_tab_local::Bool,
        font_size::AbstractString, font_size_local::Bool, window_font_size::AbstractString)
    try
        window_size = Settings.parse_font_size_text(window_font_size, "Font size of this window")
        win.appearance = Settings.apply_appearance(win.locations; maximise, maximise_local, width, height, size_local,
            default_tab, default_tab_local, font_size, font_size_local)
        set_font_size!(win, window_size)
    catch err
        (err isa ArgumentError || err isa Settings.SettingsError) || rethrow()
        return err.msg
    end
    sync_appearance_props!(win)
    return ""
end

# Close every tab's session and complete its log (see `ReplPane.shutdown!`), and shut down every MPI job
# (see `close_mpi!`). Every tab is shut down even if one fails; the first failure is then rethrown.
function shutdown!(win::WindowState)
    failures = Any[]
    for tab in win.tabs.tabs
        try
            if tab.kind === :mpi
                close_mpi!(win, tab.state)
            else
                ReplPane.shutdown!(tab.state.session)
            end
        catch e
            push!(failures, e)
        end
    end
    isempty(failures) || throw(first(failures))
    return nothing
end

include("GuiWorkload.jl")

end # module Gui
