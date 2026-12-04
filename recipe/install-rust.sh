#!/bin/bash

set -ex

# windows shell doesn't start here
cd $SRC_DIR

DESTDIR=$PWD/destdir/

# Copy everything that has been prepared by build.sh from DESTDIR to PREFIX.
cp -aR "${DESTDIR}${PREFIX}"/* "${PREFIX}/"

# Remove documentation - it is provided by the rust-docs package
rm -rf "${PREFIX}"/share/doc/rust/html
rm -rf "${PREFIX}"/share/doc/rust/json
rm -f "${PREFIX}"/lib/rustlib/manifest-rust-docs
rm -f "${PREFIX}"/lib/rustlib/manifest-rust-docs-json-preview

# Remove rust-analyzer - it is not needed for standard Rust compilation
rm -f "${PREFIX}"/bin/rust-analyzer
rm -f "${PREFIX}"/bin/rust-analyzer.pdb
rm -f "${PREFIX}"/lib/rustlib/manifest-rust-analyzer

if [[ "$target_platform" == osx-* ]]; then
    # Remove the top-level libLLVM.dylib; the copy in lib/rustlib/<target>/lib
    # is used instead via the rpaths set below.
    if [[ ! -e "${PREFIX}/lib/rustlib/${rust_arch}/lib/libLLVM.dylib" ]]; then
        echo "lib/rustlib/${rust_arch}/lib/libLLVM.dylib is missing" >&2
        exit 1
    fi
    rm -f "${PREFIX}"/lib/libLLVM.dylib

    # Make Mach-O files in bin/ and lib/ (rustc, cargo, librustc_driver, ...)
    # search lib/rustlib/<target>/lib before lib/. install_name_tool can only
    # append rpaths, so remove the existing ones, add the new one, and then
    # add the old ones back in their original order.
    # Both come from the cctools activation; fail loudly if missing.
    : "${OTOOL:?OTOOL is not set}" "${INSTALL_NAME_TOOL:?INSTALL_NAME_TOOL is not set}"
    for f in "${PREFIX}"/bin/* "${PREFIX}"/lib/*; do
        [[ -f "$f" && ! -L "$f" ]] || continue
        ${OTOOL} -h "$f" >/dev/null 2>&1 || continue
        case "$(dirname "$f")" in
            "${PREFIX}/bin") new_rpath="@loader_path/../lib/rustlib/${rust_arch}/lib" ;;
            *)               new_rpath="@loader_path/rustlib/${rust_arch}/lib" ;;
        esac
        rpaths=()
        while IFS= read -r r; do
            rpaths+=("$r")
        done < <(${OTOOL} -l "$f" | awk '$1 == "cmd" && $2 == "LC_RPATH" {getline; getline; print $2}')
        # Only touch files that already use rpaths, and only once.
        (( ${#rpaths[@]} > 0 )) || continue
        [[ "${rpaths[0]}" == "$new_rpath" ]] && continue
        for r in "${rpaths[@]}"; do
            ${INSTALL_NAME_TOOL} -delete_rpath "$r" "$f"
        done
        ${INSTALL_NAME_TOOL} -add_rpath "$new_rpath" "$f"
        for r in "${rpaths[@]}"; do
            [[ "$r" == "$new_rpath" ]] || ${INSTALL_NAME_TOOL} -add_rpath "$r" "$f"
        done
        # Editing load commands invalidates the code signature; re-sign ad hoc with sigtool.
        sigtool --file "$f" inject
        echo "rpaths of $f:"
        ${OTOOL} -l "$f" | awk '$1 == "cmd" && $2 == "LC_RPATH" {getline; getline; print "  " $2}'
    done
fi

# Fun times -- by default, Rust/Cargo tries to link executables on Linux by
# invoking `cc`. An executable of this name is not necessarily available. By
# setting a magic environment variable, we can override this default.

case "$target_platform" in
    linux-64) rust_env_arch=X86_64_UNKNOWN_LINUX_GNU ;;
    linux-aarch64) rust_env_arch=AARCH64_UNKNOWN_LINUX_GNU ;;
    linux-riscv64) rust_env_arch=RISCV64GC_UNKNOWN_LINUX_GNU ;;
    linux-ppc64le) rust_env_arch=POWERPC64LE_UNKNOWN_LINUX_GNU ;;
    win-64) rust_env_arch=X86_64_PC_WINDOWS_MSVC ;;
    win-arm64) rust_env_arch=AARCH64_PC_WINDOWS_MSVC ;;
    osx-64) rust_env_arch=X86_64_APPLE_DARWIN ;;
    osx-arm64) rust_env_arch=AARCH64_APPLE_DARWIN ;;
    *) echo "unknown target_platform $target_platform" ; exit 1 ;;
esac

if [[ "$target_platform" == linux* ]]; then

    mkdir -p $PREFIX/etc/conda/activate.d $PREFIX/etc/conda/deactivate.d

    cat <<EOF >$PREFIX/etc/conda/activate.d/rust.sh
export CARGO_TARGET_${rust_env_arch}_LINKER="$CC"
EOF

    cat <<EOF >$PREFIX/etc/conda/deactivate.d/rust.sh
unset CARGO_TARGET_${rust_env_arch}_LINKER
EOF

fi
