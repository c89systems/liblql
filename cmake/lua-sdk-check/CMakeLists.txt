cmake_minimum_required(VERSION 3.20)
project(liblql_lua_sdk_check LANGUAGES NONE)

set(CPKT_TARGET_ID x86_64-linux-gnu)
include("${CMAKE_CURRENT_LIST_DIR}/../LqlLuaSdk.cmake")
if(NOT liblql_VERSION STREQUAL LQL_RESOLVED_VERSION)
  message(FATAL_ERROR "Staged SDK version ${liblql_VERSION} does not match the producer version ${LQL_RESOLVED_VERSION}")
endif()

get_filename_component(sdk_libdir "${liblql_DIR}/../.." ABSOLUTE)
lql_require_sdk_path("pkg-config file" "${sdk_libdir}/pkgconfig/liblql.pc")
