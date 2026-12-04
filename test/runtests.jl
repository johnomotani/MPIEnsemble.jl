using Test
using TOML

# Loading MPIEnsemble creates Qt's application object, which needs a platform plugin. Without a display, the
# offscreen plugin is used, so that the tests run headless. Set before MPIEnsemble is loaded.
if !any(key -> haskey(ENV, key), ("DISPLAY", "WAYLAND_DISPLAY", "QT_QPA_PLATFORM"))
    ENV["QT_QPA_PLATFORM"] = "offscreen"
end
using MPIEnsemble

@testset "MPIEnsemble" begin
    @testset "fully precompiled" begin
        @test MPIEnsemble.fully_precompiled
    end
    include("test_rankspec.jl")
    include("test_main.jl")
    include("test_gui.jl")
    include("test_gui_mpi.jl")
    include("test_pty.jl")
    include("test_pty_output.jl")
    include("test_repl_session.jl")
    include("test_repl_edit.jl")
    include("test_keymap.jl")
    include("test_vtparse.jl")
    include("test_linelog.jl")
    include("test_output_compare.jl")
    include("test_combined_stream.jl")
    include("test_panemodel.jl")
    include("test_selection.jl")
    include("test_tall_rows.jl")
    include("test_scrollbar.jl")
    include("test_tabset.jl")
    include("test_repl_pane.jl")
    include("test_repl_connection.jl")
    include("test_mpi_tab.jl")
    include("test_rank_shortcuts.jl")
    include("test_mode.jl")
    include("test_combined_pane.jl")
    include("test_rank_groups.jl")
    include("test_group_templates.jl")
    include("test_rank_count.jl")
    include("test_launch_dialog.jl")
    include("test_rank_entry.jl")
    include("test_pane_layout.jl")
    include("test_rearrange.jl")
    include("test_layout_templates.jl")
    include("test_default_tab.jl")
    include("test_settings.jl")
    include("test_settings_dialog.jl")
    include("test_appearance.jl")
    include("test_wrapper.jl")
    include("test_mpi_launcher.jl")
end
