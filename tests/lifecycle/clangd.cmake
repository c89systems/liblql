find_program(clangd clangd REQUIRED)
foreach(source src/lql.c include/lql/lql.h lua/lql_core.c tools/lql_lua_runner.c)
  if(source MATCHES "lua")
    set(preset debug-lua)
  else()
    set(preset debug)
  endif()
  # clangd --check also probes refactoring actions unless filtered.
  execute_process(COMMAND "${clangd}" "--check=${ROOT}/${source}" --tweaks=none
    WORKING_DIRECTORY "${ROOT}"
    RESULT_VARIABLE status OUTPUT_VARIABLE output ERROR_VARIABLE output)
  string(FIND "${output}" "Loaded compilation database from ${ROOT}/build/${preset}/compile_commands.json" database)
  if(NOT status EQUAL 0 OR database EQUAL -1 OR
     NOT output MATCHES "All checks completed, 0 errors")
    message(FATAL_ERROR "clangd could not check ${source} using build/${preset}:\n${output}")
  endif()
  message(STATUS "clangd checked ${source} using build/${preset}")
endforeach()
