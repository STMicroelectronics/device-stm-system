#!/bin/bash
#
# Build primary and secondary bootloader

# Copyright (C)  2019. STMicroelectronics
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

#######################################
# Constants
#######################################
SCRIPT_VERSION="1.5"

SOC_FAMILY="stm32mp2"
SOC_NAME="stm32mp25"
SOC_VERSIONS=( "stm32mp257f" )

# set to 1 to trace actions
M33FW_DEFAULT_DEBUG=0

M33FW_ARCH=aarch32

M33FW_TOOLCHAIN=arm-gnu-toolchain-15.2.rel1-x86_64-arm-none-eabi

M33FW_EXT="stm32"
DTB_EXT="dtb"
M33FW_ELF_EXT="elf"

if [ -n "${ANDROID_BUILD_TOP+1}" ]; then
  TOP_PATH=${ANDROID_BUILD_TOP}
elif [ -d "device/stm/${SOC_FAMILY}-system" ]; then
  TOP_PATH=$PWD
else
  echo "ERROR: ANDROID_BUILD_TOP env variable not defined, this script shall be executed on TOP directory"
  exit 1
fi

\pushd ${TOP_PATH} >/dev/null 2>&1

M33FW_BUILDCONFIG=android-m33fw-build.config

M33FW_SOURCE_PATH=${TOP_PATH}/device/stm/${SOC_FAMILY}-system/source
M33FW_PREBUILT_PATH=${TOP_PATH}/device/stm/${SOC_FAMILY}-system/prebuilt
M33FW_TOOLS_INSTALL_PATH=${M33FW_PREBUILT_PATH}/tools

M33FW_CROSS_COMPILE_PATH=${TOP_PATH}/prebuilts/arm-gnu-toolchain/${M33FW_TOOLCHAIN}/bin

M33FW_OUT=${TOP_PATH}/out-bsp/${SOC_FAMILY}/M33FW_OBJ

# Board name and flavour shall be listed in associated order
DEFAULT_BOARD_NAME_LIST=( "eval" "dk" )
DEFAULT_BOARD_FLAVOUR_LIST=( "ev1" "dk" )

DEFAULT_M33_TOOL_LIST=( "imgtool" "wrapper" )

# options (emmc/sdmmc2 or snor/ospi)
DEFAULT_MEMORY_DEVICE="emmc"
DEFAULT_BOOT_DEVICE="sdmmc2"

M33TD_PROJECT_NAME="StarterApp_M33TD"

#######################################
# Variables
#######################################

tfm_src=
tfm_ext_dt=
stm32cubemp2_src=

mbedtls_sub_src=
mcuboot_sub_src=
qcbor_sub_src=
scpfw_sub_src=
ddrphybin_sub_src=
cmsis_sub_src=
psa_adac_sub_src=
stm32mp2_lp_sub_src=
stm32mp2xx_hal_driver_sub_src=
cmcis_core_sub_src=
cmcis_device_mp2_sub_src=

tfm_cmake=

nb_states=0
do_install=0
do_install_tool=0
do_secure=0

do_debug=${M33FW_DEFAULT_DEBUG}

memory_device=${DEFAULT_MEMORY_DEVICE}
boot_device=${DEFAULT_BOOT_DEVICE}

verbose="--silent"
do_verbose=0

# By default redirect stdout and stderr to /dev/null
redirect_out="/dev/null"

board_name_list=("${DEFAULT_BOARD_NAME_LIST[@]}")

#######################################
# Functions
#######################################

#######################################
# Add empty line in stdout
# Globals:
#   None
# Arguments:
#   None
# Returns:
#   None
#######################################
empty_line()
{
  echo
}

#######################################
# Print script usage on stdout
# Globals:
#   None
# Arguments:
#   None
# Returns:
#   None
#######################################
usage()
{
  echo "Usage: `basename $0` [Options] [Board Options]"
  empty_line
  echo "  This script allows building the M33 firmware sources (TF-M and MCUBoot)"
  echo "  and the STM32CubeMP2 non-secure M33TD application (StarterApp_M33TD)."
  empty_line
  echo "Options:"
  echo "  -h / --help: print this message"
  echo "  -v / --version: get script version"
  echo "  -i / --install: update prebuilt images"
  echo "  -t / --tool: update tools"
  echo "  -s / --secure: enable secure boot provisioning"
  echo "  -d/--debug: enable script debug traces"
  echo "  --verbose: enable verbosity"
  empty_line
  echo "Board options: (default = all possibilities)"
  echo "  -b <name> / --board=<name>: set board name from following list = ${DEFAULT_BOARD_NAME_LIST[*]} (default: all)"
  empty_line
}

