cmake_minimum_required(VERSION 3.20)
project(liblql_installed_consumer C)
enable_testing()
get_filename_component(root "${CMAKE_CURRENT_SOURCE_DIR}/../.." ABSOLUTE)
include("${root}/cmake/LqlSdkVersion.cmake")
include("${root}/cmake/LqlDevelopmentRuntime.cmake")

set(baseline "${LQL_SDK_MIN_VERSION}")
if(SDK_VERSION STREQUAL "0.0.0")
  set(baseline "${SDK_VERSION}")
endif()

if(NOT SDK_VERSION MATCHES "^([0-9]+[.][0-9]+)[.]([0-9]+)$")
  message(FATAL_ERROR "Invalid version in the installed SDK header: ${SDK_VERSION}")
endif()
set(version_line "${CMAKE_MATCH_1}")
math(EXPR next_patch "${CMAKE_MATCH_2} + 1")
set(future "${version_line}.${next_patch}")
list(APPEND CMAKE_FIND_ROOT_PATH "${SDK_PREFIX}")
set(sdk_search CONFIG PATHS "${SDK_PREFIX}" NO_DEFAULT_PATH)
find_package(liblql "${future}" QUIET ${sdk_search})
if(liblql_FOUND)
  message(FATAL_ERROR "Installed CMake package accepted future version ${future}")
endif()
if(NOT SDK_VERSION STREQUAL "0.0.0")
  find_package(liblql 0.4.0 QUIET ${sdk_search})
  if(liblql_FOUND)
    message(FATAL_ERROR "Installed CMake package accepted a request below ${baseline}")
  endif()
endif()
find_package(liblql REQUIRED ${sdk_search})
if(NOT liblql_CONFIG STREQUAL "${SDK_PREFIX}/lib/cmake/liblql/liblqlConfig.cmake")
  message(FATAL_ERROR "SDK discovery selected an unexpected config: ${liblql_CONFIG}")
endif()
find_package(liblql "${baseline}" REQUIRED ${sdk_search})
find_package(liblql "${SDK_VERSION}" EXACT REQUIRED ${sdk_search})
if(NOT liblql_VERSION STREQUAL SDK_VERSION)
  message(FATAL_ERROR "SDK version mismatch: found ${liblql_VERSION}, expected ${SDK_VERSION}")
endif()

set(ENV{PKG_CONFIG_PATH} "")
set(ENV{PKG_CONFIG_LIBDIR} "${SDK_PREFIX}/lib/pkgconfig")
set(ENV{PKG_CONFIG_SYSROOT_DIR} "")
find_package(PkgConfig REQUIRED)
pkg_check_modules(SDK_PC REQUIRED NO_CMAKE_PATH NO_CMAKE_ENVIRONMENT_PATH
  "liblql >= ${baseline}")
if(NOT SDK_PC_VERSION STREQUAL SDK_VERSION)
  message(FATAL_ERROR "pkg-config SDK version mismatch: ${SDK_PC_VERSION}")
endif()
pkg_check_modules(SDK_FUTURE QUIET NO_CMAKE_PATH NO_CMAKE_ENVIRONMENT_PATH
  "liblql >= ${future}")
if(SDK_FUTURE_FOUND)
  message(FATAL_ERROR "Installed pkg-config metadata accepted future version ${future}")
endif()
foreach(mode --print-requires --print-requires-private)
  execute_process(COMMAND "${PKG_CONFIG_EXECUTABLE}" "${mode}" liblql
    OUTPUT_VARIABLE requirements OUTPUT_STRIP_TRAILING_WHITESPACE COMMAND_ERROR_IS_FATAL ANY)
  if(NOT requirements STREQUAL "")
    message(FATAL_ERROR "Unexpected installed pkg-config requirements: ${requirements}")
  endif()
endforeach()

