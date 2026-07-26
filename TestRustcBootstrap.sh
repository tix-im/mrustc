#!/bin/bash
# Builds rustc with the mrustc stage0 and downloaded stage0
#
# Env overrides (all optional; defaults preserve the historical behaviour):
#   RUSTC_VERSION_NEXT  next-version source to build (skips the table below)
#   PREFIX              existing stage0 toolchain prefix (bin/rustc, bin/cargo);
#                       skips the `make -C run_rustc` stage0 build entirely
#   RUSTC_SRC_TARBALL   pre-fetched rustc-<next>-src.tar.gz (skips wget)
#   BOOTSTRAP_STAGE     x.py build stage to run/collect (default 3)
#   SKIP_OFFICIAL=1     skip the official-stage0 comparison build + diff
set -e  # Quit script on error
set -u  # Error on unset variables

WORKDIR=${WORKDIR:-rustc_bootstrap}/

RUSTC_TARGET=${RUSTC_TARGET:-x86_64-unknown-linux-gnu}
RUSTC_VERSION=${*:-$(tr -d '[:space:]' < rust-version)}
BOOTSTRAP_STAGE=${BOOTSTRAP_STAGE:-3}
SKIP_OFFICIAL=${SKIP_OFFICIAL:-0}
if [[ -z "${RUSTC_VERSION_NEXT:-}" ]]; then
    if [[ "$RUSTC_VERSION" == "1.29.0" ]]; then
        RUSTC_VERSION_NEXT=1.30.0
    elif [[ "$RUSTC_VERSION" == "1.19.0" ]]; then
        RUSTC_VERSION_NEXT=1.20.0
    elif [[ "$RUSTC_VERSION" == "1.39.0" ]]; then
        RUSTC_VERSION_NEXT=1.40.0
    elif [[ "$RUSTC_VERSION" == "1.54.0" ]]; then
        RUSTC_VERSION_NEXT=1.55.0
    elif [[ "$RUSTC_VERSION" == "1.74.0" ]]; then
        RUSTC_VERSION_NEXT=1.75.0
    elif [[ "$RUSTC_VERSION" == "1.90.0" ]]; then
        # 1.91 had a patch release
        RUSTC_VERSION_NEXT=1.91.1
    elif [[ "$RUSTC_VERSION" == "1.97.1" ]]; then
        echo "Rust 1.97.1 is the latest stable release; no next stable source exists for self-bootstrap validation"
        echo "(set RUSTC_VERSION_NEXT explicitly to override once a newer stable exists)"
        exit 1
    else
        echo "Unknown rustc version (set RUSTC_VERSION_NEXT to override the table)"
        exit 1
    fi
fi
# run_rustc/Makefile uses OUTDIR_SUF="" when the version equals rust-version,
# else -<version>; mirror that instead of the old per-entry table (which had
# gone stale as rust-version moved).
if [[ "$RUSTC_VERSION" == "$(tr -d '[:space:]' < rust-version)" ]]; then
    RUN_RUSTC_SUF=""
else
    RUN_RUSTC_SUF=-${RUSTC_VERSION}
fi

MAKEFLAGS=-j${PARLEVEL:-8}
export MAKEFLAGS

if [[ -z "${PREFIX:-}" ]]; then
    echo "=== Building stage0 rustc (with libstd)"
    make -C run_rustc RUSTC_VERSION=${RUSTC_VERSION}
    PREFIX=${PWD}/run_rustc/output${RUN_RUSTC_SUF}/prefix/
else
    PREFIX=${PREFIX%/}/
    echo "=== Using external stage0 toolchain at ${PREFIX}"
    test -x "${PREFIX}bin/rustc"
    test -x "${PREFIX}bin/cargo"
fi

SRC_TARBALL=${RUSTC_SRC_TARBALL:-rustc-${RUSTC_VERSION_NEXT}-src.tar.gz}
if [ ! -e "${SRC_TARBALL}" ]; then
    wget -O "${SRC_TARBALL}" https://static.rust-lang.org/dist/rustc-${RUSTC_VERSION_NEXT}-src.tar.gz
fi