#######################################
# Print error message in red on stderr
# Globals:
#   None
# Arguments:
#   None
# Returns:
#   None
#######################################
error()
{
  echo "$(tput setaf 1)ERROR: $1$(tput sgr0)" >&2
}

#######################################
# Print warning message in orange on stdout
# Globals:
#   None
# Arguments:
#   None
# Returns:
#   None
#######################################
warning()
{
  echo "$(tput setaf 3)WARNING: $1$(tput sgr0)"
}

#######################################
# Print message in blue on stdout
# Globals:
#   None
# Arguments:
#   None
# Returns:
#   None
#######################################
blue()
{
  echo "$(tput setaf 6)$1$(tput sgr0)"
}

#######################################
# Print message in green on stdout
# Globals:
#   None
# Arguments:
#   None
# Returns:
#   None
#######################################
green()
{
  echo "$(tput setaf 2)$1$(tput sgr0)"
}

#######################################
# Clear current line in stdout
# Globals:
#   None
# Arguments:
#   None
# Returns:
#   None
#######################################
clear_line()
{
  echo -ne "\033[2K"
}

#######################################
# Print debug message in green
# Globals:
#   None
# Arguments:
#   None
# Returns:
#   None
#######################################
debug()
{
  if [[ ${do_debug} == 1 ]]; then
    echo "$(tput setaf 2)DEBUG: $1$(tput sgr0)"
  fi
}

#######################################
# Print state message on stdout
# Globals:
#   I nb_states
#   I/O action_state
# Arguments:
#   None
# Returns:
#   None
#######################################
action_state=1
state()
{
  echo "$(tput setaf 6)  [${action_state}/${nb_states}]: $1 $(tput sgr0)"
  action_state=$((action_state+1))
}

#######################################
# Check if item is available in list
# Globals:
#   None
# Arguments:
#   $1 = list of possible items
#   $2 = item which shall be tested
# Returns:
#   0 if item found in list
#   1 if item not found in list
#######################################
in_list()
{
  local list="$1"
  local checked_item="$2"

  for item in ${list}
  do
    if [[ "$item" == "$checked_item" ]]; then
      return 0
    fi
  done

  return 1
}

