#!/bin/sh
# Builds the MPIEnsemble app with JuliaC into the directory build/ of this project. The executable is build/ensemble,
# a symbolic link to build/bin/ensemble. The bundle holds the libraries of the executable, and the QML files and the
# wrapper script under share/MPIEnsemble. JuliaC is installed in the environment build/juliac-env, which the script
# creates.
#
# Usage: scripts/build_app.sh
#
# If build/ already exists, the script asks whether to overwrite the executable. A "y" answer removes everything in
# build/ except build/juliac-env, and updates that environment to the latest versions. Any other answer stops the
# script, with build/ unchanged.
set -eu

if ! command -v julia >/dev/null 2>&1; then
    echo "build_app.sh: julia was not found on PATH" >&2
    exit 1
fi

script_dir=$(cd "$(dirname "$0")" && pwd)
project=$(cd "$script_dir/.." && pwd)
build="$project/build"
juliac_env="$build/juliac-env"

if [ -e "$build" ]; then
    printf 'build_app.sh: %s already exists. Overwrite the existing executable? [y/N] ' "$build" >&2
    answer=""
    read -r answer || true
    case "$answer" in
        y|Y|yes|YES) ;;
        *)
            echo "build_app.sh: stopped; $build is unchanged" >&2
            exit 1
            ;;
    esac
    find "$build" -mindepth 1 -maxdepth 1 ! -name juliac-env -exec rm -rf {} +
fi

mkdir -p "$build"
julia --project="$juliac_env" -e 'using Pkg; Pkg.add("JuliaC"); Pkg.update()'

julia --project="$juliac_env" -e 'using JuliaC; JuliaC.main(ARGS)' -- \
    --output-exe ensemble --bundle "$build" "$project"

ln -s bin/ensemble "$build/ensemble"

mkdir "$build/share/MPIEnsemble"
cp -R "$project/src/qml" "$project/src/wrapper" "$build/share/MPIEnsemble/"

echo "built $build/ensemble"
