#!/bin/sh

# Usage: ./build.sh [MODEL]   e.g. ./build.sh EG915UEU_AB (default EG912UGL_AA)
# MODEL is a folder in patch/cores/ holding the model's vSIM core image from Quectel
MODEL=${1:-EG912UGL_AA}
ROOT_DIR=$PWD
SDK_ROOT=$ROOT_DIR/LTE01R03A07_C_SDK_U
CORE_PAC=$(ls "$ROOT_DIR/patch/cores/$MODEL/"*_core.pac 2>/dev/null | head -n 1)
if [ -z "$CORE_PAC" ]; then
    echo "No vSIM core image for model: $MODEL. Supported models:" >&2
    for d in "$ROOT_DIR"/patch/cores/*/; do basename "$d"; done >&2
    exit 1
fi
SOFTSIM_ROOT=$ROOT_DIR/onomondo-uicc
# onomondo-uicc logging (y/n), for the library and the port's CMakeLists.txt
export SS_USE_LOGS=y

################################
# BUILD SOFTSIM (Onomondo UICC)
################################
chmod --recursive 755 $SDK_ROOT/prebuilts/linux

PATH=$SDK_ROOT/prebuilts/linux/cmake/bin:$PATH
PATH=$SDK_ROOT/prebuilts/linux/gcc-arm-none-eabi/bin:$PATH

echo "------------------------------------------------------------"
echo "Configuring Onomondo SoftSIM library"
echo "------------------------------------------------------------"
CMAKEFLAGS="-DCMAKE_C_COMPILER=$SDK_ROOT/prebuilts/linux/gcc-arm-none-eabi/bin/arm-none-eabi-gcc"
CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_AR=$SDK_ROOT/prebuilts/linux/gcc-arm-none-eabi/bin/arm-none-eabi-ar"
CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY"
CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_BUILD_TYPE=Release"
CMAKEFLAGS="$CMAKEFLAGS -DCONFIG_USE_EXPERIMENTAL_SUSPEND_COMMAND=y"
CMAKEFLAGS="$CMAKEFLAGS -DCONFIG_USE_SYSTEM_HEAP=n"
CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_TOOLCHAIN_FILE=$ROOT_DIR/arm-none-eabi.cmake"
CMAKEFLAGS="$CMAKEFLAGS -DCONFIG_BUILD_LIB_ONLY=y"
CMAKEFLAGS="$CMAKEFLAGS -DCONFIG_NO_DEFAULT_IMPL=y"
CMAKEFLAGS="$CMAKEFLAGS -DCONFIG_USE_UTILS=y"
CMAKEFLAGS="$CMAKEFLAGS -DCONFIG_USE_LOGS=$SS_USE_LOGS"
CMAKEFLAGS="$CMAKEFLAGS -DCONFIG_SS_STORAGE_PATH_DEFAULT=UFS:/softsim"
CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_C_FLAGS=-mfloat-abi=hard"
CMAKEFLAGS="$CMAKEFLAGS -DCMAKE_ASM_FLAGS=-mfloat-abi=hard"

echo "Build Configuration Options:"
echo $CMAKEFLAGS

echo "------------------------------------------------------------"
echo "Building Onomondo SoftSIM for Quectel EG91x Series Devices"
echo "------------------------------------------------------------"
echo Patching the SoftSIM submodule for Quectel modem compatibility
cp -v $ROOT_DIR/patch/onomondo-uicc/quectel-compat.patch $SOFTSIM_ROOT/
cd $SOFTSIM_ROOT
git apply quectel-compat.patch
set -e
echo SoftSIM Static Library Build
cd $SOFTSIM_ROOT
mkdir -p build
cd build
cmake .. ${CMAKEFLAGS}
make install
set +e

################################
# COPY SOFTSIM LIB and INTEGRATION
################################
echo "------------------------------------------------------------"
cp -R -p $ROOT_DIR/onomondo/ $SDK_ROOT/components/
cp -p -f $ROOT_DIR/onomondo/src/softsim_vsim_img_demo.c $SDK_ROOT/components/ql-application/vsim_img/vsim_img_init.c
cp -a -p -v	$SOFTSIM_ROOT/lib_/Release/. $SDK_ROOT/components/onomondo
cp -R -p -v $SOFTSIM_ROOT/include $SDK_ROOT/components/onomondo/
# Copy the SoftSIM static files and headers (if the default is to be overwritten)
# cp -R -p -v $SOFTSIM_ROOT/utils/files-c-array/*_hex.c $SDK_ROOT/components/onomondo/
# cp -R -p -v $SOFTSIM_ROOT/utils/files-c-array/*_hex.h $SDK_ROOT/components/onomondo/

################################
# APPLY QUECOPEN SDK PATCHES
################################
echo "------------------------------------------------------------"
echo "Applying patches to QuecOpen SDK for Onomondo SoftSIM"
echo "------------------------------------------------------------"
cd $ROOT_DIR
apply_patch() {
    local patch_file="$1"
    if git apply --check --ignore-space-change --ignore-whitespace "$patch_file" 2>/dev/null; then
        git apply --ignore-space-change --ignore-whitespace "$patch_file"
    else
        echo "Patch already applied, skipping: $(basename $patch_file)"
    fi
}
apply_patch $ROOT_DIR/patch/quecopen/reformat_filesystem_during_download.patch
apply_patch $ROOT_DIR/patch/quecopen/ql-config.patch
apply_patch $ROOT_DIR/patch/quecopen/vsim-cmake.patch
apply_patch $ROOT_DIR/patch/quecopen/build_all.patch

################################
# UTILIZE QUECOPEN vSIM CORE IMAGES
################################
cp --force "$CORE_PAC" $SDK_ROOT/components/ql-config/download/pack/$MODEL/8915DM_cat1_open_core.pac

################################
# BUILD QUECOPEN SDK w. SOFTSIM
################################
echo "------------------------------------------------------------"
echo "Building Firmware for $MODEL featuring SoftSIM"
echo "------------------------------------------------------------"
cd $SDK_ROOT
chmod 755 ./build_all.sh
./build_all.sh new $MODEL softsim_debug_v1.0.0 VOLTE