#######################################
# Initialize number of states
# Globals:
#   I BOOTLOADER_SOURCE_PATH
#   I BOOTLOADER_BUILDCONFIG
#   O nb_states
# Arguments:
#   None
# Returns:
#   None
#######################################
init_nb_states()
{
  # one state for TF-M/MCUBoot and one state for non-secure M33TD app
  nb_states=$((nb_states+2))
  if [[ ${do_install} == 1 ]]; then
    nb_states=$((nb_states+1))
  fi

  board_nb=${#board_name_list[@]}
  nb_states=$((nb_states*${board_nb}))

  soc_nb=${#SOC_VERSIONS[@]}
  nb_states=$((nb_states*${soc_nb}))
}

#######################################
# Update board flavour based on board name
# Globals:
#   I DEFAULT_BOARD_NAME_LIST
#   I DEFAULT_BOARD_FLAVOUR_LIST
#   O board_flavour
# Arguments:
#   $1 = Board name
# Returns:
#   None
#######################################
update_board_flavour()
{
  if [[ $1 == ${DEFAULT_BOARD_NAME_LIST[0]} ]]; then
    board_flavour=${DEFAULT_BOARD_FLAVOUR_LIST[0]}
  else
    board_flavour=${DEFAULT_BOARD_FLAVOUR_LIST[1]}
  fi
}

#######################################
# Extract Bootloader build config
# Globals:
#   I BOOTLOADER_SOURCE_PATH
#   I BOOTLOADER_BUILDCONFIG
#   O pbl_src
#   O sbl_src
# Arguments:
#   None
# Returns:
#   None
#######################################
extract_buildconfig()
{
  local l_bootloader_value
  local l_line
  local l_src

  while IFS='' read -r l_line || [[ -n $l_line ]]; do
    echo $l_line | grep '^M33FW_'  >/dev/null 2>&1

    if [ $? -eq 0 ]; then
      l_line=$(echo "${l_line: 6}")
      l_bootloader_value=($(echo $l_line | awk '{ print $1 }'))

      case ${l_bootloader_value} in
      "TFM_SRC" )
        l_src=($(echo $l_line | awk '{ print $2 }'))
        tfm_src=($(realpath ${l_src}))
        ;;
      "TFM_EXT_DT" )
        l_src=($(echo $l_line | awk '{ print $2 }'))
        tfm_ext_dt=($(realpath ${l_src}))
        ;;
      "STM32CUBEMP2_SRC" )
        l_src=($(echo $l_line | awk '{ print $2 }'))
        stm32cubemp2_src=($(realpath ${l_src}))
        ;;
      "MCUBOOT_SUB_SRC" )
        mcuboot_sub_src=($(echo $l_line | awk '{ print $2 }'))
        ;;
      "SCPFW_SUB_SRC" )
        scpfw_sub_src=($(echo $l_line | awk '{ print $2 }'))
        ;;
      "MBEDTLS_SUB_SRC" )
        mbedtls_sub_src=($(echo $l_line | awk '{ print $2 }'))
        ;;
      "DDRPHYBIN_SUB_SRC" )
        ddrphybin_sub_src=($(echo $l_line | awk '{ print $2 }'))
        ;;
      "QCBOR_SUB_SRC" )
        qcbor_sub_src=($(echo $l_line | awk '{ print $2 }'))
        ;;
      "CMSIS_SUB_SRC" )
        cmsis_sub_src=($(echo $l_line | awk '{ print $2 }'))
        ;;
      "PSA_ADAC_SUB_SRC" )
        psa_adac_sub_src=($(echo $l_line | awk '{ print $2 }'))
        ;;
      "STM32MP2_LP_SUB_SRC" )
        stm32mp2_lp_sub_src=($(echo $l_line | awk '{ print $2 }'))
        ;;
       "STM32MP2XX_HAL_DRIVER_SUB_SRC" )
        stm32mp2xx_hal_driver_sub_src=($(echo $l_line | awk '{ print $2 }'))
        ;;
      "CMSIS_CORE_SUB_SRC" )
        cmcis_core_sub_src=($(echo $l_line | awk '{ print $2 }'))
        ;;
      "CMSIS_DEVICE_MP2_SUB_SRC" )
        cmcis_device_mp2_sub_src=($(echo $l_line | awk '{ print $2 }'))
        ;;
      esac
    fi
  done < ${M33FW_SOURCE_PATH}/${M33FW_BUILDCONFIG}

  # source configuration
  tfm_cmake+="-DCONFIG_TFM_SOURCE_PATH=${tfm_src} "
  tfm_cmake+="-DQCBOR_PATH=${tfm_src}/${qcbor_sub_src} "
  tfm_cmake+="-DMCUBOOT_PATH=${tfm_src}/${mcuboot_sub_src} "
  tfm_cmake+="-DCMSIS_PATH=${tfm_src}/${cmsis_sub_src} "
  tfm_cmake+="-DCMSIS_CORE_PATH=${tfm_src}/${cmcis_core_sub_src} "
  tfm_cmake+="-DMBEDCRYPTO_PATH=${tfm_src}/${mbedtls_sub_src} "
  tfm_cmake+="-DDDR_PHY_BIN_SRC_PATH=${tfm_src}/${ddrphybin_sub_src} "
  tfm_cmake+="-DPLATFORM_PSA_ADAC_SOURCE_PATH=${tfm_src}/${psa_adac_sub_src} "
  tfm_cmake+="-DSCP_FW_PATH=${tfm_src}/${scpfw_sub_src} "
  tfm_cmake+="-DSTM32MP2XX_HAL_DRIVER_PATH=${tfm_src}/${stm32mp2xx_hal_driver_sub_src} "
  tfm_cmake+="-DCMSIS_DEVICE_MP2_PATH=${tfm_src}/${cmcis_device_mp2_sub_src} "
  tfm_cmake+="-DSTM32MP2_LP_PATH=${tfm_src}/${stm32mp2_lp_sub_src} "

  # build option (debug or release)
  # tfm_cmake+="-DCMAKE_BUILD_TYPE=Debug "
  tfm_cmake+="-DCMAKE_BUILD_TYPE=Relwithdebinfo "
  tfm_cmake+="-DTFM_PROFILE=profile_medium "

  # enable build verbosity
  tfm_cmake+="-DCMAKE_VERBOSE_MAKEFILE:BOOL=ON "

  # do not fetch remote, use preloaded source (see source configuration)
  tfm_cmake+="-DFETCHCONTENT_FULLY_DISCONNECTED=ON "

  # CM33TDCID build configuration
  tfm_cmake+="-DSTM32_M33TDCID=ON "

  # Secure boot disables dummy provisioning and OTP override.
  if [[ ${do_secure} == 1 ]]; then
    tfm_cmake+="-DTFM_DUMMY_PROVISIONING=OFF "
    tfm_cmake+="-DSTM32_OVERRIDE_OTP=OFF "
  else
    # by default TFM_DUMMY_PROVISIONING=ON means use DUMMY value when OTP is not fused.
    # when STM32_OVERRIDE_OTP=ON override the read OTP by DUMMY value
    tfm_cmake+="-DSTM32_OVERRIDE_OTP=ON "
  fi
  tfm_cmake+="-DNS=ON "

  # disable use of protected storage
  tfm_cmake+="-DTFM_PARTITION_PROTECTED_STORAGE=OFF "

  # configuration single-device eMMC
  tfm_cmake+="-DSTM32_BOOT_DEV=${boot_device} "

  # external device tree root
  tfm_cmake+="-DDTS_EXT_DIR=${tfm_ext_dt} "

  # disable tests
  tfm_cmake_test="-DTEST_NS=OFF -DTEST_NS_PS=OFF -DTEST_PSA_API=OFF -DTEST_S=OFF"

}

