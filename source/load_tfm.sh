#!/bin/bash
#
# Load M33 firmware source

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
SCRIPT_VERSION="1.3"

SOC_FAMILY="stm32mp2"
SOC_NAME="stm32mp25"
SOC_VERSIONS=( "stm32mp257f" )

# use tag if exist
DEFAULT_M33FW_VERSION=TF-Mv2.1.3

if [ -n "${ANDROID_BUILD_TOP+1}" ]; then
  TOP_PATH=${ANDROID_BUILD_TOP}
elif [ -d "device/stm/${SOC_FAMILY}-system" ]; then
  TOP_PATH=$PWD
else
  echo "ERROR: ANDROID_BUILD_TOP env variable not defined, this script shall be executed on TOP directory"
  exit 1
fi

\pushd ${TOP_PATH} >/dev/null 2>&1

COMMON_PATH="${TOP_PATH}/device/stm/${SOC_FAMILY}"
M33FW_PATH="${TOP_PATH}/device/stm/${SOC_FAMILY}-system"

M33FW_PATCH_PATH="${M33FW_PATH}/source/patch/m33fw"
M33FW_CONFIG_FILE="android-m33fw.config"

M33FW_CONFIG_STATUS_PATH="${COMMON_PATH}/configs/m33fw.config"

#######################################
# Variables
#######################################
force_load=0
nb_states=0

do_submodule=0
do_verbose=0

msg_patch=0

m33fw_cur_path=
m33fw_top_path=
m33fw_rel_path=

m33fw_message=""

# By default redirect stdout and stderr to /dev/null
redirect_out="/dev/null"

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
  echo "Usage: `basename $0` [Options]"
  empty_line
  echo "  This script allows loading M33 firmware sources (TF-M and its dependencies)"
  echo "  based on the configuration file associated"
  empty_line
  echo "Options:"
  echo "  -h / --help: print this message"
  echo "  -v / --version: get script version"
  echo "  -f / --force: force M33 sources load"
  echo "  --verbose: enable verbosity"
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
  echo "$(tput setaf 1)ERROR: $1$(tput sgr0)"  >&2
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
  if [[ ${do_verbose} == 0 ]]; then
    clear_line
    echo -ne "  [${action_state}/${nb_states}]: $1 \033[0K\r"
  else
    echo "  [${action_state}/${nb_states}]: $1 \033[0K\r"
  fi
  action_state=$((action_state+1))
}

#######################################
# Calculate number of state based on the config file
# Globals:
#   I M33FW_CONFIG_PATH
#   I/O nb_states
# Arguments:
#   None
# Returns:
#   None
#######################################
init_nb_states()
{
  while IFS='' read -r line || [[ -n $line ]]; do

    echo $line | grep '^M33FW_' >/dev/null 2>&1

    if [ $? -eq 0 ]; then

      line=$(echo "${line: 6}")

      unset m33fw_value
      m33fw_value=($(echo $line | awk '{ print $1 }'))

      case ${m33fw_value} in

        "GIT_PATH" )
          nb_states=$((nb_states+1))
          ;;
        "GITSM_PATH" )
          nb_states=$((nb_states+1))
          ;;
        "ARCHIVE_PATH" )
          nb_states=$((nb_states+1))
          ;;
        "COPY" )
          if [ ${msg_patch} == 0 ]; then
            nb_states=$((nb_states+1))
            msg_patch=1
          fi
          ;;
        "PATCH_DIR" )
          nb_states=$((nb_states+1))
          ;;
        "FILE_PATH" )
          msg_patch=0
          ;;
        "FILE_REL_PATH" )
          msg_patch=0
          ;;
        "PATCH"* )
          if [ ${msg_patch} == 0 ]; then
            nb_states=$((nb_states+1))
            msg_patch=1
          fi
          ;;
      esac
    fi

  done < ${M33FW_CONFIG_PATH}

  msg_patch=0
}

#######################################
# Clean before exit
# Globals:
#   I m33fw_cur_path
#   I msg_patch
# Arguments:
#   $1: ERROR or OK
# Returns:
#   None
#######################################
teardown() {

  if [[ "$1" == "ERROR" ]]; then
      \pushd $TOP_PATH  &>${redirect_out}
      \rm -rf ${m33fw_top_path}
      \popd  &>${redirect_out}
  fi

  if [[ ${msg_patch} == 1 ]]; then
    \popd  &>${redirect_out}
  fi

  # Come back to original directory
  \popd  &>${redirect_out}
}

#######################################
# Check M33 firmware status within the status file
# Globals:
#   I M33FW_CONFIG_STATUS_PATH
# Arguments:
#   $1 M33FW tag
# Returns:
#   1 if M33FW is already loaded
#   0 if M33FW is not already loaded
#######################################
check_m33fw_status()
{
  local loc_m33fw_status

  if [ -f "${M33FW_CONFIG_STATUS_PATH}" ]; then
    loc_m33fw_status=$(grep $1 ${M33FW_CONFIG_STATUS_PATH})
    if [[ ${loc_m33fw_status} =~ "LOADED" ]]; then
      return 1
    fi
  fi
  return 0
}

