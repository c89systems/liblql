cmake_minimum_required(VERSION 3.20)
project(liblql_lifecycle_checks NONE)
enable_testing()
get_filename_component(root "${CMAKE_CURRENT_SOURCE_DIR}/../.." REALPATH)
set(scratch "${root}/build/tmp")
file(MAKE_DIRECTORY "${scratch}")
add_test(NAME lifecycle.clangd COMMAND "${CMAKE_COMMAND}"
  "-DROOT=${root}" -P "${CMAKE_CURRENT_SOURCE_DIR}/clangd.cmake")
set_tests_properties(lifecycle.clangd PROPERTIES
  TIMEOUT 60 LABELS "integration;local")
add_test(NAME lifecycle.lua_archive_reproducibility
  COMMAND sh "${CMAKE_CURRENT_SOURCE_DIR}/lua_archive_reproducibility.sh")
set_tests_properties(lifecycle.lua_archive_reproducibility PROPERTIES
  TIMEOUT 60 RUN_SERIAL TRUE LABELS "integration;local"
  WORKING_DIRECTORY "${root}" ENVIRONMENT "TMPDIR=${scratch}")
foreach(check install_tree pkgconfig_multiarch)
  add_test(NAME lifecycle.${check}
    COMMAND sh "${root}/scripts/check_${check}.sh")
  set_tests_properties(lifecycle.${check} PROPERTIES
    TIMEOUT 180 RUN_SERIAL TRUE LABELS "packaging;local"
    WORKING_DIRECTORY "${root}" ENVIRONMENT "TMPDIR=${scratch}")
endforeach()
