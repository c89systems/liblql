cmake_minimum_required(VERSION 3.20)
project(liblql_qemu_cli NONE)
enable_testing()
include("${CMAKE_CURRENT_SOURCE_DIR}/runner.cmake")

if(NOT EXISTS "${LQL_QEMU_CLQL}")
  message(FATAL_ERROR "Extracted CLI missing: ${LQL_QEMU_CLQL}")
endif()
add_test(NAME qemu.${LQL_TARGET_ID}.cli
  COMMAND "${CMAKE_COMMAND}"
    "-DRUNNER=${LQL_QEMU_RUNNER}" "-DSYSROOT=${CPKT_SYSROOT}"
    "-DCLQL=${LQL_QEMU_CLQL}" "-DEXPECTED_VERSION=${LQL_QEMU_VERSION}"
    "-DWORK=${CMAKE_CURRENT_BINARY_DIR}/cli"
    -P "${CMAKE_CURRENT_SOURCE_DIR}/cli.cmake")
file(MAKE_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/tmp")
set_tests_properties(qemu.${LQL_TARGET_ID}.cli PROPERTIES
  TIMEOUT 30 LABELS "smoke;packaging"
  ENVIRONMENT "TMPDIR=${CMAKE_CURRENT_BINARY_DIR}/tmp")