#######################################
# Apply selected patch in current target directory
# Globals:
#   I M33FW_PATCH_PATH
#   I m33fw_version
# Arguments:
#   $1: patch
# Returns:
#   None
#######################################
apply_patch()
{
  local loc_patch_path

  loc_patch_path="${M33FW_PATCH_PATH}/"
  loc_patch_path+=$1
  if [ "${1##*.}" != "patch" ];then
    loc_patch_path+=".patch"
  fi

  \git am --keep-cr ${loc_patch_path}  &>${redirect_out}
  if [ $? -ne 0 ]; then
    error "Not possible to apply patch ${loc_patch_path}, please review android_xxxx.config"
    teardown "ERROR"
    exit 1
  fi
}

#######################################
# Load sources based on configuration file M33FW_CONFIG_PATH
# Globals:
#   I M33FW_CONFIG_PATH
#   O m33fw_cur_path
#   O m33fw_version
#   I/O msg_patch
# Arguments:
#   None
# Returns:
#   None
#######################################
load_sources()
{

  local m33fw_name="$1"

  # Start source config file parsing
  while IFS='' read -r line || [[ -n $line ]]; do

    echo $line | grep '^M33FW_' >/dev/null 2>&1

    if [ $? -eq 0 ]; then

      line=$(echo "${line: 6}")

      unset m33fw_value
      m33fw_value=($(echo $line | awk '{ print $1 }'))

      case ${m33fw_value} in
        "VERSION" )
          m33fw_version=($(echo $line | awk '{ print $2 }'))
          ;;
        "GIT_PATH" )
          git_path=($(echo $line | awk '{ print $2 }'))
          state "Loading the ${m33fw_name} source (it can take several minutes)"
          \rm -rf ${m33fw_cur_path}  >/dev/null 2>&1
          if [ -n "${m33fw_cache+1}" ]; then
            if [ -n "${m33fw_version}" ]; then
              \git clone -b ${m33fw_version} --reference ${m33fw_cache} ${git_path} ${m33fw_cur_path}  &>${redirect_out}
            else

              \git clone --reference ${m33fw_cache} ${git_path} ${m33fw_cur_path}  &>${redirect_out}
            fi
          else
            if [ -n "${m33fw_version}" ]; then
              \git clone -b ${m33fw_version} ${git_path} ${m33fw_cur_path}  &>${redirect_out}
            else
              \git clone ${git_path} ${m33fw_cur_path}  &>${redirect_out}
            fi
          fi
          if [ $? -ne 0 ]; then
            error "Not possible to clone module from ${git_path}"
            teardown "ERROR"
            exit 1
          fi
          m33fw_version=""
          ;;
        "GITSM_PATH" )
          git_path=($(echo $line | awk '{ print $2 }'))
          state "Loading the ${m33fw_name} source (it can take several minutes)"
          \rm -rf ${m33fw_cur_path}  >/dev/null 2>&1
          if [ -n "${m33fw_cache+1}" ]; then
            if [ -n "${m33fw_version}" ]; then
              \git clone -b ${m33fw_version} --reference ${m33fw_cache} ${git_path} ${m33fw_cur_path}  &>${redirect_out}
            else

              \git clone --reference ${m33fw_cache} ${git_path} ${m33fw_cur_path}  &>${redirect_out}
            fi
          else
            if [ -n "${m33fw_version}" ]; then
              \git clone -b ${m33fw_version} ${git_path} ${m33fw_cur_path}  &>${redirect_out}
            else
              \git clone ${git_path} ${m33fw_cur_path}  &>${redirect_out}
            fi
          fi
          if [ $? -ne 0 ]; then
            error "Not possible to clone module from ${git_path}"
            teardown "ERROR"
            exit 1
          fi
          m33fw_version=""
          do_submodule=1
          ;;
        "GIT_SHA1" )
          git_sha1=($(echo $line | awk '{ print $2 }'))
          \pushd ${m33fw_cur_path}  &>${redirect_out}
          \git checkout ${git_sha1}  &>${redirect_out}
          if [ $? -ne 0 ]; then
            error "Not possible to checkout ${git_sha1} for ${git_path}"
            teardown "ERROR"
            exit 1
          fi
          if [[ ${do_submodule} == 1 ]]; then
            \git submodule update --init --recursive &>${redirect_out}
            do_submodule=0
          fi
          \popd  &>${redirect_out}
          ;;
        "ARCHIVE_PATH" )
          archive_path=($(echo $line | awk '{ print $2 }'))
          state "Loading the ${m33fw_name} source (it can take several minutes)"
          \rm -rf ${m33fw_cur_path}  >/dev/null 2>&1
          \mkdir -p ${m33fw_cur_path} >/dev/null 2>&1
          \pushd ${m33fw_cur_path} &>${redirect_out}
          \wget ${archive_path}/archive/v${m33fw_version}.tar.gz &>${redirect_out}
          if [ $? -ne 0 ]; then
            error "Not possible to load ${archive_path}/archive/${m33fw_version}.tar.gz"
            teardown "ERROR"
            exit 1
          fi
          archive_dir=($(basename ${archive_path}))
          \tar zxf v${m33fw_version}.tar.gz --strip=1 ${archive_dir}-${m33fw_version} &>${redirect_out}
          \rm -f v${m33fw_version}.tar.gz >/dev/null 2>&1
          \git init &>${redirect_out}
          \git commit --allow-empty -m "Initial commit" &>${redirect_out}
          \git add . &>${redirect_out}
          \git commit -m "v${m33fw_version}" &>${redirect_out}
          \popd &>${redirect_out}
          m33fw_version=""
          ;;
        "COPY" )
          source_file=($(echo $line | awk '{ print $2 }'))
          dest_file=($(echo $line | awk '{ print $3 }'))
          if [[ ${msg_patch} == 0 ]]; then
            \pushd ${m33fw_cur_path} &>${redirect_out}
            state "Copy required files to ${m33fw_cur_path}"
            msg_patch=1
          fi
          if [ ! -z "${source_file}" ]; then
            cp ${source_file} ${dest_file}
          else
            error "bad copy configuration with source file \"${source_file}\" and destination file \"${dest_file}\""
          fi
          ;;
        "FILE_PATH" )
          if [ ! -z "${m33fw_top_path}" ]; then
            m33fw_message+=" and "
          fi
          m33fw_cur_path=($(echo $line | awk '{ print $2 }'))
          m33fw_top_path=${m33fw_cur_path}
          m33fw_message+=${m33fw_top_path}
          if [[ ${msg_patch} == 1 ]]; then
            \popd >/dev/null 2>&1
          fi
          msg_patch=0
          ;;
        "FILE_REL_PATH" )
          m33fw_rel_path=($(echo $line | awk '{ print $2 }'))
          m33fw_cur_path="${m33fw_top_path}/${m33fw_rel_path}"
          if [[ ${msg_patch} == 1 ]]; then
            \popd >/dev/null 2>&1
          fi
          msg_patch=0
          ;;
        "PATCH_DIR" )
          patch_dir=($(echo $line | awk '{ print $2 }'))
          \pushd ${m33fw_cur_path} &>${redirect_out}
          state "Applying required patches to ${m33fw_cur_path}"
          \git am --keep-cr ${patch_dir}/*.patch &>${redirect_out}
          if [ $? -ne 0 ]; then
            \popd &>${redirect_out}
            error "can't apply patches, please review load configuration"
            teardown "ERROR"
            exit 1
          fi
          \popd &>${redirect_out}
          ;;
        "PATCH"* )
          patch_path=($(echo $line | awk '{ print $2 }'))
          if [ ${msg_patch} == 0 ]; then
            \pushd ${m33fw_cur_path} &>${redirect_out}
            state "Applying required patches to ${m33fw_cur_path}"
            msg_patch=1
          fi
          apply_patch "${patch_path}"
          ;;
      esac
    fi

  done < ${M33FW_CONFIG_PATH}

  if [[ ${msg_patch} == 1 ]]; then
    \popd >/dev/null 2>&1
    msg_patch=0
  fi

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
while getopts "hvf-:" option; do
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
        force)
          force_load=1
          ;;
        verbose)
          do_verbose=1
          redirect_out="/dev/stdout"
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
    f)
      force_load=1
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

# Start Loading M33 FW
M33FW_CONFIG_PATH=${M33FW_PATCH_PATH}/${M33FW_CONFIG_FILE}

# Check availability of the M33FW configuration file
if [[ ! -f ${M33FW_CONFIG_PATH} ]]; then
  error "The M33 firmware configuration file ${M33FW_CONFIG_PATH} is not available"
  \popd >/dev/null 2>&1
  exit 1
fi

check_m33fw_status "M33FW"
m33fw_status=$?

if [[ ${m33fw_status} == 0 ]] || [[ ${force_load} == 1 ]]; then
  empty_line
  echo "Start loading the M33 firmware sources"

  init_nb_states

  if [ -n "${M33FW_CACHE_DIR+1}" ]; then
    m33fw_cache=${M33FW_CACHE_DIR}
  fi

  m33fw_version=${DEFAULT_M33FW_VERSION}

  load_sources "M33 firmware"

  if [[ ${m33fw_status} == 0 ]]; then
    echo "M33FW LOADED" >> ${M33FW_CONFIG_STATUS_PATH}
  fi

  green "The M33 firmware sources have been successfully loaded in ${m33fw_message}"

else

  blue "The M33 firmware sources have been already loaded"
  echo " If you want to reload it"
  echo "   execute the script with -f/--force option"
  echo "   or remove the file ${M33FW_CONFIG_STATUS_PATH}"

fi

\popd >/dev/null 2>&1
