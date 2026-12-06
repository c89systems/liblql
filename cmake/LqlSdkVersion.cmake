include_guard(GLOBAL)

set(LQL_SDK_MIN_VERSION 0.4.1)

function(lql_write_sdk_version_file output version)
  set(generated "${CMAKE_CURRENT_BINARY_DIR}/CMakeFiles/liblqlConfigVersion.cmake")
  write_basic_package_version_file("${generated}"
    VERSION "${version}" COMPATIBILITY AnyNewerVersion)
  file(READ "${generated}" version_check)
  file(CONFIGURE OUTPUT "${output}" CONTENT [=[
if(DEFINED PACKAGE_FIND_VERSION AND NOT PACKAGE_FIND_VERSION STREQUAL "" AND
   NOT "@version@" STREQUAL "0.0.0" AND
   PACKAGE_FIND_VERSION VERSION_LESS "@LQL_SDK_MIN_VERSION@")
  set(PACKAGE_VERSION "@version@")
  set(PACKAGE_VERSION_COMPATIBLE FALSE)
  return()
endif()
@version_check@
]=] @ONLY)
endfunction()