function(add_pkgconfig_consumer consumer flags_prefix)
  execute_process(COMMAND "${PKG_CONFIG_EXECUTABLE}" ${PKG_CONFIG_ARGN}
    ${ARGN} --libs "liblql >= ${baseline}"
    OUTPUT_VARIABLE link_flags OUTPUT_STRIP_TRAILING_WHITESPACE COMMAND_ERROR_IS_FATAL ANY)
  separate_arguments(link_args UNIX_COMMAND "${link_flags}")
  if(ARGN)
    # --static includes private dependencies. Select only liblql itself as an archive.
    if(NOT "-llql" IN_LIST link_args)
      message(FATAL_ERROR "Installed pkg-config metadata is missing the liblql link flag")
    endif()
    find_file(pkgconfig_archive NAMES liblql.a PATHS ${SDK_PC_STATIC_LIBRARY_DIRS}
      NO_DEFAULT_PATH NO_CMAKE_FIND_ROOT_PATH REQUIRED)
    file(REAL_PATH "${pkgconfig_archive}" archive)
    if(NOT archive STREQUAL "${SDK_PREFIX}/lib/liblql.a")
      message(FATAL_ERROR "Static pkg-config flags selected an unexpected archive: ${archive}")
    endif()
    list(TRANSFORM link_args REPLACE "^-llql$" "${archive}")
  endif()

  # Keep the ordered arguments in one link item after the objects.
  set(link_line "")
  foreach(arg IN LISTS link_args)
    string(REPLACE "'" "'\\''" arg "${arg}")
    string(APPEND link_line " '${arg}'")
  endforeach()
  if(link_line MATCHES "^ '-")
    # Leave the first dash unquoted so CMake treats the item as link flags.
    string(REGEX REPLACE "^ '-" "-'" link_line "${link_line}")
  elseif(link_line)
    # A leading library path needs a flag prefix. The driver infers its type.
    string(PREPEND link_line "-x none")
  endif()
  # CMake writes this raw link item into a Ninja variable before shell parsing.
  string(REPLACE "$" "$$" link_line "${link_line}")
  add_executable(${consumer} "${consumer_source}")
  target_include_directories(${consumer} PRIVATE ${${flags_prefix}_INCLUDE_DIRS})
  target_compile_options(${consumer} PRIVATE ${${flags_prefix}_CFLAGS_OTHER})
  target_link_libraries(${consumer} PRIVATE "${link_line}" ${consumer_libraries})
endfunction()

set(consumer_source consumer.c)
set(consumer_timeout 10)
if(LQL_TARGET_ID MATCHES "^(aarch64|armhf)-linux-")
  include("${root}/tests/qemu/runner.cmake")
  find_package(Threads REQUIRED)
  set(consumer_source "${root}/tests/qemu/consumer.c")
  set(consumer_libraries Threads::Threads)
  set(consumer_timeout 30)
  set(CMAKE_CROSSCOMPILING_EMULATOR
    "${CMAKE_COMMAND};-E;env;--unset=LD_LIBRARY_PATH;--unset=LD_PRELOAD;${LQL_QEMU_RUNNER};-L;${CPKT_SYSROOT}")
endif()

add_executable(cmake_shared "${consumer_source}")
target_link_libraries(cmake_shared PRIVATE liblql::lql_shared ${consumer_libraries})
add_pkgconfig_consumer(pkgconfig_shared SDK_PC)
set(consumers cmake_shared pkgconfig_shared)
if(EXISTS "${SDK_PREFIX}/lib/liblql.a")
  add_executable(cmake_static "${consumer_source}")
  target_link_libraries(cmake_static PRIVATE liblql::lql_static ${consumer_libraries})
  add_pkgconfig_consumer(pkgconfig_static SDK_PC_STATIC --static)
  list(APPEND consumers cmake_static pkgconfig_static)
endif()

if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
  file(MAKE_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/tmp")
endif()
foreach(consumer IN LISTS consumers)
  target_compile_options(${consumer} PRIVATE -std=c89 -Wall -Wextra -Wpedantic -pedantic-errors -Werror)
  lql_configure_development_runtime(${consumer} "${SDK_PREFIX}/lib")
  if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    add_test(NAME sdk.${consumer} COMMAND ${consumer})
    # Use the extracted SDK selected at link time, including on native musl.
    set_tests_properties(sdk.${consumer} PROPERTIES
      TIMEOUT ${consumer_timeout} LABELS "smoke;packaging"
      ENVIRONMENT "TMPDIR=${CMAKE_CURRENT_BINARY_DIR}/tmp;LD_LIBRARY_PATH=;LD_PRELOAD=")
  endif()
endforeach()

# Link, since the cross toolchain normally uses compile-only try_compile checks.
set(CMAKE_TRY_COMPILE_TARGET_TYPE EXECUTABLE)
file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/private.c"
  "extern int lql_json_scan_flat_eq_ndjson(void);\n"
  "int main(void) { return lql_json_scan_flat_eq_ndjson(); }\n")
try_compile(private_link "${CMAKE_CURRENT_BINARY_DIR}/private"
  SOURCES "${CMAKE_CURRENT_BINARY_DIR}/private.c"
  LINK_LIBRARIES liblql::lql_shared OUTPUT_VARIABLE diagnostic)
if(private_link OR NOT diagnostic MATCHES "[Uu]ndefined" OR
   NOT diagnostic MATCHES "lql_json_scan_flat_eq_ndjson")
  message(FATAL_ERROR "Expected a private-symbol link failure:\n${diagnostic}")
endif()
