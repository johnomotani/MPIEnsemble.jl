# Opens the window with an MPI tab of three ranks, in the process that runs it, and drives the tab from Julia: it adds rank
# groups, moves and resizes panes in the groups and separate modes, and then closes the window. The ranks are started by the
# fake launcher, given as the first argument, with the fake wrapper, given as the second. Prints "window returned" when the
# window has closed. Any error stops the process with a non-zero status.

using MPIEnsemble

const LAUNCHER, WRAPPER = ARGS

# Loading the GUI code is part of the first call to a GUI function (see MPIEnsemble.gui_function).
MPIEnsemble.gui_function(:WINDOW_OPEN)
const G = Base.invokelatest(getfield, MPIEnsemble, :Gui)

win = G.WindowState("", nothing, 3; launch_options = (launcher = Cmd(["sh", LAUNCHER]), wrapper = WRAPPER, timeout = 60))
G.reload_shortcuts!(win)
G.reload_appearance!(win)
G.reload_group_templates!(win)
G.reload_layout_templates!(win)
G.register_functions!(win)
G.WINDOW_OPEN[] = true
try
    G.QML.loadqml(G.QML_MAIN; tabModel = win.tab_rows, replModel = win.repl_panes, mpiTabs = win.mpi_tabs,
        windowProps = win.props, templateList = win.template_list, layoutTemplateList = win.layout_template_list,
        defaultTabList = win.default_tab_list)
    G.register_qml_teardown!()
    G.open_startup_tab!(win)
    tab = only(t for t in win.tabs.tabs if t.kind === :mpi)
    mpi = tab.state
    deadline = time() + 120
    stage = 0
    stage_start = 0.0
    while G.WINDOW_OPEN[]
        G.QML.process_events()
        G.check_failure!(win)
        G.service!(win)
        G.check_failure!(win)
        if stage == 0 && mpi.props["panes"]
            # Two groups make the groups mode, which shows one group pane per group.
            G.add_rank_group!(win, tab.id, "0,1") == "" || error("the group \"0,1\" was not added")
            G.add_rank_group!(win, tab.id, "2") == "" || error("the group \"2\" was not added")
            stage = 1
            stage_start = time()
        elseif stage == 1 && time() - stage_start > 1
            G.set_rearranging!(win, mpi, true)
            G.resize_group!(mpi, mpi.groups[1].id, 1, 2)
            G.move_group!(mpi, mpi.groups[2].id, mpi.groups[1].id)
            # Back to the rank panes, which can be moved too.
            G.set_mode!(win, mpi, :separate)
            G.resize_rank!(mpi, 0, 1, 2)
            G.move_rank!(mpi, 2, 0)
            stage = 2
            stage_start = time()
        elseif stage == 2 && time() - stage_start > 1
            G.WINDOW_OPEN[] = false
        end
        time() > deadline && error("the MPI tab did not reach its panes in time")
        sleep(0.005)
    end
    println("window returned")
finally
    G.WINDOW_OPEN[] = false
    G.shutdown!(win)
end
