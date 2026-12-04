"""
    Resources

Locations of the QML files and the wrapper script. From a package installation, they are read from the `src`
directory. A compiled app built with JuliaC has no `src` directory when it runs, so it reads them from
`share/MPIEnsemble` in its bundle, next to the `bin` directory of the executable. The build must copy `src/qml`
and `src/wrapper` to `share/MPIEnsemble`.
"""
module Resources

export resource_path

# A literal, so that the value is fixed when the package is compiled.
const SOURCE_DIR = @__DIR__

"""
    resource_path(parts...) -> String

The path of `parts` in the resource directory, which is `src` (`SOURCE_DIR`) when that directory exists, and
otherwise `share/MPIEnsemble` in the bundle of a compiled app. For example, `resource_path("qml", "Main.qml")`.
"""
function resource_path(parts::AbstractString...)
    isdir(SOURCE_DIR) && return joinpath(SOURCE_DIR, parts...)
    return joinpath(dirname(Sys.BINDIR), "share", "MPIEnsemble", parts...)
end

end # module Resources
