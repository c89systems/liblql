cmake_minimum_required(VERSION 3.20)
project(liblql_sdk_version_fixture LANGUAGES NONE)

include(CMakePackageConfigHelpers)
include("${CMAKE_CURRENT_LIST_DIR}/../../cmake/LqlSdkVersion.cmake")
find_program(CMAKE_READELF NAMES readelf REQUIRED)
set(CMAKE_INSTALL_LIBDIR lib)
set(LQL_LUA_SDK_PREFIX "${CMAKE_CURRENT_BINARY_DIR}/sdk")
file(COPY "${LQL_FIXTURE_SDK}/include" "${LQL_FIXTURE_SDK}/lib"
  DESTINATION "${LQL_LUA_SDK_PREFIX}")
set(LQL_RESOLVED_VERSION "${LQL_FIXTURE_SDK_VERSION}")
if(NOT DEFINED LQL_FIXTURE_HEADER_VERSION)
  set(LQL_FIXTURE_HEADER_VERSION "${LQL_FIXTURE_SDK_VERSION}")
endif()
file(WRITE "${LQL_LUA_SDK_PREFIX}/include/lql/version.h"
  "#define LQL_VERSION \"${LQL_FIXTURE_HEADER_VERSION}\"\n")
configure_package_config_file(
  "${CMAKE_CURRENT_LIST_DIR}/../../cmake/liblqlConfig.cmake.in"
  "${LQL_LUA_SDK_PREFIX}/lib/cmake/liblql/liblqlConfig.cmake"
  INSTALL_DESTINATION lib/cmake/liblql INSTALL_PREFIX "${LQL_LUA_SDK_PREFIX}")
if(NOT DEFINED LQL_FIXTURE_VERSION_METADATA)
  set(LQL_FIXTURE_VERSION_METADATA "${LQL_FIXTURE_SDK_VERSION}")
endif()
set(version_file "${LQL_LUA_SDK_PREFIX}/lib/cmake/liblql/liblqlConfigVersion.cmake")
if(DEFINED LQL_FIXTURE_VERSION_COMPATIBILITY)
  write_basic_package_version_file("${version_file}"
    VERSION "${LQL_FIXTURE_VERSION_METADATA}" COMPATIBILITY "${LQL_FIXTURE_VERSION_COMPATIBILITY}")
else()
  lql_write_sdk_version_file("${version_file}" "${LQL_FIXTURE_VERSION_METADATA}")
endif()

set(LQL_RESOLVED_VERSION "${LQL_FIXTURE_CONSUMER_VERSION}")
if(LQL_FIXTURE_SEARCH_PATH)
  list(APPEND CMAKE_PREFIX_PATH "${LQL_LUA_SDK_PREFIX}")
  unset(LQL_LUA_SDK_PREFIX)
endif()
include("${CMAKE_CURRENT_LIST_DIR}/../../cmake/LqlLuaSdk.cmake")
if(NOT liblql_VERSION VERSION_EQUAL LQL_FIXTURE_SDK_VERSION)
  message(FATAL_ERROR "Expected SDK fixture ${LQL_FIXTURE_SDK_VERSION}, found ${liblql_VERSION}")
endif()