#######################################
# set_platform_buildconfig
# Globals:
#   I board_flavour
# Returns:
#   None
#######################################
set_platform_buildconfig()
{
  tfm_cmake_platform="-DTFM_PLATFORM=stm/${soc_version}_${board_flavour}"

  tfm_cmake_bl2="-DDTS_BOARD_BL2=mcuboot/${soc_version}-${board_flavour}-cm33tdcid-ostl-${memory_device}-bl2.dts"
  tfm_cmake_board_s="-DDTS_BOARD_S=tfm/${soc_version}-${board_flavour}-cm33tdcid-ostl-${memory_device}-s.dts"
  tfm_cmake_board_ns="-DDTS_BOARD_NS=tfm/${soc_version}-${board_flavour}-cm33tdcid-ostl-${memory_device}-ns.dts"
}

#######################################
# Generate non-secure M33TD application
# Globals:
#   I stm32cubemp2_src
#   I m33fw_build_out
#   I soc_version
#   I board_flavour
# Returns:
#   None
#######################################
generate_m33td_app()
{
  local board_folder
  local m33td_project_src
  local m33td_toolchain
  local m33td_build_out

  board_folder=$(echo "${soc_version}-${board_flavour}" | tr '[:lower:]' '[:upper:]')
  m33td_project_src="${stm32cubemp2_src}/${board_folder}/Demonstrations/${M33TD_PROJECT_NAME}"
  m33td_toolchain="${m33td_project_src}/util/arm-gcc-toolchain.cmake"
  m33td_build_out="${m33fw_build_out}/m33td"

  if [[ ! -f ${m33td_project_src}/CMakeLists.txt ]]; then
    error "M33TD project source not found: ${m33td_project_src}"
    popd >/dev/null 2>&1
    exit 1
  fi

  if [[ ! -f ${m33td_toolchain} ]]; then
    error "M33TD toolchain file not found: ${m33td_toolchain}"
    popd >/dev/null 2>&1
    exit 1
  fi

  if [[ ! -d ${m33fw_build_out}/spe ]]; then
    error "TF-M build output not found: ${m33fw_build_out}/spe"
    popd >/dev/null 2>&1
    exit 1
  fi

  \rm -rf ${m33td_build_out}

  # Force absolute compiler paths to avoid toolchain file ambiguity when
  # `which arm-none-eabi-gcc` returns multiple entries in Android env.
  local m33td_gcc="${M33FW_CROSS_COMPILE_PATH}/arm-none-eabi-gcc"
  local m33td_gxx="${M33FW_CROSS_COMPILE_PATH}/arm-none-eabi-g++"

  debug "cmake -S ${m33td_project_src} -B ${m33td_build_out} -G Unix Makefiles -DCMAKE_TOOLCHAIN_FILE=${m33td_toolchain} -DCMAKE_C_COMPILER=${m33td_gcc} -DCMAKE_CXX_COMPILER=${m33td_gxx} -DCMAKE_ASM_COMPILER=${m33td_gcc} -DTFM_BUILD_DIR=${m33fw_build_out}/spe -DBUILD_CONFIG=FULL -DBOOT_SPLASHSCREEN=DYNAMIC -DREMOTE_PROC_AUTO_START=ON -DLOW_POWER_DEFAULT_POLICY_ENABLE=1 -DFAULT_EXCEPTION_ENABLE=ON"
  \cmake -S ${m33td_project_src} -B ${m33td_build_out} -G "Unix Makefiles" \
    -DCMAKE_TOOLCHAIN_FILE=${m33td_toolchain} \
    -DCMAKE_C_COMPILER=${m33td_gcc} \
    -DCMAKE_CXX_COMPILER=${m33td_gxx} \
    -DCMAKE_ASM_COMPILER=${m33td_gcc} \
    -DTFM_BUILD_DIR=${m33fw_build_out}/spe \
    -DBUILD_CONFIG=FULL \
    -DBOOT_SPLASHSCREEN=DYNAMIC \
    -DREMOTE_PROC_AUTO_START=ON \
    -DLOW_POWER_DEFAULT_POLICY_ENABLE=1 \
    -DFAULT_EXCEPTION_ENABLE=ON &>${redirect_out}
  \cmake --build ${m33td_build_out} &>${redirect_out}
  if [ $? -ne 0 ]; then
    error "Not possible to generate the M33TD non-secure firmware image"
    if [ ${do_verbose} == 0 ];then
      error "Add --verbose option to get more information"
    fi
    popd >/dev/null 2>&1
    exit 1
  fi
}

