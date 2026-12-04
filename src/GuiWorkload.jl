# The window session that the package runs under `@compile_workload` (see `MPIEnsemble`). It opens a window with an MPI
# tab, shows the combined output, adds two rank groups one after the other, opens a serial REPL tab and closes the
# window. Each step calls the function that the QML action for it calls, and the event loop runs between steps.
# Throws if a step does not finish within `WORKLOAD_TIMEOUT` seconds, or if the window reports an error.

const WORKLOAD_RANKS = 2
const WORKLOAD_TIMEOUT = 120

# Run the event loop until `done()` is true. `what` completes the message "the window did not ..." if it times out.
function workload_wait!(win::WindowState, done::Function, what::AbstractString)
    deadline = time() + WORKLOAD_TIMEOUT
    while !done()
        time() > deadline && error("the window did not $what within $WORKLOAD_TIMEOUT s")
        QML.process_events()
        check_failure!(win)
        service!(win)
        check_failure!(win)
        sleep(0.005)
    end
    return nothing
end

function workload!()
    if Sys.islinux() && !any(key -> !isempty(get(ENV, key, "")), ("DISPLAY", "WAYLAND_DISPLAY", "QT_QPA_PLATFORM"))
        println(stderr, "MPIEnsemble: no display: set DISPLAY (X11) or WAYLAND_DISPLAY (Wayland) to open the window")
        return false
    end
    if Sys.islinux() && isempty(get(ENV, "XDG_RUNTIME_DIR", ""))
        println(stderr, "MPIEnsemble: no XDG_RUNTIME_DIR: set explicitly or MPI will error")
        return false
    end
    WINDOW_OPEN[] && error("the MPIEnsemble window is already open in this process")
    win = WindowState("", nothing, WORKLOAD_RANKS)
    reload_shortcuts!(win)
    reload_appearance!(win)
    set_font_size!(win, win.appearance.font_size.value)
    reload_group_templates!(win)
    reload_layout_templates!(win)
    register_functions!(win)
    WINDOW_OPEN[] = true
    try
        QML.loadqml(Resources.resource_path("qml", "Main.qml"); tabModel = win.tab_rows, replModel = win.repl_panes, mpiTabs = win.mpi_tabs,
            windowProps = win.props, templateList = win.template_list,
            layoutTemplateList = win.layout_template_list, defaultTabList = win.default_tab_list)
        register_qml_teardown!()

        open_startup_tab!(win)
        mpi = only(t for t in win.tabs.tabs if t.kind === :mpi).state
        workload_wait!(win, () -> mpi.props["panes"], "show its rank panes")

        set_mode!(win, mpi, :combined)
        workload_wait!(win, () -> mpi.props["combined"], "show the combined output")

        add_rank_group!(win, mpi_tab_id(win), "0")
        workload_wait!(win, () -> length(mpi.groups) == 1 && all(g -> g.view !== nothing, mpi.groups),
            "show the first rank group")
        add_rank_group!(win, mpi_tab_id(win), "1")
        workload_wait!(win, () -> length(mpi.groups) == 2 && all(g -> g.view !== nothing, mpi.groups),
            "show the second rank group")

        launch_serial!(win)
        serial = last(win.tabs.tabs).state
        workload_wait!(win, () -> serial.session.prompt_seen, "show the Julia prompt of the serial REPL")

        for tab in win.tabs.tabs
            request_close!(win, tab.id)
        end
        workload_wait!(win, () -> !WINDOW_OPEN[], "close")
    finally
        WINDOW_OPEN[] = false
        shutdown!(win)
        # The package image keeps the values that module globals have when precompilation ends. The teardown is
        # registered again by the first window of each session, so the flag must not be kept set.
        QML_TEARDOWN_REGISTERED[] = false
    end
    return true
end

# The id of the only MPI tab of `win`, for the calls that take a tab id.
mpi_tab_id(win::WindowState) = only(t.id for t in win.tabs.tabs if t.kind === :mpi)