echo "--- Working in directory ${WORKDIR}"
echo "=== Cleaning up"
rm -rf ${WORKDIR}build
#
# Build rustc using entirely mrustc-built tools
#
echo "=== Building rustc bootstrap mrustc stage0"
mkdir -p ${WORKDIR}mrustc/
tar -xzf "${SRC_TARBALL}" -C ${WORKDIR}mrustc/
cat - > ${WORKDIR}mrustc/rustc-${RUSTC_VERSION_NEXT}-src/config.toml <<EOF
[build]
cargo = "${PREFIX}bin/cargo"
rustc = "${PREFIX}bin/rustc"
full-bootstrap = true
vendor = true
extended = true
[llvm]
ninja = false
download-ci-llvm = false
EOF
echo "--- Running x.py, see ${WORKDIR}mrustc.log for progress"
(cd ${WORKDIR} && mv mrustc build)
cleanup_mrustc() {
    (cd ${WORKDIR} && mv build mrustc)
}
trap cleanup_mrustc EXIT
rm -rf ${WORKDIR}build/rustc-${RUSTC_VERSION_NEXT}-src/build
(cd ${WORKDIR}build/rustc-${RUSTC_VERSION_NEXT}-src/ && LD_LIBRARY_PATH=${PREFIX}lib/rustlib/${RUSTC_TARGET}/lib ./x.py build --stage ${BOOTSTRAP_STAGE}) > ${WORKDIR}mrustc.log 2>&1
cleanup_mrustc
trap - EXIT
rm -rf ${WORKDIR}mrustc-output
rm -rf ${WORKDIR}output
cp -r ${WORKDIR}mrustc/rustc-${RUSTC_VERSION_NEXT}-src/build/${RUSTC_TARGET}/stage${BOOTSTRAP_STAGE} ${WORKDIR}output
cp ${WORKDIR}mrustc/rustc-${RUSTC_VERSION_NEXT}-src/build/${RUSTC_TARGET}/stage${BOOTSTRAP_STAGE}-tools-bin/* ${WORKDIR}output/bin/
rm -rf ${WORKDIR}output/lib/rustlib/src ${WORKDIR}output/lib/rustlib/rustc-src
tar --mtime="@0" --sort=name -czf ${WORKDIR}mrustc.tar.gz -C ${WORKDIR} output
mv ${WORKDIR}output ${WORKDIR}mrustc-output

if [[ "${SKIP_OFFICIAL}" == "1" ]]; then
    echo "=== SKIP_OFFICIAL=1: skipping official-stage0 comparison build"
    echo "--- mrustc-built toolchain: ${WORKDIR}mrustc-output (tar: ${WORKDIR}mrustc.tar.gz)"
    exit 0
fi

#
# Build rustc by downloading the previous version of rustc (and its matching cargo)
#
echo "=== Building rustc bootstrap downloaded stage0"
mkdir -p ${WORKDIR}official/
tar -xzf "${SRC_TARBALL}" -C ${WORKDIR}official/
cat - > ${WORKDIR}official/rustc-${RUSTC_VERSION_NEXT}-src/config.toml <<EOF
[build]
full-bootstrap = true
vendor = true
extended = true
[llvm]
ninja = false
download-ci-llvm = false
EOF
echo "--- Running x.py, see ${WORKDIR}official.log for progress"
(cd ${WORKDIR} && mv official build)
(cd ${WORKDIR}build/rustc-${RUSTC_VERSION_NEXT}-src/ && ./x.py build --stage ${BOOTSTRAP_STAGE}) > ${WORKDIR}official.log 2>&1
(cd ${WORKDIR} && mv build official)
rm -rf ${WORKDIR}official-output
rm -rf ${WORKDIR}output
cp -r ${WORKDIR}official/rustc-${RUSTC_VERSION_NEXT}-src/build/${RUSTC_TARGET}/stage${BOOTSTRAP_STAGE} ${WORKDIR}output
cp ${WORKDIR}official/rustc-${RUSTC_VERSION_NEXT}-src/build/${RUSTC_TARGET}/stage${BOOTSTRAP_STAGE}-tools-bin/* ${WORKDIR}output/bin/
rm -rf ${WORKDIR}output/lib/rustlib/src ${WORKDIR}output/lib/rustlib/rustc-src
tar --mtime="@0" --sort=name -czf ${WORKDIR}official.tar.gz -C ${WORKDIR} output
mv ${WORKDIR}output ${WORKDIR}official-output

#
# Compare mrustc-built and official build artifacts
#
diff -qs ${WORKDIR}mrustc.tar.gz ${WORKDIR}official.tar.gz