#######################################
# Update M33 tools
# Globals:
#   I tfm_src
#   I M33FW_TOOLS_INSTALL_PATH
# Returns:
#   None
#######################################
update_pblm_tools()
{
  if [ ! -d "${M33FW_TOOLS_INSTALL_PATH}" ]; then
    \mkdir -p ${M33FW_TOOLS_INSTALL_PATH}/scripts/wrapper/imgtool
    \mkdir -p ${M33FW_TOOLS_INSTALL_PATH}/keys
  fi

  debug "cp ${tfm_src}/bl2/ext/mcuboot/scripts/assemble.py ${M33FW_TOOLS_INSTALL_PATH}/scripts/assemble.py"
  cp ${tfm_src}/bl2/ext/mcuboot/scripts/assemble.py ${M33FW_TOOLS_INSTALL_PATH}/scripts/assemble.py

  debug "cp ${tfm_src}/bl2/ext/mcuboot/scripts/macro_parser.py ${M33FW_TOOLS_INSTALL_PATH}/scripts/macro_parser.py"
  cp ${tfm_src}/bl2/ext/mcuboot/scripts/macro_parser.py ${M33FW_TOOLS_INSTALL_PATH}/scripts/macro_parser.py

  debug "cp ${tfm_src}/bl2/ext/mcuboot/scripts/wrapper/wrapper.py ${M33FW_TOOLS_INSTALL_PATH}/scripts/wrapper/wrapper.py"
  cp ${tfm_src}/bl2/ext/mcuboot/scripts/wrapper/wrapper.py ${M33FW_TOOLS_INSTALL_PATH}/scripts/wrapper/wrapper.py
  chmod +x ${M33FW_TOOLS_INSTALL_PATH}/scripts/wrapper/wrapper.py

  debug "cp ${tfm_src}/external/mcuboot/scripts/imgtool.py ${M33FW_TOOLS_INSTALL_PATH}/scripts/wrapper/imgtool.py"
  cp ${tfm_src}/external/mcuboot/scripts/imgtool.py ${M33FW_TOOLS_INSTALL_PATH}/scripts/wrapper/imgtool.py

  debug "cp -r ${tfm_src}/external/mcuboot/scripts/imgtool/* ${M33FW_TOOLS_INSTALL_PATH}/scripts/wrapper/imgtool"
  cp -r ${tfm_src}/external/mcuboot/scripts/imgtool/* ${M33FW_TOOLS_INSTALL_PATH}/scripts/wrapper/imgtool

  debug "cp ${tfm_src}/bl2/ext/mcuboot/root-EC-P256.pem ${M33FW_TOOLS_INSTALL_PATH}/keys/root-ec-p256.pem"
  cp ${tfm_src}/bl2/ext/mcuboot/root-EC-P256.pem ${M33FW_TOOLS_INSTALL_PATH}/keys/root-ec-p256.pem

  debug "cp ${tfm_src}/bl2/ext/mcuboot/root-EC-P256_1.pem ${M33FW_TOOLS_INSTALL_PATH}/keys/root-ec-p256_1.pem"
  cp ${tfm_src}/bl2/ext/mcuboot/root-EC-P256_1.pem ${M33FW_TOOLS_INSTALL_PATH}/keys/root-ec-p256_1.pem

  debug "cp ${tfm_src}/bl2/ext/mcuboot/root-RSA-3072.pem ${M33FW_TOOLS_INSTALL_PATH}/keys/root-rsa-3072.pem"
  cp ${tfm_src}/bl2/ext/mcuboot/root-RSA-3072.pem ${M33FW_TOOLS_INSTALL_PATH}/keys/root-rsa-3072.pem

  debug "cp ${tfm_src}/bl2/ext/mcuboot/root-RSA-3072_1.pem ${M33FW_TOOLS_INSTALL_PATH}/keys/root-rsa-3072_1.pem"
  cp ${tfm_src}/bl2/ext/mcuboot/root-RSA-3072_1.pem ${M33FW_TOOLS_INSTALL_PATH}/keys/root-rsa-3072_1.pem
}

#######################################
# Generate M33 firmware binaries
# Globals:
#   I tfm_src
#   I m33fw_build_out
#   I BOOTLOADER_CROSS_COMPILE_PATH
#   I BOOTLOADER_CROSS_COMPILE
# Returns:
#   None
#######################################
generate_m33fw()
{

  \rm -rf ${m33fw_build_out}/*

  # build mcuboot and tf-m secure part
  debug "cmake -S ${tfm_src} -B ${m33fw_build_out}/spe -DTFM_TOOLCHAIN_FILE=${tfm_src}/toolchain_GNUARM.cmake ${tfm_cmake_platform} ${tfm_cmake} ${tfm_cmake_bl2} ${tfm_cmake_board_s} ${tfm_cmake_board_ns} ${tfm_cmake_test}"
  \cmake -S ${tfm_src} -B ${m33fw_build_out}/spe -DTFM_TOOLCHAIN_FILE=${tfm_src}/toolchain_GNUARM.cmake \
    ${tfm_cmake_platform} \
    ${tfm_cmake} \
    ${tfm_cmake_bl2} \
    ${tfm_cmake_board_s} \
    ${tfm_cmake_board_ns} \
    ${tfm_cmake_test} &>${redirect_out}
  \cmake --build ${m33fw_build_out}/spe &>${redirect_out} -- install
  if [ $? -ne 0 ]; then
    error "Not possible to generate the M33 firmware images"
    if [ ${do_verbose} == 0 ];then
      error "Add --verbose option to get more information"
    fi
    popd >/dev/null 2>&1
    exit 1
  fi

}

#######################################
# Update M33 firmware prebuilts
# Globals:
#   I m33fw_build_out
#   I M33FW_PREBUILT_PATH
#   I soc_version
#   I board_flavour
# Returns:
#   None
#######################################
update_pblm_prebuilt()
{
  if [ ! -d "${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}" ]; then
    \mkdir -p ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}
  fi

  # delete all existing binaries
  \rm -rf ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/*

  # copy mcuboot image
  debug "cp $(find ${m33fw_build_out}/spe/bin -name "bl2.stm32" -print0 | tr '\0' '\n') ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/mcuboot.stm32"
  \find ${m33fw_build_out}/spe/bin -name "bl2.stm32" -print0 | xargs -0 -I {} cp {} ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/mcuboot.stm32

  # copy images for non secure boot (signed with software keys)
  debug "cp $(find ${m33fw_build_out}/m33td -name "StarterApp_M33TD_CM33_NonSecure_tfm_s_ns_signed.bin" -print0 | tr '\0' '\n') ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/tfm-starterapp_s_ns_signed.bin"
  \find ${m33fw_build_out}/m33td -name "StarterApp_M33TD_CM33_NonSecure_tfm_s_ns_signed.bin" -print0 | xargs -0 -I {} cp {} ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/tfm-starterapp_s_ns_signed.bin

  debug "cp $(find ${m33fw_build_out}/spe/bin -name "ddr_phy_signed.bin" -print0 | tr '\0' '\n') ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/ddr_phy_signed.bin"
  \find ${m33fw_build_out}/spe/bin -name "ddr_phy_signed.bin" -print0 | xargs -0 -I {} cp {} ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/ddr_phy_signed.bin

  # copy images for secure boot (signature performed later)
  debug "cp $(find ${m33fw_build_out}/spe/bin -name "ddr_phy.bin" -print0 | tr '\0' '\n') ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/ddr-phy.bin"
  \find ${m33fw_build_out}/spe/bin -name "ddr_phy.bin" -print0 | xargs -0 -I {} cp {} ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/ddr_phy.bin

  debug "cp $(find ${m33fw_build_out}/spe/platform/target/native_driver/src/ddr/CMakeFiles/signing_layout_for_ddr_phy.dir -name "signing_layout.o" -print0 | tr '\0' '\n') ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/ddr_phy.signing_layout"
  \find ${m33fw_build_out}/spe/platform/target/native_driver/src/ddr/CMakeFiles/signing_layout_for_ddr_phy.dir -name "signing_layout.o" -print0 | xargs -0 -I {} cp {} ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/ddr_phy.signing_layout

  debug "cp $(find ${m33fw_build_out}/spe/bin -name "tfm_s.bin" -print0 | tr '\0' '\n') ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/tfm_s.bin"
  \find ${m33fw_build_out}/spe/bin -name "tfm_s.bin" -print0 | xargs -0 -I {} cp {} ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/tfm_s.bin

  debug "cp $(find ${m33fw_build_out}/m33td -name "StarterApp_M33TD__CM33_NonSecure.bin" -print0 | tr '\0' '\n') ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/starterapp_ns.bin"
  \find ${m33fw_build_out}/m33td -name "StarterApp_M33TD_CM33_NonSecure.bin" -print0 | xargs -0 -I {} cp {} ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/starterapp_ns.bin

  debug "cp $(find ${m33fw_build_out}/spe/api_ns/image_signing/layout_files -name "signing_layout_s_ns.o" -print0 | tr '\0' '\n') ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/tfm_s_ns.signing_layout"
  \find ${m33fw_build_out}/spe/api_ns/image_signing/layout_files -name "signing_layout_s_ns.o" -print0 | xargs -0 -I {} cp {} ${M33FW_PREBUILT_PATH}/${soc_version}-${board_flavour}/tfm_s_ns.signing_layout
}

#######################################
# Main
#######################################

# Check that the current script is not sourced
if [[ "$0" != "$BASH_SOURCE" ]]; then
  empty_line
  error "This script shall not be sourced"
  empty_line
  usage
  \popd >/dev/null 2>&1
  return
fi

# check the options
while getopts "hvitdgsb:-:" option; do
  case "${option}" in
    -)
      # Treat long options
      case "${OPTARG}" in
        help)
          usage
          popd >/dev/null 2>&1
          exit 0
          ;;
        version)
          echo "`basename $0` version ${SCRIPT_VERSION}"
          \popd >/dev/null 2>&1
          exit 0
          ;;
        verbose)
          do_verbose=1
          redirect_out="/dev/stdout"
          ;;
        install)
          do_install=1
          ;;
        tool)
          do_install_tool=1
          ;;
        secure)
          do_secure=1
          ;;
        debug)
          do_debug=1
          ;;
        board=*)
          board_arg=${OPTARG#*=}
          if ! in_list "${DEFAULT_BOARD_NAME_LIST[*]}" "${board_arg}"; then
            error "unknown board name ${board_arg}"
            popd >/dev/null 2>&1
            exit 1
          fi
          board_name_list=( "${board_arg}" )
          ;;
        *)
          usage
          popd >/dev/null 2>&1
          exit 1
          ;;
      esac;;
    # Treat short options
    h)
      usage
      popd >/dev/null 2>&1
      exit 0
      ;;
    v)
      echo "`basename $0` version ${SCRIPT_VERSION}"
      \popd >/dev/null 2>&1
      exit 0
      ;;
    i)
      do_install=1
      ;;
    t)
      do_install_tool=1
      ;;
    s)
      do_secure=1
      ;;
    d)
      do_debug=1
      ;;
    b)
      if ! in_list "${DEFAULT_BOARD_NAME_LIST[*]}" "${OPTARG}"; then
        error "unknown board name ${OPTARG}"
        popd >/dev/null 2>&1
        exit 1
      fi
      board_name_list=( "${OPTARG}" )
      ;;
    *)
      usage
      popd >/dev/null 2>&1
      exit 1
      ;;
  esac
done

shift $((OPTIND-1))

if [ $# -gt 0 ]; then
  error "Unknown command : $*"
  usage
  popd >/dev/null 2>&1
  exit 1
fi

# Check existence of the Bootloader build configuration file
if [[ ! -f ${M33FW_SOURCE_PATH}/${M33FW_BUILDCONFIG} ]]; then
  error "MCU Bootloader configuration ${M33FW_BUILDCONFIG} file not available"
  popd >/dev/null 2>&1
  exit 1
fi

# Extract Bootloader build configuration
extract_buildconfig

# Check existence of the M33 firmware sources
if [[ ! -f ${tfm_src}/CMakeLists.txt ]]; then
  error "M33 firmware source ${tfm_src} not available, please execute load_system first"
  popd >/dev/null 2>&1
  exit 1
fi

# Check that the required toolchain has been installed
if [[ ! -d ${M33FW_CROSS_COMPILE_PATH} ]]; then
  error "Required toolchain ${M33FW_TOOLCHAIN} not available, please execute bspsetup"
  popd >/dev/null 2>&1
  exit 1
fi

# Ensure toolchain binaries are available for both TF-M and M33TD CMake toolchains
export PATH=${M33FW_CROSS_COMPILE_PATH}:$PATH
export CROSS_COMPILE=arm-none-eabi

if [ ! -d "${M33FW_OUT}" ]; then
  \mkdir -p ${M33FW_OUT}
fi

if [[ ${do_install_tool} == 1 ]]; then
  nb_states=1
  state "Install tools"
  update_pblm_tools
  exit 0
fi

# Initialize number of build states
init_nb_states

for soc_version in "${SOC_VERSIONS[@]}"
do

  for board_name in "${board_name_list[@]}"
  do

    # get back board flavour associated to board name
    update_board_flavour "${board_name}"

    # set build configuration for selected platform
    set_platform_buildconfig

    if [ ! -d "${M33FW_OUT}/${soc_version}-${board_flavour}" ]; then
      \mkdir -p ${M33FW_OUT}/${soc_version}-${board_flavour}
    fi
    m33fw_build_out=${M33FW_OUT}/${soc_version}-${board_flavour}

    state "Generate TF-M image for ${soc_version}-${board_flavour} board"
    generate_m33fw

    state "Generate M33TD non-secure image for ${soc_version}-${board_flavour} board"
    generate_m33td_app

    if [[ ${do_install} == 1 ]]; then
      state "Update TF-M and M33TD prebuilt image for ${soc_version}-${board_flavour} board"
      update_pblm_prebuilt
    fi

  done
done

popd >/dev/null 2>&1
