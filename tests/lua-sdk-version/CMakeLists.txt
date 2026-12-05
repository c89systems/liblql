cmake_minimum_required(VERSION 3.20)
project(liblql_sdk_version_fixture LANGUAGES NONE)

include(CMakePackageConfigHelpers)
set(CMAKE_INSTALL_LIBDIR lib)
set(LQL_LUA_SDK_PREFIX "${CMAKE_CURRENT_BINARY_DIR}/sdk")
file(COPY "${LQL_FIXTURE_SDK}/include" "${LQL_FIXTURE_SDK}/lib"
  DESTINATION "${LQL_LUA_SDK_PREFIX}")
set(LQL_RESOLVED_VERSION "${LQL_FIXTURE_SDK_VERSION}")
configure_package_config_file(
  "${CMAKE_CURRENT_LIST_DIR}/../../cmake/liblqlConfig.cmake.in"
  "${LQL_LUA_SDK_PREFIX}/lib/cmake/liblql/liblqlConfig.cmake"
  INSTALL_DESTINATION lib/cmake/liblql INSTALL_PREFIX "${LQL_LUA_SDK_PREFIX}")
write_basic_package_version_file(
  "${LQL_LUA_SDK_PREFIX}/lib/cmake/liblql/liblqlConfigVersion.cmake"
  VERSION "${LQL_FIXTURE_SDK_VERSION}" COMPATIBILITY SameMinorVersion)

set(LQL_RESOLVED_VERSION "${LQL_FIXTURE_CONSUMER_VERSION}")
include("${CMAKE_CURRENT_LIST_DIR}/../../cmake/LqlLuaSdk.cmake")
if(NOT liblql_VERSION VERSION_EQUAL LQL_FIXTURE_SDK_VERSION)
  message(FATAL_ERROR "Expected SDK fixture ${LQL_FIXTURE_SDK_VERSION}, found ${liblql_VERSION}")
endif()
